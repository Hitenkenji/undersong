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
        // The line's own letters decide, except within one script family (Urdu, Farsi and
        // Arabic share letters) or for lyrics already in English letters.
        let detected = Script.detect(in: text)
        let script: Script
        if let language, language.script == detected || detected == .latin
            || ([.arabic, .persian, .nastaliq].contains(language.script) && [.arabic, .persian, .nastaliq].contains(detected)) {
            script = language.script == .latin ? detected : language.script
        } else {
            script = detected
        }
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
        case .cyrillic:
            return Result(text: CyrillicRomanizer.romanize(text, uzbek: language == .uzbek), certainty: 1)
        case .han:
            // Pinyin: with tone marks for learners, without for singing along.
            return Result(text: readings(text, locale: "zh-Hans", keepTones: style == .scholarly), certainty: 0.9)
        case .japanese:
            // Romaji, from each word's reading (kanji included).
            return Result(text: readings(text, locale: "ja", keepTones: false), certainty: 0.85)
        }
    }

    /// Each word's reading in Latin letters, from the system's word tokenizer: pinyin for
    /// Chinese, romaji for Japanese (kanji read in context, not one by one).
    static func readings(_ text: String, locale: String, keepTones: Bool) -> String {
        #if canImport(Darwin)
        let cf = text as CFString
        let range = CFRange(location: 0, length: CFStringGetLength(cf))
        guard let tokenizer = CFStringTokenizerCreate(nil, cf, range, kCFStringTokenizerUnitWord, Locale(identifier: locale) as CFLocale) else {
            return systemLatin(text)
        }
        var words: [String] = []
        var last = 0
        while CFStringTokenizerAdvanceToNextToken(tokenizer) != [] {
            let token = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            // Keep punctuation and spaces between words as they were.
            if token.location > last {
                let gap = (text as NSString).substring(with: NSRange(location: last, length: token.location - last))
                    .trimmingCharacters(in: .whitespaces)
                if !gap.isEmpty { words.append(gap) }
            }
            let original = (text as NSString).substring(with: NSRange(location: token.location, length: token.length))
            var latin = (CFStringTokenizerCopyCurrentTokenAttribute(tokenizer, kCFStringTokenizerAttributeLatinTranscription) as? String) ?? systemLatin(original)
            if !keepTones { latin = latin.applyingTransform(.stripCombiningMarks, reverse: false) ?? latin }
            words.append(latin)
            last = token.location + token.length
        }
        return words.joined(separator: " ")
        #else
        return text
        #endif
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
