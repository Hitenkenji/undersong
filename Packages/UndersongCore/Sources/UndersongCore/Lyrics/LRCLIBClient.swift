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
        let attempts: [[URLQueryItem]] = [
            [.init(name: "track_name", value: song.title), .init(name: "artist_name", value: song.artist)],
            [.init(name: "track_name", value: title), .init(name: "artist_name", value: artist)],
            [.init(name: "q", value: "\(title) \(artist)")],
            [.init(name: "track_name", value: title)],
        ]
        for query in attempts {
            guard let results = try? await search(query), let best = Self.bestMatch(results, for: song),
                  let lyrics = try? Self.lyrics(from: best) else { continue }
            return lyrics
        }
        throw Failure.notFound
    }

    /// "Teri Meri (From "Bodyguard")" → "Teri Meri"; also drops "feat." and " - From …" parts.
    public static func cleanTitle(_ title: String) -> String {
        var t = title
        for pattern in [#"\s*[\(\[][^\)\]]*(from|feat|ft\.|version|remaster|lofi|slowed|reverb|official)[^\)\]]*[\)\]]"#,
                        #"\s+-\s+(from|feat|ft\.).*$"#] {
            t = t.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        // "KalHoNaaHo" → "Kal Ho Naa Ho"
        if !t.contains(" "), t.count > 6 {
            t = t.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
        }
        return t.trimmingCharacters(in: .whitespaces)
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
        if let synced = record.syncedLyrics, !synced.isEmpty { return LRCParser.parse(synced, source: .community) }
        if let plain = record.plainLyrics, !plain.isEmpty { return LRCParser.plain(plain, source: .community) }
        throw Failure.notFound
    }

    /// Prefers synced lyrics, matching artist, and the closest duration (within 10 s).
    static func bestMatch(_ records: [Record], for song: SongIdentity) -> Record? {
        let artist = TextNormalizer.normalize(song.artist)
        func score(_ r: Record) -> Double {
            var s = 0.0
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
