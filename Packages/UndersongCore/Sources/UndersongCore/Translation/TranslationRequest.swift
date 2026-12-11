import Foundation

/// A lyric translation request, sent to whichever provider is available:
/// Apple's on-device Translation where it supports the language pair, otherwise the
/// cloud model behind Undersong's API.
public struct TranslationRequest: Codable, Hashable, Sendable {
    public var song: SongIdentity
    public var source: SongLanguage?
    public var target: SongLanguage
    public var lines: [String]
    /// Ask for a looser "poetic" rendering alongside the faithful one.
    public var includePoetic: Bool
    /// Ask for short notes on idioms, wordplay and poetic references.
    public var includeNotes: Bool
    /// The lines sung just before these, for context only (live lines heard as the song plays).
    public var context: [String]?
    /// The lines were written down from the singing, so a word may be misheard: the
    /// translator should go by what was most likely sung.
    public var heard: Bool?
    /// The lines are speech written out live (a talk, a lecture, a video), not song lyrics.
    public var speech: Bool?
    /// For each line (in order) that grew from earlier words, the meaning those had: an
    /// answer without most of it left the line's start out (see `TranslationCheck.dropsEarlier`).
    public var earlier: [String?]?

    public init(song: SongIdentity, source: SongLanguage?, target: SongLanguage, lines: [String],
                includePoetic: Bool = false, includeNotes: Bool = true, context: [String]? = nil, heard: Bool? = nil) {
        self.song = song
        self.source = source
        self.target = target
        self.lines = lines
        self.includePoetic = includePoetic
        self.includeNotes = includeNotes
        self.context = context
        self.heard = heard
    }
}

public struct TranslatedLine: Codable, Hashable, Sendable {
    public var index: Int
    public var meaning: String
    public var poetic: String?
    public var transliteration: String?
    public var note: String?

    public init(index: Int, meaning: String, poetic: String? = nil, transliteration: String? = nil, note: String? = nil) {
        self.index = index
        self.meaning = meaning
        self.poetic = poetic
        self.transliteration = transliteration
        self.note = note
    }
}

public protocol LyricsTranslating: Sendable {
    func translate(_ request: TranslationRequest) async throws -> [TranslatedLine]
}

/// Builds the model prompt used by the cloud provider. Kept here so the iPhone app,
/// the Safari extension and the future backend all ask for the same thing.
public enum TranslationPrompt {
    public static func system(for request: TranslationRequest) -> String {
        let from = request.source?.displayName ?? "the original language"
        return """
        You translate song lyrics from \(from) into \(request.target.displayName) for a karaoke app.
        Song lyrics are full of poetry, slang, metaphor and double meanings. For each numbered line:
        - "meaning": a faithful, natural translation of what the line means (not word-for-word).
        - "transliteration": the original line in casual Latin letters as fans write it online \
        (for Urdu/Hindi: "dil", "mohabbat", "zindagi"; for Farsi: "eshgh", "del"; for Arabic: "habibi").
        \(request.includePoetic ? "- \"poetic\": a looser version that keeps the feeling and could be sung.\n" : "")\
        \(request.includeNotes ? "- \"note\": only when needed, one short sentence explaining an idiom, poetic reference (ghazal imagery, Sufi terms) or wordplay a literal translation would miss.\n" : "")\
        Write every "meaning" in \(request.target.displayName), whatever language the lines or these instructions are in.\(scriptRule(request.target))
        Keep the same number of lines, in order. Never add lines that are not in the input.
        Reply with JSON only: {"lines":[{"index":0,"meaning":"...","transliteration":"..."}]}
        """
    }

    /// " Write it in Urdu script…": the meaning in the target's own letters (an open model
    /// answered Urdu in Roman Urdu, as its transliteration examples are written).
    static func scriptRule(_ target: SongLanguage) -> String {
        let script: String
        switch target {
        case .urdu: script = "Urdu script (the Arabic letters Urdu is written in), never Roman Urdu"
        case .hindi: script = "Devanagari, never Roman Hindi"
        case .punjabi: script = "Gurmukhi"
        case .arabic: script = "Arabic script"
        case .persian: script = "Persian script"
        case .russian: script = "Cyrillic"
        case .korean: script = "Hangul"
        case .chinese: script = "Chinese characters"
        case .japanese: script = "Japanese script"
        default: return ""
        }
        return " Write it in \(script): only \"transliteration\" is in Latin letters."
    }

    public static func user(for request: TranslationRequest) -> String {
        var s = "Song: \(request.song.title) by \(request.song.artist)\n"
        for (i, line) in request.lines.enumerated() { s += "\(i). \(line)\n" }
        return s
    }

    /// Parses the model's JSON reply, tolerating code fences around it.
    public static func parse(_ reply: String) throws -> [TranslatedLine] {
        struct Envelope: Decodable { var lines: [TranslatedLine] }
        var body = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = body.firstIndex(of: "{"), let end = body.lastIndex(of: "}") {
            body = String(body[start...end])
        }
        return try JSONDecoder().decode(Envelope.self, from: Data(body.utf8)).lines
    }
}
