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
        /// Letters of a script neither language is written in: the open model slipped into
        /// another language mid-word ("ایسے لوگ нагر انعام پاتے ہیں").
        case strayScript
        /// Far shorter than its line: part of it left out (the open model, given a line that
        /// runs on from the one before, translated only its last sentence).
        case tooShort
        /// For a line that grew, without most of what its earlier words' meaning said: the
        /// open model dropped the line's start and answered the rest (a quote at its end).
        case dropsEarlier
    }

    /// Whether `meaning`, for a line that grew from words whose meaning was `earlier`, keeps
    /// under a third of that meaning's words: "…make a mockery of it, and would not focus
    /// on it. The Quran says: \"Ma Rabbim min dhikrin any reminder" came back as the quote
    /// alone, though its words up to "Ma" had come back whole.
    public static func dropsEarlier(meaning: String, earlier: String) -> Bool {
        func words(_ text: String) -> Set<String> {
            Set(text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" }).map(String.init))
        }
        let had = words(earlier)
        guard had.count >= 6 else { return false }
        return Double(had.intersection(words(meaning)).count) < Double(had.count) / 3
    }

    public static func problem(meaning: String, source: String, target: SongLanguage, hadContext: Bool) -> Problem? {
        let words = meaning.split(whereSeparator: \.isWhitespace)
        if target.script != .latin, words.count >= 2, Script.detect(in: meaning) == .latin { return .romanised }
        if !strayWords(in: meaning, source: source, target: target).isEmpty { return .strayScript }
        if hadContext, meaning.count > source.count * 3 + 40 { return .overlong }
        let sourceWords = source.split(whereSeparator: \.isWhitespace).count
        if sourceWords >= 8, Double(meaning.count) < Double(source.count) * shortest(target) { return .tooShort }
        // Or a few words for a long line (six for twenty): its letters alone passed, the
        // words kept being long ones. Not where words go unspaced (Chinese, Japanese).
        let unspaced: Set<Script> = [.han, .japanese]
        if sourceWords >= 12, !unspaced.contains(target.script), !unspaced.contains(Script.detect(in: source)),
           Double(words.count) < Double(sourceWords) * 0.35 { return .tooShort }
        return nil
    }

    /// How short a meaning can rightly be, as a share of its line's letters: Chinese and
    /// Japanese say in a few characters what takes a sentence in letters.
    private static func shortest(_ target: SongLanguage) -> Double {
        switch target.script {
        case .han, .japanese: 0.15
        case .hangul: 0.25
        default: 0.4
        }
    }

    /// The words of `meaning` with letters of a script it shouldn't have: not the target's,
    /// the line's own, Latin (a name, "(Quran 39:18)") or Arabic (ﷺ, a quoted ayah), nor any
    /// script none of the languages is written in ("بہโนں"). And, in a meaning written in
    /// other letters, English the line doesn't have, alone or inside a word ("کسی Daniels
    /// خاتب" for "a wise Khateeb", "کھیلtamashi"): a name or a word kept from the line is at home.
    public static func strayWords(in meaning: String, source: String, target: SongLanguage) -> [Substring] {
        var allowed: Set<Family> = [.latin, .arabic, family(of: target.script), family(of: Script.detect(in: source))]
        if target == .uzbek { allowed.insert(.cyrillic) }
        let said = target.script == .latin ? nil : source.split(whereSeparator: { !$0.isLetter }).map { $0.lowercased() }
        func unsaid(_ run: String) -> Bool {
            guard let said, run.count >= 2 else { return false }
            let word = run.lowercased()
            return !said.contains { known in
                known == word || (min(known.count, word.count) >= 4 && (known.hasPrefix(word) || word.hasPrefix(known)))
            }
        }
        return meaning.split(whereSeparator: \.isWhitespace).filter { word in
            var runs: [String] = [], run = String.UnicodeScalarView()
            for scalar in word.unicodeScalars {
                let letters = Self.family(of: scalar)
                if letters == nil, scalar.properties.isAlphabetic { return true }
                if let letters, !allowed.contains(letters) { return true }
                if letters == .latin, scalar.properties.isAlphabetic {
                    run.append(scalar)
                } else if !run.isEmpty {
                    runs.append(String(run))
                    run = String.UnicodeScalarView()
                }
            }
            if !run.isEmpty { runs.append(String(run)) }
            return runs.contains(where: unsaid)
        }
    }

    /// A line in pieces to translate one at a time, when its meaning keeps coming back too
    /// short: its sentences (up to three), or, for one long sentence, its halves at the comma
    /// nearest the middle. Each piece has at least three words; the line alone otherwise.
    public static func pieces(of line: String) -> [String] {
        let words = line.split(whereSeparator: \.isWhitespace).map(String.init)
        func ends(_ word: String) -> Bool { word.last.map { ".?!۔؟।".contains($0) } ?? false }
        var pieces: [[String]] = [[]]
        for (k, word) in words.enumerated() {
            pieces[pieces.count - 1].append(word)
            if ends(word), k < words.count - 1 { pieces.append([]) }
        }
        // Too short to stand alone: joined onto the piece before (the first, onto the next).
        var merged: [[String]] = []
        for piece in pieces {
            if let last = merged.last, last.count < 3 || piece.count < 3 { merged[merged.count - 1] = last + piece } else { merged.append(piece) }
        }
        // Over three: the two shortest neighbours together, until three are left.
        while merged.count > 3 {
            let pairs: [Int] = (0..<(merged.count - 1)).map { (k: Int) -> Int in merged[k].count + merged[k + 1].count }
            let k = pairs.indices.min { pairs[$0] < pairs[$1] } ?? 0
            merged[k] += merged.remove(at: k + 1)
        }
        if merged.count == 1, words.count >= 8 {
            let middle = words.count / 2
            let commas = words.indices.filter { (k: Int) -> Bool in
                guard k >= 2, k < words.count - 3, let last = words[k].last else { return false }
                return ",،;".contains(last)
            }
            if let cut = commas.min(by: { abs($0 - middle) < abs($1 - middle) }) {
                merged = [Array(words[...cut]), Array(words[(cut + 1)...])]
            }
        }
        return merged.map { $0.joined(separator: " ") }
    }

    /// The meaning without words in a stray script (see `strayWords`), when what's left is
    /// most of it; nil otherwise.
    public static func withoutStrayWords(_ meaning: String, source: String, target: SongLanguage) -> String? {
        let words = meaning.split(whereSeparator: \.isWhitespace)
        let stray = strayWords(in: meaning, source: source, target: target)
        guard !stray.isEmpty, stray.count * 5 <= words.count else { return nil }
        return words.filter { word in !stray.contains { $0.startIndex == word.startIndex } }.joined(separator: " ")
    }

    private enum Family { case latin, arabic, devanagari, gurmukhi, hangul, cyrillic, cjk }

    private static func family(of script: Script) -> Family {
        switch script {
        case .latin: .latin
        case .arabic, .persian, .nastaliq: .arabic
        case .devanagari: .devanagari
        case .gurmukhi: .gurmukhi
        case .hangul: .hangul
        case .cyrillic: .cyrillic
        case .han, .japanese: .cjk
        }
    }

    private static func family(of scalar: Unicode.Scalar) -> Family? {
        switch scalar.value {
        case 0x0041...0x005A, 0x0061...0x007A, 0x00AA, 0x00B5, 0x00BA, 0x00C0...0x02FF, 0x1E00...0x1EFF, 0xFF21...0xFF3A, 0xFF41...0xFF5A: .latin
        case 0x0600...0x06FF, 0x0750...0x077F, 0x08A0...0x08FF, 0xFB50...0xFDFF, 0xFE70...0xFEFF: .arabic
        case 0x0900...0x097F: .devanagari
        case 0x0A00...0x0A7F: .gurmukhi
        case 0xAC00...0xD7AF, 0x1100...0x11FF, 0x3130...0x318F: .hangul
        case 0x0400...0x04FF: .cyrillic
        case 0x3040...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9D, 0x4E00...0x9FFF, 0x3400...0x4DBF, 0xF900...0xFAFF: .cjk
        default: nil
        }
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
