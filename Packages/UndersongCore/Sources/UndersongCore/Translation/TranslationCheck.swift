import Foundation

/// Checks a translated line as it comes back from an online model. Now and then one answers
/// Urdu in English letters ("Unke liye sirf chaar…") instead of Urdu's own, or, given the
/// lines before as context, translates those too into one long paragraph.
public enum TranslationCheck {
    public enum Problem: String, Sendable {
        /// In English letters, for a language written in its own (Urdu, Hindi, Arabic…).
        case romanised
        /// Far longer than its line: the lines given as context translated with it.
        case overlong
    }

    public static func problem(meaning: String, source: String, target: SongLanguage, hadContext: Bool) -> Problem? {
        let words = meaning.split(whereSeparator: \.isWhitespace)
        if target.script != .latin, words.count >= 2, Script.detect(in: meaning) == .latin { return .romanised }
        if hadContext, meaning.count > source.count * 3 + 40 { return .overlong }
        return nil
    }

    /// A Hindustani translation that came back in English letters, written in the target's
    /// own letters when nearly every word is a spelling the converter knows; nil otherwise,
    /// so it's left as it came (Roman Urdu reads better than a misspelled guess).
    public static func inTargetLetters(_ meaning: String, target: SongLanguage) -> String? {
        let display: DisplayScript
        switch target {
        case .urdu: display = .urdu
        case .hindi: display = .devanagari
        case .punjabi: display = .gurmukhi
        default: return nil
        }
        let converted = ScriptConverter.convert(meaning, from: .latin, language: target, to: display)
        return converted.certainty >= 0.75 ? converted.text : nil
    }
}
