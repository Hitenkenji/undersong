import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Plain lyrics from lyrics.ovh, a free public lyrics API with no key. Fetched on the
/// device like LRCLIB; nothing is stored on Undersong's servers. Plain lyrics have no
/// timing, so the app lines them up with the singing as it listens.
public struct LyricsOvhClient: Sendable {
    public var baseURL = URL(string: "https://api.lyrics.ovh/v1")!
    private let session: URLSession

    public init(session: URLSession = .shared) { self.session = session }

    public func lyrics(for song: SongIdentity) async throws -> Lyrics {
        let title = LRCLIBClient.cleanTitle(song.title)
        let artists = [song.artist, LRCLIBClient.mainArtist(song.artist)]
        for artist in Array(Set(artists)) where !artist.isEmpty {
            let url = baseURL.appendingPathComponent(artist).appendingPathComponent(title)
            var request = URLRequest(url: url)
            request.timeoutInterval = 8
            guard let (data, response) = try? await session.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { continue }
            struct Body: Decodable { var lyrics: String? }
            if let text = try? JSONDecoder().decode(Body.self, from: data).lyrics,
               text.split(whereSeparator: \.isNewline).count >= 4 {
                return LRCParser.plain(text, source: .community)
            }
        }
        throw LRCLIBClient.Failure.notFound
    }
}

/// Running several lookups at once.
public enum Concurrent {
    /// Runs every job at once and returns the result of the first job, in the given order,
    /// that has one, as soon as every job before it has finished without one. The rest are
    /// cancelled.
    public static func firstInOrder<T: Sendable>(_ jobs: [@Sendable () async -> T?]) async -> T? {
        guard !jobs.isEmpty else { return nil }
        return await withTaskGroup(of: (Int, T?).self) { group in
            for (i, job) in jobs.enumerated() { group.addTask { (i, await job()) } }
            var results: [Int: T?] = [:]
            var next = 0
            for await (i, value) in group {
                results[i] = .some(value)
                while next < jobs.count, let done = results[next] {
                    if let value = done {
                        group.cancelAll()
                        return value
                    }
                    next += 1
                }
            }
            return nil
        }
    }
}

/// Tries free, open lyrics sources in order until one has the song:
/// LRCLIB (synced, with title and spelling variants), then lyrics.ovh (plain text).
/// Sites whose terms forbid copying lyrics (Genius, AZLyrics…) are deliberately not used.
/// When everything misses, the app falls back to translating what it hears.
public struct LyricsFinder: Sendable {
    public struct Found: Sendable {
        public var lyrics: Lyrics
        public var sourceName: String
        public init(lyrics: Lyrics, sourceName: String) {
            self.lyrics = lyrics
            self.sourceName = sourceName
        }
    }

    public var lrclib = LRCLIBClient()
    public var ovh = LyricsOvhClient()
    /// False in builds that mustn't use community lyrics (they aren't licensed): every
    /// lookup then finds nothing, and the app takes the words from captions and the singing.
    public var isEnabled = true
    /// Called with each step, e.g. ("LRCLIB", true), for logging.
    public var onAttempt: (@Sendable (String, Bool) -> Void)?

    public init() {}

    /// Every source at once: LRCLIB's timed lyrics win, lyrics.ovh's plain text is ready
    /// the moment LRCLIB comes up empty.
    public func find(_ song: SongIdentity) async -> Found? {
        guard isEnabled else { return nil }
        let jobs: [@Sendable () async -> Found?] = [
            {
                let lyrics = try? await lrclib.lyrics(for: song)
                onAttempt?("LRCLIB", lyrics != nil)
                return lyrics.map { Found(lyrics: $0, sourceName: "LRCLIB") }
            },
            {
                let lyrics = try? await ovh.lyrics(for: song)
                onAttempt?("lyrics.ovh", lyrics != nil)
                return lyrics.map { Found(lyrics: $0, sourceName: "lyrics.ovh") }
            },
        ]
        return await Concurrent.firstInOrder(jobs)
    }

