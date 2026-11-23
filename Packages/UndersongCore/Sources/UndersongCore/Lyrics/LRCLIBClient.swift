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
        if let duration = song.duration, let record = try? await get(song, duration: duration) {
            return try Self.lyrics(from: record)
        }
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
        for variant in Self.spellingVariants(title) where variant != title {
            attempts.append([.init(name: "track_name", value: variant)])
        }
        for query in attempts {
            guard let results = try? await search(query), let best = Self.bestMatch(results, for: song),
                  let lyrics = try? Self.lyrics(from: best) else { continue }
            return lyrics
        }
        // LRCLIB's search needs every word to match, so one odd spelling ("Dilka" for
        // "Dil Ka", a recognition typo like "Haj") finds nothing. Search on part of the
        // title instead, and accept only a record whose whole title is spelt nearly the same.
        for query in Self.partialQueries(title: title, artist: artist) {
            guard let results = try? await search([.init(name: "q", value: query)]),
                  let best = Self.bestMatch(results, for: song, strict: true),
                  let lyrics = try? Self.lyrics(from: best) else { continue }
            return lyrics
        }
        throw Failure.notFound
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
                                         ("Hai", "He"), ("Main", "Mein"), ("Mein", "Main"), ("w", "v"), ("v", "w")]
        var out: [String] = []
        for (a, b) in swaps where title.contains(a) {
            let v = title.replacingOccurrences(of: a, with: b)
            if !out.contains(v) { out.append(v) }
            if out.count == 4 { break }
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

    private func fetch<T: Decodable>(_ url: URL) async throws -> T {
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 8
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { throw Failure.notFound }
        guard (200..<300).contains(status) else { throw Failure.http(status) }
        return try JSONDecoder().decode(T.self, from: data)
    }

    static func lyrics(from record: Record) throws -> Lyrics {
        if record.instrumental == true { throw Failure.instrumental }
        var lyrics: Lyrics
        if let synced = record.syncedLyrics, !synced.isEmpty {
            lyrics = LRCParser.parse(synced, source: .community)
        } else if let plain = record.plainLyrics, !plain.isEmpty {
            lyrics = LRCParser.plain(plain, source: .community)
        } else {
            throw Failure.notFound
        }
        lyrics.recordID = record.id
        lyrics.recordArtist = record.artistName
        lyrics.duration = record.duration
        return lyrics
    }

    /// One LRCLIB record by its id: the exact copy that worked before.
    public func lyrics(recordID id: Int) async throws -> Lyrics {
        try Self.lyrics(from: try await fetch(baseURL.appendingPathComponent("get/\(id)")))
    }

    /// Prefers synced lyrics, matching artist, and the closest duration (within 10 s).
    /// `strict`: for searches on part of the title, the whole title must be spelt nearly
    /// the same (spaces aside), not merely contain or be contained in the one asked for.
    static func bestMatch(_ records: [Record], for song: SongIdentity, strict: Bool = false) -> Record? {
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
            if r.syncedLyrics?.isEmpty == false { s += 2 }
            if let a = r.artistName, TextNormalizer.similarity(TextNormalizer.normalize(a), artist) > 0.7 { s += 2 }
            if let d = song.duration, let rd = r.duration {
                let diff = abs(d - rd)
                if diff > 10 { s -= 3 } else { s += 1 - diff / 10 }
            }
            if r.instrumental == true { s -= 5 }
            // Prefer lyrics in the song's own script (Devanagari, Urdu, Arabic…) over a
            // version in English letters: they translate far better.
            if let text = r.syncedLyrics ?? r.plainLyrics, Script.detect(in: String(text.prefix(400))) != .latin { s += 1.5 }
            return s
        }
        return records.max { score($0) < score($1) }.flatMap { score($0) > 0 ? $0 : nil }
    }
}
