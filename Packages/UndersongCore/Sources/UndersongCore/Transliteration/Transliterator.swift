import Foundation

public enum RomanizationStyle: String, Codable, CaseIterable, Sendable {
    /// How fans write lyrics online: "dil", "mohabbat", "zindagi".
    case casual
    /// With diacritics for learners: "dil", "mohabbat", "zindagī".
    case scholarly
}

/// Karaoke-mode transliteration: spells the original lyric in Latin letters.
///
/// Rule-based for well-defined scripts. Urdu, Farsi and Arabic usually omit short vowels,
/// so those go through a lexicon of common song words first and a vowel heuristic after.
/// `Result.certainty` tells the app when a line is worth sending to the model pass.
public enum Transliterator {
    public struct Result: Equatable, Sendable {
        public var text: String
        /// 0…1: share of words produced by an exact rule or the lexicon rather than a guess.
        public var certainty: Double
    }

    public static func romanize(_ text: String, language: SongLanguage? = nil, style: RomanizationStyle = .casual) -> Result {
        let script = language?.script ?? Script.detect(in: text)
        switch script {
        case .devanagari:
            return Result(text: DevanagariRomanizer.romanize(text, style: style), certainty: 1)
        case .arabic, .persian, .nastaliq:
            let lang: SongLanguage = language ?? (script == .nastaliq ? .urdu : script == .persian ? .persian : .arabic)
            return ArabicScriptRomanizer.romanize(text, language: lang, style: style)
        case .latin:
            return Result(text: text, certainty: 1)
        case .gurmukhi, .hangul:
            return Result(text: systemLatin(text), certainty: 0.8)
        }
    }

    /// Falls back to ICU's Any-Latin transform where Foundation provides it.
    static func systemLatin(_ text: String) -> String {
        #if canImport(Darwin)
        let latin = text.applyingTransform(.toLatin, reverse: false) ?? text
        return latin.applyingTransform(.stripCombiningMarks, reverse: false) ?? latin
        #else
        return text
        #endif
    }
}
