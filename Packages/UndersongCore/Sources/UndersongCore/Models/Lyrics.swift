import Foundation

/// Identifies a song across sources (Shazam, Apple Music, LRCLIB).
public struct SongIdentity: Codable, Hashable, Sendable {
    public var title: String
    public var artist: String
    public var album: String?
    /// Track duration in seconds, used to pick the right version on LRCLIB.
    public var duration: TimeInterval?
    public var isrc: String?
    public var appleMusicID: String?

    public init(title: String, artist: String, album: String? = nil, duration: TimeInterval? = nil,
                isrc: String? = nil, appleMusicID: String? = nil) {
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.isrc = isrc
        self.appleMusicID = appleMusicID
    }

    /// Stable key for history and the free-tier counter. ISRC wins when present,
    /// otherwise a normalised "artist – title".
    public var stableKey: String {
        if let isrc, !isrc.isEmpty { return "isrc:" + isrc.uppercased() }
        return "meta:" + TextNormalizer.normalize(artist) + "|" + TextNormalizer.normalize(title)
    }
}

/// Where a set of lyric lines came from. Shown to the user as a small badge.
public enum LyricsSource: String, Codable, Sendable {
    /// LRCLIB community lyrics, fetched by the device (opt-in).
    case community
    /// Captions exposed by the player (Safari extension on YouTube, for example).
    case captions
    /// Transcribed live from the audio; accuracy may be lower.
    case audio
    /// Pasted or imported (.lrc) by the user.
    case user
}

public struct LyricWord: Codable, Hashable, Sendable {
    public var text: String
    /// Start time within the song, if known (enhanced LRC or speech timestamps).
    public var start: TimeInterval?

    public init(text: String, start: TimeInterval? = nil) {
        self.text = text
        self.start = start
    }
}

public struct LyricLine: Codable, Hashable, Sendable, Identifiable {
    public var id: Int
    /// Start time within the original recording. `nil` for unsynced (plain) lyrics.
    public var start: TimeInterval?
    public var text: String
    public var words: [LyricWord]
    /// Filled in lazily by the translation and transliteration steps.
    public var translation: String?
    public var transliteration: String?
    /// What a translation alone can't carry: the idiom, poetic image or wordplay in the
    /// line ("Chaudhvin ka chand: the full moon, an old way of saying 'my beautiful one'").
    public var note: String?
    public var source: LyricsSource

    public init(id: Int, start: TimeInterval?, text: String, words: [LyricWord]? = nil,
                translation: String? = nil, transliteration: String? = nil, note: String? = nil, source: LyricsSource) {
        self.id = id
        self.start = start
        self.text = text
        self.words = words ?? text.split(whereSeparator: \.isWhitespace).map { LyricWord(text: String($0)) }
        self.translation = translation
        self.transliteration = transliteration
        self.note = note
        self.source = source
    }
}

public struct Lyrics: Codable, Hashable, Sendable {
    public var lines: [LyricLine]
    public var language: SongLanguage?
    public var source: LyricsSource
    /// The LRCLIB record these came from, so a copy that worked can be found again (and
    /// pointed to for other listeners) without anyone storing the text.
    public var recordID: Int?
    /// That record's artist and length, to tell an original from a remix's own copy.
    public var recordArtist: String?
    /// That record's song title, as the lyrics site files it.
    public var recordTitle: String?
    public var duration: TimeInterval?

    public init(lines: [LyricLine], language: SongLanguage? = nil, source: LyricsSource) {
        self.lines = lines
        self.language = language
        self.source = source
    }

    public var isSynced: Bool { lines.contains { $0.start != nil } }
    public var script: Script { Script.detect(in: lines.prefix(12).map(\.text).joined(separator: " ")) }
}
