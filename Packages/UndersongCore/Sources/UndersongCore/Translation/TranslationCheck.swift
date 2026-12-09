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

    /// A heard line's meaning that carries an earlier line's meaning again, though the line
    /// doesn't say that line's words again: the open model, given the lines before as
    /// context, translated one of them too, in other words ("تو قرآن کے اگلے الفاظ ہیں،
    /// اُولٰئک…" after "پھر قرآن کے اگلے کیا کہتے ہیں، اُولٰئک…"). The index in `earlier`
    /// of the line it repeats, or nil.
    public static func repeatsEarlier(meaning: String, source: String, earlier: [(source: String, meaning: String)]) -> Int? {
        let mine = runs(meaning)
        guard !mine.isEmpty else { return nil }
        let heard = runs(source)
        for (k, line) in earlier.enumerated() {
            let theirs = runs(line.meaning)
            // A short meaning ("Yes.", "اللہ اکبر") can rightly come again.
            guard theirs.count >= 16 else { continue }
            let carried = Double(theirs.intersection(mine).count) / Double(theirs.count)
            guard carried >= 0.5 else { continue }
            // The line says those words again itself: its meaning rightly does too.
            let said = runs(line.source)
            if !said.isEmpty, Double(said.intersection(heard).count) / Double(said.count) >= 0.3 { continue }
            return k
        }
        return nil
    }

    /// Runs of four letters (a space between words counts as one), with marks, case and
    /// punctuation left out: what two wordings of the same words share.
    static func runs(_ text: String) -> Set<String> {
        let plain = text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil).lowercased()
        var letters: [Character] = []
        for c in plain {
            if c.isLetter || c.isNumber {
                letters.append(c)
            } else if letters.last != " ", !letters.isEmpty {
                letters.append(" ")
            }
        }
        if letters.last == " " { letters.removeLast() }
        guard letters.count >= 4 else { return [] }
        return Set((0...(letters.count - 4)).map { String(letters[$0..<($0 + 4)]) })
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
