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

/// Tries free, open lyrics sources in order until one has the song:
/// LRCLIB (synced, with title and spelling variants), then lyrics.ovh (plain text).
/// Sites whose terms forbid copying lyrics (Genius, AZLyrics…) are deliberately not used.
/// When everything misses, the app falls back to translating what it hears.
public struct LyricsFinder: Sendable {
    public struct Found: Sendable {
        public var lyrics: Lyrics
        public var sourceName: String
    }

    public var lrclib = LRCLIBClient()
    public var ovh = LyricsOvhClient()
    /// Called with each step, e.g. ("LRCLIB", true), for logging.
    public var onAttempt: (@Sendable (String, Bool) -> Void)?

    public init() {}

    public func find(_ song: SongIdentity) async -> Found? {
        if let lyrics = try? await lrclib.lyrics(for: song) {
            onAttempt?("LRCLIB", true)
            return Found(lyrics: lyrics, sourceName: "LRCLIB")
        }
        onAttempt?("LRCLIB", false)
        if let lyrics = try? await ovh.lyrics(for: song) {
            onAttempt?("lyrics.ovh", true)
            return Found(lyrics: lyrics, sourceName: "lyrics.ovh")
        }
        onAttempt?("lyrics.ovh", false)
        return nil
    }

    /// Tries each guess from a title (see `MediaTitleParser`) until one has lyrics.
    public func find(candidates: [SongIdentity]) async -> (SongIdentity, Found)? {
        for candidate in candidates.prefix(6) {
            if let found = await find(candidate) { return (candidate, found) }
        }
        return nil
    }
}