    /// Recognises a song from the words being sung, for when song recognition can't
    /// (mashups, remixes, live and sped-up versions): LRCLIB's search also looks inside
    /// lyrics, so the sung words find candidates, and the aligner checks each one really
    /// matches what was heard, in order. `queries` are the heard words in the scripts
    /// worth trying (as heard, and in English letters).
    /// Called with each words query and its top results, for logging.
    public var onSearch: (@Sendable (String, [String]) -> Void)?

    public func identify(byWords heard: [HeardWord], queries: [String]) async -> (identity: SongIdentity, lyrics: Lyrics, confidence: Double)? {
        guard isEnabled else { return nil }
        var best: (SongIdentity, Lyrics, Double)?
        var seen = Set<Int>()
        for query in queries where query.split(separator: " ").count >= 4 {
            guard let records = try? await lrclib.search([URLQueryItem(name: "q", value: String(query.prefix(120)))]) else { continue }
            onSearch?(query, records.prefix(3).map { "\($0.trackName ?? "?") / \($0.artistName ?? "?")" })
            // Over 8 minutes is a jukebox or a medley file, not this song alone.
            for record in records.prefix(8) where seen.insert(record.id).inserted && record.instrumental != true && (record.duration ?? 0) <= 480 {
                guard let lyrics = try? LRCLIBClient.lyrics(from: record),
                      let match = LyricAligner(lyrics: lyrics).align(heard),
                      match.matchedWords >= 4, match.confidence >= 0.55 else { continue }
                if match.confidence > (best?.2 ?? 0) {
                    let identity = SongIdentity(title: record.trackName ?? "Unknown song", artist: record.artistName ?? "",
                                                album: record.albumName, duration: record.duration)
                    best = (identity, lyrics, match.confidence)
                }
            }
            if best != nil { break }
        }
        onAttempt?("words", best != nil)
        return best.map { (identity: $0.0, lyrics: $0.1, confidence: $0.2) }
    }

    /// Checks a suggested title (from the backend, whose artist and film are often wrong)
    /// against the heard words: every LRCLIB song with a title like it is aligned with
    /// the singing, and the best one that really matches wins. `heard` holds the words in
    /// each script worth trying.
    public func check(title: String, heard: [[HeardWord]]) async -> (identity: SongIdentity, lyrics: Lyrics, confidence: Double)? {
        guard isEnabled else { return nil }
        let clean = LRCLIBClient.cleanTitle(title)
        let words = clean.split(separator: " ")
        var queries: [[URLQueryItem]] = [[URLQueryItem(name: "track_name", value: clean)], [URLQueryItem(name: "q", value: clean)]]
        // A half-remembered title ("Are Re Yeh Kya Hua" for "Are Re Are"): its opening words.
        if words.count > 3 { queries.append([URLQueryItem(name: "q", value: words.prefix(3).joined(separator: " "))]) }
        var best: (SongIdentity, Lyrics, Double)?
        var seen = Set<Int>()
        for query in queries {
            guard let records = try? await lrclib.search(query) else { continue }
            // Over 8 minutes is a jukebox or a medley file, not this song alone.
            for record in records.prefix(8) where seen.insert(record.id).inserted && record.instrumental != true && (record.duration ?? 0) <= 480 {
                guard let lyrics = try? LRCLIBClient.lyrics(from: record) else { continue }
                let aligner = LyricAligner(lyrics: lyrics)
                guard let match = heard.compactMap({ aligner.align($0) }).max(by: { $0.confidence < $1.confidence }),
                      match.matchedWords >= 6, match.confidence >= 0.5, match.confidence > (best?.2 ?? 0) else { continue }
                let identity = SongIdentity(title: record.trackName ?? title, artist: record.artistName ?? "",
                                            album: record.albumName, duration: record.duration)
                best = (identity, lyrics, match.confidence)
            }
            onSearch?("title: \(query.first?.value ?? "")", records.prefix(3).map { "\($0.trackName ?? "?") / \($0.artistName ?? "?")" })
            if best != nil { break }
        }
        return best.map { (identity: $0.0, lyrics: $0.1, confidence: $0.2) }
    }

