import Foundation

/// Urdu, Farsi and Arabic → Latin.
///
/// These scripts normally leave out short vowels (محبت is written "m-h-b-t" but sung
/// "mohabbat"), so a purely letter-by-letter rule gets many words wrong. We use, in order:
/// 1. a lexicon of common song words per language,
/// 2. vowel marks (harakat) when the lyric includes them,
/// 3. a heuristic that inserts a short "a" between bare consonants.
/// Words from step 3 lower `certainty`, which lets the app send the line to the model
/// pass for clean-up.
enum ArabicScriptRomanizer {
    static func romanize(_ text: String, language: SongLanguage, style: RomanizationStyle) -> Transliterator.Result {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return .init(text: text, certainty: 1) }
        var sure = 0
        var out: [String] = []
        var skip = 0
        for (i, raw) in words.enumerated() {
            if skip > 0 { skip -= 1; sure += 1; continue }
            // Names and phrases of the deen, as they're usually written ("alaihis salaam").
            if let phrase = IslamicVocabulary.phrase(at: i, in: words) {
                let trail = splitPunctuation(words[i + phrase.words - 1]).2
                out.append(splitPunctuation(raw).0 + phrase.latin + trail)
                skip = phrase.words - 1
                sure += 1
                continue
            }
            let (lead, core, trail) = splitPunctuation(raw)
            guard !core.isEmpty else { out.append(raw); sure += 1; continue }
            let (latin, certain) = romanizeWord(core, language: language, style: style)
            if certain { sure += 1 }
            out.append(lead + latin + trail)
        }
        return .init(text: out.joined(separator: " "), certainty: Double(sure) / Double(words.count))
    }

    // MARK: - Word level

    static func romanizeWord(_ word: String, language: SongLanguage, style: RomanizationStyle) -> (String, Bool) {
        let key = lexiconKey(word, language: language)
        if let hit = SongLexicon.lookup(key, language: language) { return (hit, true) }

        // Arabic definite article: ال + word. Sun letters assimilate (الشمس = ash-shams).
        if language == .arabic, key.hasPrefix("ال"), key.count > 3 {
            let rest = String(key.dropFirst(2))
            let (body, certain) = romanizeWord(rest, language: language, style: style)
            let first = rest.unicodeScalars.first!
            let article = sunLetters.contains(first) ? "a" + String(body.prefix(while: { !"aeiouāīū".contains($0) })) + "-" : "al-"
            return (article + body, certain)
        }

        // Urdu/Farsi izafat and common enclitics on a known stem: دلم = del-am, دلِ = dil-e
        if let (stem, suffix) = splitEnclitic(key, language: language),
           let base = SongLexicon.lookup(stem, language: language) {
            return (base + suffix, true)
        }

        let hasHarakat = word.unicodeScalars.contains { (0x064B...0x0652).contains($0.value) }
        return (letters(word, language: language, style: style), hasHarakat)
    }

    /// Letter-by-letter with vowel marks if present, else the short-"a" heuristic.
    static func letters(_ word: String, language: SongLanguage, style: RomanizationStyle) -> String {
        let scalars = Array(word.unicodeScalars)
        var out = ""
        var prevWasBareConsonant = false
        for (i, s) in scalars.enumerated() {
            let isFirst = i == 0
            let isLast = i == scalars.count - 1 || (i == scalars.count - 2 && (0x064B...0x0652).contains(scalars[i + 1].value))
            let next = i + 1 < scalars.count ? scalars[i + 1] : nil
            let nextIsMark = next.map { (0x064B...0x0652).contains($0.value) || $0.value == 0x0670 } ?? false

            switch s.value {
            case 0x064E: out += "a"; prevWasBareConsonant = false; continue          // fatha
            case 0x064F: out += language == .persian ? "o" : "u"; prevWasBareConsonant = false; continue // damma
            case 0x0650: out += language == .arabic ? "i" : "e"; prevWasBareConsonant = false; continue  // kasra
            case 0x0652: prevWasBareConsonant = false; continue                     // sukun
            case 0x0651:                                                               // shadda: double previous consonant
                if let lastConsonant = out.last(where: { !"aeiou".contains($0) }) { out.append(lastConsonant) }
                continue
            case 0x064B...0x064D, 0x0653...0x065F, 0x0670, 0x0640: continue
            default: break
            }

            if let v = vowelLetter(s, isFirst: isFirst, isLast: isLast, language: language, style: style) {
                // و and ی act as consonants at the start of a word or after a long vowel.
                out += v
                prevWasBareConsonant = false
                continue
            }
            guard let c = consonant(s, language: language, style: style) else {
                out.unicodeScalars.append(s)
                prevWasBareConsonant = false
                continue
            }
            let isAspiration = s.value == 0x06BE
            if prevWasBareConsonant && !c.isEmpty && !isAspiration {
                // Before the final consonant, only guess a vowel if the word has none yet
                // (دل → dil-ish "dal", but درد → "dard", not "darad").
                let hasVowel = out.contains { "aeiouāīū".contains($0) }
                if !isLast || !hasVowel { out += "a" }
            }
            out += c
            prevWasBareConsonant = !nextIsMark && !c.isEmpty
        }
        return out
    }

    private static func vowelLetter(_ s: Unicode.Scalar, isFirst: Bool, isLast: Bool, language: SongLanguage, style: RomanizationStyle) -> String? {
        let long = style == .scholarly
        switch s.value {
        case 0x0627, 0x0671: return isFirst ? "a" : (long ? "ā" : "aa")       // ا
        case 0x0622: return long ? "ā" : "aa"                                  // آ
        case 0x0623: return "a"                                                // أ
        case 0x0625: return language == .arabic ? "i" : "e"                    // إ
        case 0x0648:                                                           // و
            if isFirst { return nil }
            switch language {
            case .arabic: return long ? "ū" : "u"
            case .persian: return long ? "ū" : "oo"
            default: return "o"
            }
        case 0x064A, 0x06CC, 0x0649:                                           // ی / ي
            if isFirst { return nil }
            if isLast { return language == .persian && !long ? "i" : (long ? "ī" : "i") }
            return long ? "ī" : (language == .urdu ? "i" : "i")
        case 0x06D2: return "e"                                                // ے (Urdu)
        case 0x0629: return language == .arabic ? "a" : "e"                    // ة
        case 0x06C1 where isLast && !isFirst, 0x0647 where isLast && !isFirst: // final ہ / ه is a vowel
            return language == .urdu ? "a" : "e"
        case 0x0624: return language == .arabic ? "u'" : "o"                    // ؤ (جاؤ = jao)
        case 0x0626: return "'"                                                // ئ
        case 0x0621: return "'"                                                // ء
        default: return nil
        }
    }

    private static func consonant(_ s: Unicode.Scalar, language: SongLanguage, style: RomanizationStyle) -> String? {
        let sch = style == .scholarly
        switch s.value {
        case 0x0628: return "b"
        case 0x067E: return "p"
        case 0x062A: return "t"
        case 0x0679: return sch ? "ṭ" : "t"
        case 0x062B: return language == .arabic ? "th" : (sch ? "s̱" : "s")
        case 0x062C: return "j"
        case 0x0686: return "ch"
        case 0x062D: return sch ? "ḥ" : "h"
        case 0x062E: return "kh"
        case 0x062F: return "d"
        case 0x0688: return sch ? "ḍ" : "d"
        case 0x0630: return language == .arabic ? "dh" : (sch ? "ẕ" : "z")
        case 0x0631: return "r"
        case 0x0691: return sch ? "ṛ" : "r"
        case 0x0632: return "z"
        case 0x0698: return "zh"
        case 0x0633: return "s"
        case 0x0634: return "sh"
        case 0x0635: return sch ? "ṣ" : "s"
        case 0x0636: return language == .arabic ? (sch ? "ḍ" : "d") : (sch ? "ż" : "z")
        case 0x0637: return sch ? "ṭ" : "t"
        case 0x0638: return sch ? "ẓ" : "z"
        case 0x0639: return sch ? "ʿ" : ""                                     // ع: silent in casual spelling
        case 0x063A: return "gh"
        case 0x0641: return "f"
        case 0x0642: return language == .persian ? "gh" : "q"
        case 0x0643, 0x06A9: return "k"
        case 0x06AF: return "g"
        case 0x0644: return "l"
        case 0x0645: return "m"
        case 0x0646: return "n"
        case 0x06BA: return sch ? "ṉ" : "n"                                    // ں nasal
        case 0x0648: return language == .arabic ? "w" : "v"                    // initial و
        case 0x064A, 0x06CC, 0x0649: return "y"                                // initial ی
        case 0x0647, 0x06C1: return "h"
        case 0x06BE: return "h"                                                // ھ aspiration
        default: return nil
        }
    }

    // MARK: - Helpers

    private static let sunLetters: Set<Unicode.Scalar> = ["ت", "ث", "د", "ذ", "ر", "ز", "س", "ش", "ص", "ض", "ط", "ظ", "ل", "ن"]

    /// Strips harakat and unifies letter variants per language, keeping the distinctions
    /// that change pronunciation (ے vs ی, ہ vs ھ in Urdu).
    static func lexiconKey(_ word: String, language: SongLanguage) -> String {
        var out = String.UnicodeScalarView()
        for s in word.unicodeScalars {
            switch s.value {
            case 0x064B...0x065F, 0x0670, 0x0640, 0x200C, 0x200D: continue
            case 0x064A, 0x0649: out.append(language == .arabic ? Unicode.Scalar(0x064A)! : Unicode.Scalar(0x06CC)!)
            case 0x06CC: out.append(language == .arabic ? Unicode.Scalar(0x064A)! : s)
            case 0x0643, 0x06A9: out.append(language == .arabic ? Unicode.Scalar(0x0643)! : Unicode.Scalar(0x06A9)!)
            case 0x0647, 0x06C1, 0x06D5: out.append(language == .urdu ? Unicode.Scalar(0x06C1)! : Unicode.Scalar(0x0647)!)
            case 0x0623, 0x0625, 0x0671: out.append(language == .arabic ? Unicode.Scalar(0x0627)! : s)
            default: out.append(s)
            }
        }
        return String(out)
    }

    private static func splitEnclitic(_ key: String, language: SongLanguage) -> (String, String)? {
        let suffixes: [(String, String)]
        switch language {
        case .persian: suffixes = [("م", "am"), ("ت", "et"), ("ش", "esh"), ("مان", "emoon"), ("ها", "haa"), ("ای", "i")]
        case .arabic: suffixes = [("ي", "i"), ("ك", "ak"), ("ه", "o"), ("ها", "ha"), ("نا", "na")]
        default: suffixes = [("وں", "on"), ("یں", "en"), ("ے", "e")]
        }
        for (s, latin) in suffixes where key.hasSuffix(s) && key.count > s.count + 1 {
            return (String(key.dropLast(s.count)), latin)
        }
        return nil
    }

    private static func splitPunctuation(_ word: String) -> (String, String, String) {
        let isPunct: (Character) -> Bool = { $0.isPunctuation || "،؛؟!.,:;\"'()".contains($0) }
        let lead = String(word.prefix(while: isPunct))
        let rest = word.dropFirst(lead.count)
        let trail = String(rest.reversed().prefix(while: isPunct).reversed())
        let core = String(rest.dropLast(trail.count))
        let mapped = trail.map { c -> Character in
            switch c { case "،": ","; case "؟": "?"; case "؛": ";"; case "۔": "."; default: c }
        }
        return (lead, core, String(mapped))
    }
}
