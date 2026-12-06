import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Fetches community lyrics from LRCLIB (https://lrclib.net) directly on the user's device.
///
/// Per the free lyrics strategy this is **opt-in** ("Use community lyrics" in Settings),
/// and Undersong's servers never store or serve the text. LRCLIB needs no API key; it asks
/// clients to send an identifying User-Agent.
public struct LRCLIBClient: Sendable {
    public struct Record: Decodable, Sendable {
        public var id: Int
        public var trackName: String?
        public var artistName: String?
        public var albumName: String?
        public var duration: Double?
        public var instrumental: Bool?
        public var plainLyrics: String?
        public var syncedLyrics: String?
    }

    public enum Failure: Error, Equatable {
        case notFound
        case instrumental
        case http(Int)
    }

    public var baseURL = URL(string: "https://lrclib.net/api")!
    public var userAgent = "Undersong/0.1 (https://undersong.app)"
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    /// Best match for a song: exact signature lookup first, then a search ranked by
    /// how close the duration is (so the radio edit and the album version don't mix).
    public func lyrics(for song: SongIdentity) async throws -> Lyrics {
        // Recognition titles carry extras LRCLIB doesn't ("Teri Meri (From "Bodyguard")"),
        // and duets list several artists, so retry with a cleaned title, then a free search.
        let title = Self.cleanTitle(song.title)
        let artist = Self.mainArtist(song.artist)
        var attempts: [[URLQueryItem]] = [
            [.init(name: "track_name", value: song.title), .init(name: "artist_name", value: song.artist)],
            [.init(name: "track_name", value: title), .init(name: "artist_name", value: artist)],
            [.init(name: "q", value: "\(title) \(artist)")],
            [.init(name: "track_name", value: title)],
        ]
        // Film songs are often filed under the film: 'Teri Meri (From "Bodyguard")' → Bodyguard.
        if let film = Self.filmName(song.title) {
            attempts.append([.init(name: "q", value: "\(title) \(film)")])
        }
        // Romanised Hindi/Urdu has no fixed spelling: try common variants (Naa/Na, Hai/He…).
        let variants: [[URLQueryItem]] = Self.spellingVariants(title).prefix(6).filter { $0 != title }
            .map { [.init(name: "track_name", value: $0)] }
        // The same query twice (a title with nothing to clean) is one search.
        var seenQueries = Set<[URLQueryItem]>()
        let usable: ([URLQueryItem]) -> Bool = { query in
            query.allSatisfy { ($0.value ?? "").trimmingCharacters(in: .whitespaces).isEmpty == false } && seenQueries.insert(query).inserted
        }
        attempts = attempts.filter(usable)
        let spellings = variants.filter(usable)

        // The main searches all at once, with the exact signature lookup alongside (it can
        // take seconds when LRCLIB asks elsewhere, so it only wins if it's back in time).
        // Every search's results are pooled and the best copy among them all is chosen: the
        // first search to answer may only have a cover or a snippet.
        let exactLookup: (@Sendable () async -> Record?)? = {
            guard let duration = song.duration, artist.isEmpty == false else { return nil }
            return { try? await self.get(song, duration: duration) }
        }()
        if let found = await pooledSearch(attempts, exact: exactLookup, for: song, deadline: 4) { return found }
        // Then the other spellings, together.
        if !spellings.isEmpty, let found = await pooledSearch(spellings, exact: nil, for: song, deadline: 3) { return found }
        // LRCLIB's search needs every word to match, so one odd spelling ("Dilka" for
        // "Dil Ka", a recognition typo like "Haj") finds nothing. Search on part of the
        // title instead, and accept only a record whose whole title is spelt nearly the same.
        let partial: [@Sendable () async -> Lyrics?] = Self.partialQueries(title: title, artist: artist).map { query in
            {
                guard let results = try? await self.search([.init(name: "q", value: query)]),
                      let best = Self.bestMatch(results, for: song, strict: true) else { return nil }
                return try? Self.lyrics(from: best)
            }
        }
        if let found = await Concurrent.firstInOrder(partial) { return found }
        throw Failure.notFound
    }

    private enum Answer: Sendable { case exact(Record?), found([Record]), deadline }

    /// Runs searches together (and the exact lookup, when given) and returns the lyrics of
    /// the best copy among all their results, trying the next best when one won't parse.
    private func pooledSearch(_ queries: [[URLQueryItem]], exact: (@Sendable () async -> Record?)?, for song: SongIdentity,
                              deadline seconds: Double) async -> Lyrics? {
        guard !queries.isEmpty || exact != nil else { return nil }
        let (exactRecord, pooled) = await withTaskGroup(of: Answer.self) { group -> (Record?, [Record]) in
            for query in queries { group.addTask { .found((try? await self.search(query)) ?? []) } }
            if let exact { group.addTask { .exact(await exact()) } }
            group.addTask { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)); return .deadline }
            var records: [Record] = [], seen = Set<Int>(), answered = 0
            var exactRecord: Record?
            var extended = false
            loop: for await answer in group {
                switch answer {
                case .deadline:
                    // Common words ("Hai Mera Dil") make LRCLIB's search slow: with nothing
                    // back yet, give the searches still running a while longer.
                    if records.isEmpty, !extended, answered < queries.count {
                        extended = true
                        group.addTask { try? await Task.sleep(nanoseconds: 5_000_000_000); return .deadline }
                        continue loop
                    }
                    break loop
                case .exact(let record):
                    // The copy filed under this exact song, singer and length: nothing to rank.
                    if let record, (try? Self.lyrics(from: record)) != nil { exactRecord = record; break loop }
                case .found(let result):
                    answered += 1
                    for r in result where seen.insert(r.id).inserted { records.append(r) }
                    if answered == queries.count { break loop }
                }
            }
            group.cancelAll()
            return (exactRecord, records)
        }
        if let exactRecord, let lyrics = try? Self.lyrics(from: exactRecord) { return lyrics }
        for record in Self.ranked(pooled, for: song) {
            if let lyrics = try? Self.lyrics(from: record) { return lyrics }
        }
        return nil
    }

    /// Searches on part of a title: its first three and two words, and its last three,
    /// with the artist when known. Titles of two words or fewer have nothing to drop.
    public static func partialQueries(title: String, artist: String) -> [String] {
        let words = title.split(whereSeparator: { $0 == " " }).map(String.init).filter { !$0.isEmpty }
        guard words.count >= 3 else { return [] }
        var parts = [words.prefix(3).joined(separator: " "), words.prefix(2).joined(separator: " ")]
        if words.count >= 4 { parts.append(words.suffix(3).joined(separator: " ")) }
        var out: [String] = []
        for part in parts {
            if !artist.isEmpty { out.append("\(part) \(artist)") }
            out.append(part)
        }
        return out
    }

    /// "Teri Meri (From "Bodyguard")" → "Teri Meri"; also drops "feat." and " - From …" parts.
    public static func cleanTitle(_ title: String) -> String {
        var t = title
        for pattern in [#"\s*[\(\[][^\)\]]*(from|feat|ft\.|version|remaster|lofi|slowed|reverb|official|vocals?|voice|acapella|a cappella|without music|no music|remix|mix|edit|bootleg|rework|flip|reprise|cover|bass|dj\b|8d|full song|full video|lyric|audio|video song|\bhd\b|4k)[^\)\]]*[\)\]]"#,
                        #"\s+-\s+(from|feat|ft\.).*$"#] {
            t = t.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        // "KalHoNaaHo" → "Kal Ho Naa Ho"
        if !t.contains(" "), t.count > 6 {
            t = t.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
        }
        return t.trimmingCharacters(in: .whitespaces)
    }

    /// 'Teri Meri (From "Bodyguard")' → "Bodyguard".
    public static func filmName(_ title: String) -> String? {
        guard let r = title.range(of: #"[\(\[-]\s*from\s+["“']?([^"”'\)\]]+)"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
        let film = title[r].replacingOccurrences(of: #"^[\(\[-]\s*from\s+["“']?"#, with: "", options: [.regularExpression, .caseInsensitive])
        let trimmed = film.trimmingCharacters(in: CharacterSet(charactersIn: " \"”'"))
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Other common spellings of a romanised Hindi/Urdu title, at most a few.
    public static func spellingVariants(_ title: String) -> [String] {
        let swaps: [(String, String)] = [("aa", "a"), ("ee", "i"), ("oo", "u"), ("Naa", "Na"), ("Na ", "Naa "),
                                         ("Hai", "He"), ("Hae", "Hai"), ("Hain", "Hai"), ("Main", "Mein"), ("Mein", "Main"), ("w", "v"), ("v", "w")]
        var out: [String] = []
        // "Dilka" for "Dil Ka": a word glued to its "ka/ki/ke". One variant per word split.
        let words = title.split(separator: " ").map(String.init)
        for (i, word) in words.enumerated() where word.count >= 5 {
            let lower = word.lowercased()
            guard let suffix = ["ka", "ki", "ke"].first(where: { lower.hasSuffix($0) }),
                  ScreenTextInterpreter.romanisedWords.contains(String(lower.dropLast(2))) else { continue }
            var split = words
            split[i] = String(word.dropLast(2)) + " " + (word.last!.isUppercase ? suffix.uppercased() : suffix.capitalized)
            let v = split.joined(separator: " ")
            if !out.contains(v) { out.append(v) }
            if out.count == 2 { break }
        }
        let glued = out.count
        for (a, b) in swaps where title.contains(a) {
            let v = title.replacingOccurrences(of: a, with: b)
            if !out.contains(v) { out.append(v) }
            if out.count == glued + 4 { break }
        }
        return out
    }

    /// "Rahat Fateh Ali Khan & Shreya Ghoshal" → "Rahat Fateh Ali Khan".
    public static func mainArtist(_ artist: String) -> String {
        let separators = [" & ", ", ", " x ", " X ", " feat. ", " ft. ", " and "]
        var a = artist
        for sep in separators { if let r = a.range(of: sep) { a = String(a[..<r.lowerBound]) } }
        return a.trimmingCharacters(in: .whitespaces)
    }

    func get(_ song: SongIdentity, duration: TimeInterval) async throws -> Record {
        var c = URLComponents(url: baseURL.appendingPathComponent("get"), resolvingAgainstBaseURL: false)!
        c.queryItems = [
            .init(name: "track_name", value: song.title),
            .init(name: "artist_name", value: song.artist),
            .init(name: "duration", value: String(Int(duration.rounded()))),
        ]
        if let album = song.album { c.queryItems?.append(.init(name: "album_name", value: album)) }
        return try await fetch(c.url!)
    }

    func search(_ song: SongIdentity) async throws -> [Record] {
        try await search([.init(name: "track_name", value: song.title), .init(name: "artist_name", value: song.artist)])
    }

    func search(_ query: [URLQueryItem]) async throws -> [Record] {
        var c = URLComponents(url: baseURL.appendingPathComponent("search"), resolvingAgainstBaseURL: false)!
        c.queryItems = query
        return try await fetch(c.url!)
    }

    static let gate = RequestGate(limit: 3)

    private func fetch<T: Decodable>(_ url: URL) async throws -> T {
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 8
        // LRCLIB turns away bursts (429): a few requests at a time, from every lookup together.
        await Self.gate.enter()
        var (data, response): (Data, URLResponse)
        do { (data, response) = try await session.data(for: request) } catch { await Self.gate.leave(); throw error }
        var status = (response as? HTTPURLResponse)?.statusCode ?? 0
        // Turned away anyway: once more, a moment later, and slow everyone down a little.
        if status == 429 || status == 503 {
            await Self.gate.backOff()
            do {
                try await Task.sleep(nanoseconds: 1_200_000_000)
                (data, response) = try await session.data(for: request)
            } catch { await Self.gate.leave(); throw error }
            status = (response as? HTTPURLResponse)?.statusCode ?? 0
        }
        await Self.gate.leave()
        #if DEBUG
        if !(200..<300).contains(status), status != 404 { print("[Undersong] LRCLIB \(status) for \(url.path)") }
        #endif
        if status == 404 { throw Failure.notFound }
        guard (200..<300).contains(status) else { throw Failure.http(status) }
        return try JSONDecoder().decode(T.self, from: data)
    }

    static func lyrics(from record: Record) throws -> Lyrics {
        if record.instrumental == true { throw Failure.instrumental }
        // Some uploads of Hindi and Urdu songs are an English translation filed as the lyrics
        // ("Someone comes in my dreams secretly" for Chori Chori Sapno Mein): never show one.
        if isTranslatedCopy(record) { throw Failure.notFound }
        var lyrics: Lyrics
        if let synced = record.syncedLyrics, !synced.isEmpty {
            lyrics = LRCParser.parse(synced, source: .community)
        } else if let plain = record.plainLyrics, !plain.isEmpty {
            lyrics = LRCParser.plain(plain, source: .community)
        } else {
            throw Failure.notFound
        }
        // A copy with the English translation under each line: keep only the song's own lines.
        if let title = record.trackName, namesHindustaniSong(title), lyrics.script == .latin {
            let kept = lyrics.lines.filter { $0.text.isEmpty || !isEnglishLine($0.text) }
            let sung = lyrics.lines.filter { !$0.text.isEmpty }.count
            let dropped = sung - kept.filter { !$0.text.isEmpty }.count
            if dropped >= 2, dropped * 5 >= sung { lyrics.lines = kept }
        }
        lyrics.recordID = record.id
        lyrics.recordArtist = record.artistName
        lyrics.recordTitle = record.trackName
        lyrics.duration = record.duration
        return lyrics
    }

    /// Common English words that aren't also common in romanised Hindi, Urdu or Punjabi.
    static let englishLyricWords: Set<String> = [
        "i", "you", "me", "my", "your", "is", "are", "am", "and", "of", "in", "a", "an", "it", "will", "with", "for",
        "this", "that", "what", "when", "we", "not", "dont", "can", "cant", "without", "all", "so", "on", "there", "here",
        "was", "have", "has", "who", "how", "now", "never", "always", "love", "heart", "someone", "somebody", "comes", "come",
        "keeps", "keep", "awake", "dreams", "dream", "night", "eyes", "know", "just", "like", "from", "at", "by", "if", "but",
        "or", "yes", "only", "one", "why", "where", "feel", "see", "said", "say", "her", "his", "she", "he", "they", "them",
        "our", "us", "been", "be", "would", "could", "should", "life", "world", "every", "into", "away", "again", "still",
        "let", "go", "goes", "gone", "came", "even", "more", "than", "then", "too", "very", "these", "those", "secretly",
        "beloved", "o", "oh", "its", "im", "youre", "ive", "ill", "get", "got", "give", "take", "tell", "look", "want",
    ]

    static func englishShare(_ text: String) -> (english: Double, romanised: Double, words: Int) {
        let words = TextNormalizer.tokens(text.replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "’", with: ""))
        guard !words.isEmpty else { return (0, 0, 0) }
        let english = words.filter { englishLyricWords.contains($0) && !ScreenTextInterpreter.romanisedWords.contains($0) }.count
        let romanised = words.filter { ScreenTextInterpreter.romanisedWords.contains($0) && !englishLyricWords.contains($0) }.count
        return (Double(english) / Double(words.count), Double(romanised) / Double(words.count), words.count)
    }

    static func isEnglishLine(_ text: String) -> Bool {
        let share = englishShare(text)
        return share.words >= 3 && share.english >= 0.25 && share.romanised <= 0.1
    }

    /// A title in romanised Hindi, Urdu or Punjabi: "Chori Chori Sapno Mein", "Tum Hi Ho".
    /// Words that are also English ("Main Street", "Do It", "Oh Baby") don't count.
    static func namesHindustaniSong(_ title: String) -> Bool {
        let words = TextNormalizer.tokens(cleanTitle(title))
        let strong = words.filter { ScreenTextInterpreter.romanisedWords.contains($0) && !englishLyricWords.contains($0) && !alsoEnglish.contains($0) }.count
        let english = words.filter { englishLyricWords.contains($0) }.count
        return strong > 0 && strong >= english
    }

    static let alsoEnglish: Set<String> = [
        "main", "man", "do", "to", "the", "hi", "pal", "ya", "baby", "oh", "ooh", "hey", "rang", "sang", "bin", "par", "pe",
        "nu", "di", "da", "ve", "re", "ek", "bas", "tab", "kar", "din", "le", "lo", "de", "ja", "aa", "ho", "na", "ne", "ji",
        "ab", "jab", "sab", "ko", "ka", "ke", "ki", "se", "ye", "wo", "tu", "hum", "ham", "mann", "nain", "chal", "jee", "rab",
        "baar", "toh", "hare", "fir", "mai", "mahi",
    ]

    /// An English translation uploaded as a Hindi, Urdu or Punjabi song's lyrics.
    static func isTranslatedCopy(_ record: Record) -> Bool {
        guard let title = record.trackName, namesHindustaniSong(title),
              let text = record.plainLyrics ?? record.syncedLyrics.map({ $0.replacingOccurrences(of: #"\[[0-9:.]+\]"#, with: " ", options: .regularExpression) }),
              Script.detect(in: String(text.prefix(600))) == .latin else { return false }
        let share = englishShare(text)
        return share.words >= 20 && share.english >= 0.15 && share.english > share.romanised * 3
    }

    /// One LRCLIB record by its id: the exact copy that worked before.
    public func lyrics(recordID id: Int) async throws -> Lyrics {
        try Self.lyrics(from: try await fetch(baseURL.appendingPathComponent("get/\(id)")))
    }

    /// Prefers synced lyrics, matching artist, and the closest duration (within 10 s).
    /// `strict`: for searches on part of the title, the whole title must be spelt nearly
    /// the same (spaces aside), not merely contain or be contained in the one asked for.
    /// The copies worth showing, best first: right title, then synced, singer, length, script.
    static func ranked(_ records: [Record], for song: SongIdentity, strict: Bool = false) -> [Record] {
        let artist = TextNormalizer.normalize(song.artist)
        let wanted = TextNormalizer.normalize(cleanTitle(song.title)).replacingOccurrences(of: " ", with: "")
        /// How much the record's title looks like the one we asked for (spaces and
        /// spelling variants aside): "Main Hoon Na" ≈ "Main Hu Na", not "Hustlin'".
        func titleMatch(_ r: Record) -> Double {
            guard !wanted.isEmpty else { return 1 }
            let got = TextNormalizer.normalize(cleanTitle(r.trackName ?? "")).replacingOccurrences(of: " ", with: "")
            guard !got.isEmpty else { return 0 }
            if strict {
                let t = TextNormalizer.similarity(got, wanted)
                return t >= 0.8 ? t : 0
            }
            if got.contains(wanted) || wanted.contains(got) && got.count >= 4 { return 1 }
            return TextNormalizer.similarity(got, wanted)
        }
        func score(_ r: Record) -> Double {
            var s = 0.0
            let t = titleMatch(r)
            // A search can return any song that shares a word: never show the wrong one.
            if t < 0.6 { return -10 }
            s += t * 3
            if r.syncedLyrics?.isEmpty == false {
                s += 2
                // With no length to go by (a remix), timing is what lets the lyrics follow
                // the video at all: an untimed copy only reads along.
                if song.duration == nil { s += 1.5 }
            }
            if let a = r.artistName, TextNormalizer.similarity(TextNormalizer.normalize(a), artist) > 0.7 { s += 2 }
            if let d = song.duration, let rd = r.duration {
                let diff = abs(d - rd)
                // The further off, the worse: a 400 s film cut for a 267 s video loses to a
                // copy of about the video's length, even an unsynced one.
                if diff > 10 { s -= 3 + min((diff - 10) / 60, 1.5) } else { s += 1 - diff / 10 }
            }
            if r.instrumental == true { s -= 5 }
            if isTranslatedCopy(r) { return -10 }
            // Two or three lines aren't a song's lyrics.
            if let text = r.syncedLyrics ?? r.plainLyrics,
               text.split(whereSeparator: \.isNewline)
                .filter({ !$0.replacingOccurrences(of: #"\[[0-9:.]+\]"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces).isEmpty })
                .count < 5 { return -10 }
            // With no length to go by, a snippet (a 90 s cover of the hook) loses to the whole song.
            if song.duration == nil, let d = r.duration, d < 120 { s -= 1.5 }
            // Prefer lyrics in the song's own script (Devanagari, Urdu, Arabic…) over a
            // version in English letters: they translate far better.
            // Gurmukhi less so: a Hindi song's copy in Punjabi letters is usually a fan's, and
            // Punjabi songs rarely have a copy in any other script to lose to.
            if let text = r.syncedLyrics ?? r.plainLyrics {
                switch Script.detect(in: String(text.prefix(400))) {
                case .latin: break
                case .gurmukhi: s += 0.5
                default: s += 1.5
                }
            }
            return s
        }
        return records.map { ($0, score($0)) }.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }.map(\.0)
    }

    static func bestMatch(_ records: [Record], for song: SongIdentity, strict: Bool = false) -> Record? {
        ranked(records, for: song, strict: strict).first
    }
}

/// At most `limit` requests in flight; the rest wait their turn, in order. After a
/// "too many requests", new requests start a little apart for a while.
public actor RequestGate {
    private let limit: Int
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var spacingUntil = Date.distantPast
    private var lastStart = Date.distantPast

    public init(limit: Int) { self.limit = limit }

    public func enter() async {
        if running >= limit {
            await withCheckedContinuation { waiting.append($0) }
        } else {
            running += 1
        }
        // Just after being turned away: a quarter second between starts.
        if Date() < spacingUntil {
            let wait = lastStart.addingTimeInterval(0.25).timeIntervalSinceNow
            lastStart = max(Date(), lastStart.addingTimeInterval(0.25))
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
        } else {
            lastStart = Date()
        }
    }

    public func leave() {
        if waiting.isEmpty {
            running = max(0, running - 1)
        } else {
            waiting.removeFirst().resume()   // the slot passes straight to the next in line
        }
    }

    public func backOff() { spacingUntil = Date().addingTimeInterval(20) }
}