    /// A remix's (or other version's) own lyrics, when LRCLIB has that version: its name
    /// must carry the version's words ("Farooq Got Audio Remix") and, when the video's length
    /// is known, last about as long. Its timing then follows the version itself.
    public func findVersion(of song: String, label: String, length: TimeInterval?) async -> (SongIdentity, Found)? {
        guard isEnabled else { return nil }
        let labelTokens = Set(TextNormalizer.tokens(label).filter { $0.count >= 3 })
        // The remixer's name ("FarooqGotAudio") tells versions apart; "remix", "lofi" don't.
        let generic: Set<String> = ["remix", "mix", "edit", "version", "lofi", "slowed", "reverb", "sped", "bootleg", "rework",
                                    "flip", "cover", "official", "audio", "video", "the", "and", "club", "extended", "radio", "original"]
        let distinctive = labelTokens.subtracting(generic)
        let songKey = TextNormalizer.normalize(LRCLIBClient.cleanTitle(song)).replacingOccurrences(of: " ", with: "")
        guard !labelTokens.isEmpty, !songKey.isEmpty else { return nil }
        var seen = Set<Int>()
        for query in ["\(song) \(label)", "\(song) remix"] {
            guard let records = try? await lrclib.search([URLQueryItem(name: "q", value: query)]) else { continue }
            onSearch?("version: \(query)", records.prefix(3).map { "\($0.trackName ?? "?") / \($0.artistName ?? "?")" })
            for record in records.prefix(10) where seen.insert(record.id).inserted && record.instrumental != true {
                let name = TextNormalizer.normalize((record.trackName ?? "") + " " + (record.artistName ?? ""))
                let nameKey = TextNormalizer.normalize(record.trackName ?? "").replacingOccurrences(of: " ", with: "")
                let squashed = name.replacingOccurrences(of: " ", with: "")
                let shared = labelTokens.filter { squashed.contains($0) }.count
                // The same song, in this version: the remixer named ("Farooq Got Audio" for
                // "FarooqGotAudio"), not just any "Remix" (a LO-FI remix is another version).
                guard nameKey.contains(songKey) || songKey.contains(nameKey) && nameKey.count >= 4,
                      shared >= max(1, (labelTokens.count + 1) / 2),
                      distinctive.allSatisfy({ squashed.contains($0) }) else { continue }
                // A label with nothing but "Remix" in it: only the length can tell which one.
                if distinctive.isEmpty, length == nil || record.duration == nil { continue }
                if let length, let d = record.duration, abs(d - length) > 4 { continue }
                // Only a timed copy: an untimed one of the remix has nothing over the original's
                // timed lyrics, which the remix's singing can be followed on.
                guard let lyrics = try? LRCLIBClient.lyrics(from: record), lyrics.isSynced,
                      lyrics.lines.filter({ !$0.text.isEmpty }).count >= 4 else { continue }
                let identity = SongIdentity(title: record.trackName ?? song, artist: record.artistName ?? "", duration: record.duration)
                return (identity, Found(lyrics: lyrics, sourceName: "LRCLIB (this version)"))
            }
        }
        return nil
    }

    /// Tries each guess from a title (see `MediaTitleParser`) until one has lyrics.
    /// Three at a time, so a title's likeliest guesses are looked up together; the first in
    /// order with lyrics wins.
    public func find(candidates: [SongIdentity]) async -> (SongIdentity, Found)? {
        guard isEnabled else { return nil }
        // Guesses often share a title and differ only in the artist ("Meri Mehbooba" with
        // "Pardes", with the singer, with none). Each lookup already searches the title
        // alone too, so one per title is enough; more only gets LRCLIB to slow us down.
        var seenTitles = Set<String>()
        let all = Array(candidates.filter { seenTitles.insert(TextNormalizer.normalize(LRCLIBClient.cleanTitle($0.title))).inserted }.prefix(6))
        for start in stride(from: 0, to: all.count, by: 2) {
            let jobs: [@Sendable () async -> (SongIdentity, Found)?] = all[start..<min(all.count, start + 2)].map { candidate in
                { await self.find(candidate).map { (candidate, $0) } }
            }
            if let hit = await Concurrent.firstInOrder(jobs) { return hit }
        }
        return nil
    }
}
