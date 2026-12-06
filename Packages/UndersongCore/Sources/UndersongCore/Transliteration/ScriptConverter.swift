import Foundation

/// The script the original lyrics are shown in, independent of the translation language.
///
/// Hindi and Urdu are one spoken language (Hindustani) in two scripts, and Punjabi is
/// written in both Gurmukhi and Shahmukhi (Urdu letters). So a Hindi song can be shown
/// in Urdu script word for word, without translating, and the other way round.
public enum DisplayScript: String, Codable, CaseIterable, Sendable, Identifiable {
    case original
    case urdu
    case devanagari
    case gurmukhi
    case roman

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .original: "Original"
        case .urdu: "اردو Urdu"
        case .devanagari: "देवनागरी Hindi"
        case .gurmukhi: "ਗੁਰਮੁਖੀ Gurmukhi"
        case .roman: "Roman"
        }
    }

    /// The script this choice produces, or `nil` for "as written".
    public var script: Script? {
        switch self {
        case .original: nil
        case .urdu: .nastaliq
        case .devanagari: .devanagari
        case .gurmukhi: .gurmukhi
        case .roman: .latin
        }
    }

    /// Choices that make sense for lyrics written in `source`. Hindustani lyrics written in
    /// English letters ("tere bina") can be shown in Urdu, Hindi or Gurmukhi letters too.
    public static func options(for source: Script, language: SongLanguage? = nil) -> [DisplayScript] {
        if source == .latin, let language, language.isHindustani { return [.original, .urdu, .devanagari, .gurmukhi] }
        return switch source {
        case .devanagari: [.original, .urdu, .gurmukhi, .roman]
        case .nastaliq: [.original, .devanagari, .gurmukhi, .roman]
        case .gurmukhi: [.original, .urdu, .devanagari, .roman]
        case .arabic, .persian, .hangul, .cyrillic, .han, .japanese: [.original, .roman]
        case .latin: [.original]
        }
    }
}

/// Converts Hindustani lyrics between Devanagari, Urdu (Nastaliq), Gurmukhi and Roman.
///
/// Word level first: a table of common song words with their real spellings in each
/// script (Urdu spells many Persian and Arabic words with letters Hindi doesn't have,
/// and leaves out short vowels). Letter rules only for words the table doesn't know,
/// and those are reported through `certainty` so the app can mark or refine them.
public enum ScriptConverter {
    public struct Result: Equatable, Sendable {
        public var text: String
        /// Share of words found in the word table rather than spelled by letter rules.
        public var certainty: Double
    }

    public static func convert(_ text: String, from source: Script, language: SongLanguage? = nil,
                               to target: DisplayScript, style: RomanizationStyle = .casual) -> Result {
        guard let targetScript = target.script, targetScript != source else { return Result(text: text, certainty: 1) }
        if target == .roman {
            let r = Transliterator.romanize(text, language: language, style: style)
            return Result(text: r.text, certainty: r.certainty)
        }
        var known = 0, total = 0
        let words = text.split(separator: " ", omittingEmptySubsequences: false).map { raw -> String in
            let word = String(raw)
            guard word.unicodeScalars.contains(where: { CharacterSet.letters.contains($0) }) else { return word }
            total += 1
            let (out, certain) = convertWord(word, from: source, to: targetScript)
            if certain { known += 1 }
            return out
        }
        return Result(text: words.joined(separator: " "), certainty: total == 0 ? 1 : Double(known) / Double(total))
    }

    /// A line in another script, with word timings kept so karaoke still lights up word by word.
    public static func convert(_ line: LyricLine, from source: Script, language: SongLanguage? = nil,
                               to target: DisplayScript, style: RomanizationStyle = .casual) -> LyricLine {
        guard let targetScript = target.script, targetScript != source else { return line }
        var out = line
        out.text = convert(line.text, from: source, language: language, to: target, style: style).text
        out.words = line.words.map {
            LyricWord(text: convert($0.text, from: source, language: language, to: target, style: style).text, start: $0.start)
        }
        return out
    }

    // MARK: - Word conversion

    static func convertWord(_ word: String, from source: Script, to target: Script) -> (String, Bool) {
        // Split off punctuation so "दिल," finds "दिल".
        let core = word.trimmingCharacters(in: .punctuationCharacters.union(.symbols))
        guard !core.isEmpty, let range = word.range(of: core) else { return (word, true) }
        let lead = String(word[..<range.lowerBound]), trail = String(word[range.upperBound...])
        let (body, certain) = convertCore(core, from: source, to: target)
        return (convertPunctuation(lead, to: target) + body + convertPunctuation(trail, to: target), certain)
    }

    private static func convertCore(_ word: String, from source: Script, to target: Script) -> (String, Bool) {
        switch (source, target) {
        case (.devanagari, .nastaliq):
            if let hit = Hindustani.urdu(forDevanagari: word) { return (hit, true) }
            return (DevanagariToUrdu.convert(word), false)
        case (.nastaliq, .devanagari):
            if let hit = Hindustani.devanagari(forUrdu: word) { return (hit, true) }
            let roman = Transliterator.romanize(word, language: .urdu).text
            return (RomanToDevanagari.convert(roman), false)
        case (.latin, .devanagari):
            if let hit = Hindustani.devanagari(forRoman: word) { return (hit, true) }
            return (RomanToDevanagari.convert(word), false)
        case (.latin, .nastaliq):
            if let hit = Hindustani.urdu(forRoman: word) { return (hit, true) }
            return (DevanagariToUrdu.convert(RomanToDevanagari.convert(word)), false)
        case (.latin, .gurmukhi):
            let (deva, certain) = convertCore(word, from: .latin, to: .devanagari)
            return (Gurmukhi.fromDevanagari(deva), certain)
        case (.devanagari, .gurmukhi):
            return (Gurmukhi.fromDevanagari(word), true)
        case (.gurmukhi, .devanagari):
            return (Gurmukhi.toDevanagari(word), true)
        case (.nastaliq, .gurmukhi):
            let (deva, certain) = convertCore(word, from: .nastaliq, to: .devanagari)
            return (Gurmukhi.fromDevanagari(deva), certain)
        case (.gurmukhi, .nastaliq):
            return convertCore(Gurmukhi.toDevanagari(word), from: .devanagari, to: .nastaliq)
        default:
            return (word, false)
        }
    }

    private static func convertPunctuation(_ s: String, to target: Script) -> String {
        guard !s.isEmpty else { return s }
        switch target {
        case .nastaliq: return s.replacingOccurrences(of: "।", with: "۔").replacingOccurrences(of: ",", with: "،").replacingOccurrences(of: "?", with: "؟")
        case .devanagari, .gurmukhi: return s.replacingOccurrences(of: "۔", with: "।").replacingOccurrences(of: "،", with: ",").replacingOccurrences(of: "؟", with: "?")
        default: return s
        }
    }
}

// MARK: - Word table

/// Common Hindustani song words in both scripts, with the fan Roman spelling as the join.
enum Hindustani {
    /// (roman, devanagari, urdu)
    static let words: [(String, String, String)] = [
        ("main", "मैं", "میں"), ("hai", "है", "ہے"), ("hain", "हैं", "ہیں"), ("hoon", "हूँ", "ہوں"), ("ho", "हो", "ہو"),
        ("tha", "था", "تھا"), ("thi", "थी", "تھی"), ("the", "थे", "تھے"), ("ka", "का", "کا"), ("ki", "की", "کی"),
        ("ke", "के", "کے"), ("ko", "को", "کو"), ("se", "से", "سے"), ("na", "ना", "نہ"), ("nahin", "नहीं", "نہیں"),
        ("bhi", "भी", "بھی"), ("kya", "क्या", "کیا"), ("aur", "और", "اور"), ("ye", "ये", "یہ"), ("yeh", "यह", "یہ"),
        ("woh", "वो", "وہ"), ("vo", "वो", "وہ"), ("tum", "तुम", "تم"), ("tu", "तू", "تو"), ("hum", "हम", "ہم"),
        ("mera", "मेरा", "میرا"), ("meri", "मेरी", "میری"), ("mere", "मेरे", "میرے"), ("tera", "तेरा", "تیرا"),
        ("teri", "तेरी", "تیری"), ("tere", "तेरे", "تیرے"), ("mujhe", "मुझे", "مجھے"), ("tujhe", "तुझे", "تجھے"),
        ("mujh", "मुझ", "مجھ"), ("tujh", "तुझ", "تجھ"), ("apna", "अपना", "اپنا"), ("apni", "अपनी", "اپنی"),
        ("apne", "अपने", "اپنے"), ("dil", "दिल", "دل"), ("pyaar", "प्यार", "پیار"), ("ishq", "इश्क़", "عشق"),
        ("ishq", "इश्क", "عشق"), ("mohabbat", "मोहब्बत", "محبت"), ("muhabbat", "मुहब्बत", "محبت"),
        ("zindagi", "ज़िंदगी", "زندگی"), ("zindagi", "जिंदगी", "زندگی"), ("zindagi", "ज़िन्दगी", "زندگی"),
        ("jaan", "जान", "جان"), ("yaar", "यार", "یار"), ("yaara", "यारा", "یارا"), ("duniya", "दुनिया", "دنیا"),
        ("khuda", "ख़ुदा", "خدا"), ("khuda", "खुदा", "خدا"), ("khwaab", "ख़्वाब", "خواب"), ("khwaab", "ख्वाब", "خواب"),
        ("aankhen", "आँखें", "آنکھیں"), ("aankhon", "आँखों", "آنکھوں"), ("aansoo", "आँसू", "آنسو"),
        ("raat", "रात", "رات"), ("din", "दिन", "دن"), ("yaad", "याद", "یاد"), ("dard", "दर्द", "درد"),
        ("deewana", "दीवाना", "دیوانہ"), ("deewani", "दीवानी", "دیوانی"), ("sanam", "सनम", "صنم"),
        ("saath", "साथ", "ساتھ"), ("bin", "बिन", "بن"), ("bina", "बिना", "بنا"), ("jab", "जब", "جب"),
        ("tab", "तब", "تب"), ("ab", "अब", "اب"), ("kab", "कब", "کب"), ("kabhi", "कभी", "کبھی"),
        ("hamesha", "हमेशा", "ہمیشہ"), ("chaand", "चाँद", "چاند"), ("chaand", "चांद", "چاند"),
        ("khushi", "ख़ुशी", "خوشی"), ("khushi", "खुशी", "خوشی"), ("gham", "ग़म", "غم"), ("gham", "गम", "غم"),
        ("nazar", "नज़र", "نظر"), ("nazar", "नजर", "نظر"), ("qasam", "क़सम", "قسم"), ("qasam", "कसम", "قسم"),
        ("wafa", "वफ़ा", "وفا"), ("wafa", "वफा", "وفا"), ("judaai", "जुदाई", "جدائی"), ("tanha", "तन्हा", "تنہا"),
        ("tanhaai", "तन्हाई", "تنہائی"), ("abhi", "अभी", "ابھی"), ("aaj", "आज", "آج"), ("kal", "कल", "کل"),
        ("phir", "फिर", "پھر"), ("koi", "कोई", "کوئی"), ("kuch", "कुछ", "کچھ"), ("sab", "सब", "سب"),
        ("ek", "एक", "ایک"), ("tak", "तक", "تک"), ("par", "पर", "پر"), ("pe", "पे", "پہ"), ("liye", "लिए", "لیے"),
        ("kyun", "क्यों", "کیوں"), ("kaise", "कैसे", "کیسے"), ("jaise", "जैसे", "جیسے"), ("har", "हर", "ہر"),
        ("jo", "जो", "جو"), ("sa", "सा", "سا"), ("si", "सी", "سی"), ("yahan", "यहाँ", "یہاں"), ("wahan", "वहाँ", "وہاں"),
        ("dhadkan", "धड़कन", "دھڑکن"), ("saans", "साँस", "سانس"), ("rooh", "रूह", "روح"), ("naam", "नाम", "نام"),
        ("piya", "पिया", "پیا"), ("maahi", "माही", "ماہی"), ("dilbar", "दिलबर", "دلبر"), ("sajna", "सजना", "سجنا"),
        ("hawa", "हवा", "ہوا"), ("baarish", "बारिश", "بارش"), ("aashiq", "आशिक़", "عاشق"), ("aashiqui", "आशिक़ी", "عاشقی"),
        ("aashiqui", "आशिकी", "عاشقی"), ("husn", "हुस्न", "حسن"), ("chehra", "चेहरा", "چہرہ"), ("lamha", "लम्हा", "لمحہ"),
        ("pal", "पल", "پل"), ("safar", "सफ़र", "سفر"), ("manzil", "मंज़िल", "منزل"), ("shaam", "शाम", "شام"),
        ("subah", "सुबह", "صبح"), ("raah", "राह", "راہ"), ("dekh", "देख", "دیکھ"), ("dekha", "देखा", "دیکھا"),
        ("dekho", "देखो", "دیکھو"), ("chal", "चल", "چل"), ("chale", "चले", "چلے"), ("kar", "कर", "کر"),
        ("de", "दे", "دے"), ("le", "ले", "لے"), ("ja", "जा", "جا"), ("aa", "आ", "آ"), ("ga", "गा", "گا"),
        ("gi", "गी", "گی"), ("ge", "गे", "گے"), ("mile", "मिले", "ملے"), ("maula", "मौला", "مولا"),
        ("rabb", "रब", "رب"), ("mann", "मन", "من"), ("jeena", "जीना", "جینا"), ("marna", "मरना", "مرنا"),
        ("sapna", "सपना", "سپنا"), ("sapne", "सपने", "سپنے"), ("baat", "बात", "بات"), ("baatein", "बातें", "باتیں"),
        ("tumhe", "तुम्हें", "تمہیں"), ("tumhara", "तुम्हारा", "تمہارا"), ("tumhari", "तुम्हारी", "تمہاری"),
        ("hamara", "हमारा", "ہمارا"), ("hamari", "हमारी", "ہماری"), ("bas", "बस", "بس"), ("hi", "ही", "ہی"),
        ("wajood", "वजूद", "وجود"), ("juda", "जुदा", "جدا"), ("chain", "चैन", "چین"), ("zara", "ज़रा", "ذرا"),
        ("zara", "जरा", "ذرا"), ("sakte", "सकते", "سکتے"), ("reh", "रह", "رہ"), ("jaayenge", "जाएँगे", "جائیں گے"),
        ("khud", "ख़ुद", "خود"), ("khud", "खुद", "خود"), ("gar", "गर", "گر"), ("agar", "अगर", "اگر"),
        // More Bollywood words, so lyrics in English letters convert cleanly for translation.
        ("prem", "प्रेम", "پریم"), ("kahani", "कहानी", "کہانی"), ("mushkil", "मुश्किल", "مشکل"), ("lafzon", "लफ़्ज़ों", "لفظوں"),
        ("lafz", "लफ़्ज़", "لفظ"), ("mein", "में", "میں"), ("bayaan", "बयान", "بیان"), ("paaye", "पाए", "پائے"),
        ("paaya", "पाया", "پایا"), ("hota", "होता", "ہوتا"), ("hoti", "होती", "ہوتی"), ("hote", "होते", "ہوتے"),
        ("karta", "करता", "کرتا"), ("karti", "करती", "کرتی"), ("karte", "करते", "کرتے"), ("karo", "करो", "کرو"),
        ("kehta", "कहता", "کہتا"), ("kehti", "कहती", "کہتی"), ("kaha", "कहा", "کہا"), ("kaho", "कहो", "کہو"),
        ("sun", "सुन", "سن"), ("suna", "सुना", "سنا"), ("jaana", "जाना", "جانا"), ("jaane", "जाने", "جانے"),
        ("aana", "आना", "آنا"), ("aaja", "आजा", "آجا"), ("raha", "रहा", "رہا"), ("rahi", "रही", "رہی"),
        ("rahe", "रहे", "رہے"), ("raho", "रहो", "رہو"), ("gaya", "गया", "گیا"), ("gayi", "गई", "گئی"),
        ("gaye", "गए", "گئے"), ("liya", "लिया", "لیا"), ("diya", "दिया", "دیا"), ("kiya", "किया", "کیا"),
        ("chahat", "चाहत", "چاہت"), ("chahe", "चाहे", "چاہے"), ("chahiye", "चाहिए", "چاہیے"), ("chaha", "चाहा", "چاہا"),
        ("jiya", "जिया", "جیا"), ("jiyo", "जियो", "جیو"), ("jee", "जी", "جی"), ("jahan", "जहाँ", "جہاں"),
        ("sama", "समा", "سماں"), ("pal", "पल", "پل"), ("haseen", "हसीन", "حسین"), ("sath", "साथ", "ساتھ"),
        ("milta", "मिलता", "ملتا"), ("milna", "मिलना", "ملنا"), ("mil", "मिल", "مل"), ("poore", "पूरे", "پورے"),
        ("pura", "पूरा", "پورا"), ("kal", "कल", "کل"), ("hasna", "हँसना", "ہنسنا"), ("rona", "रोना", "رونا"),
        ("aasmaan", "आसमान", "آسمان"), ("zameen", "ज़मीन", "زمین"), ("roshni", "रोशनी", "روشنی"), ("andhera", "अँधेरा", "اندھیرا"),
        ("intezaar", "इंतज़ार", "انتظار"), ("ehsaas", "एहसास", "احساس"), ("dua", "दुआ", "دعا"), ("duaa", "दुआ", "دعا"),
        ("fasla", "फ़ासला", "فاصلہ"), ("dooriyan", "दूरियाँ", "دوریاں"), ("nazdeek", "नज़दीक", "نزدیک"), ("paas", "पास", "پاس"),
        ("door", "दूर", "دور"), ("jism", "जिस्म", "جسم"), ("dhoop", "धूप", "دھوپ"), ("chhaon", "छाँव", "چھاؤں"),
        ("baahon", "बाहों", "باہوں"), ("dhadkane", "धड़कनें", "دھڑکنیں"), ("saanson", "साँसों", "سانسوں"), ("pyar", "प्यार", "پیار"),
        ("tujhse", "तुझसे", "تجھ سے"), ("mujhse", "मुझसे", "مجھ سے"), ("tumse", "तुमसे", "تم سے"), ("humse", "हमसे", "ہم سے"),
        ("tumko", "तुमको", "تم کو"), ("humko", "हमको", "ہم کو"), ("mujhko", "मुझको", "مجھ کو"), ("tujhko", "तुझको", "تجھ کو"),
        ("kaun", "कौन", "کون"), ("kahan", "कहाँ", "کہاں"), ("kitna", "कितना", "کتنا"), ("itna", "इतना", "اتنا"),
        ("bahut", "बहुत", "بہت"), ("thoda", "थोड़ा", "تھوڑا"), ("sirf", "सिर्फ़", "صرف"), ("phir", "फिर", "پھر"),
        ("lekin", "लेकिन", "لیکن"), ("magar", "मगर", "مگر"), ("kyunki", "क्योंकि", "کیونکہ"), ("toh", "तो", "تو"),
        ("hamein", "हमें", "ہمیں"), ("unhe", "उन्हें", "انہیں"), ("unka", "उनका", "ان کا"), ("uska", "उसका", "اس کا"),
        ("woh", "वह", "وہ"), ("koi", "कोई", "کوئی"), ("sabse", "सबसे", "سب سے"), ("tanhai", "तन्हाई", "تنہائی"),
    ]

    private static let devToUrdu: [String: String] = {
        var m: [String: String] = [:]
        for (_, d, u) in words where m[d] == nil { m[d] = u }
        return m
    }()

    private static let urduToDev: [String: String] = {
        var m: [String: String] = [:]
        for (_, d, u) in words {
            let key = ArabicScriptRomanizer.lexiconKey(u, language: .urdu)
            if m[key] == nil { m[key] = d }
        }
        // The romanizer's lexicon covers more Urdu words; join it on the Roman spelling.
        let romanToDev = Dictionary(words.map { (romanKey($0.0), $0.1) }, uniquingKeysWith: { a, _ in a })
        for (u, roman) in SongLexicon.urduPairs {
            let key = ArabicScriptRomanizer.lexiconKey(u, language: .urdu)
            if m[key] == nil, let d = romanToDev[romanKey(roman)] { m[key] = d }
        }
        return m
    }()

    /// Urdu spellings from the romanizer's lexicon, found by the Hindi word's Roman reading.
    private static let romanToUrdu: [String: String] = {
        var m: [String: String] = [:]
        for (r, _, u) in words where m[romanKey(r)] == nil { m[romanKey(r)] = u }
        for (u, r) in SongLexicon.urduPairs where m[romanKey(r)] == nil { m[romanKey(r)] = u }
        return m
    }()

    static func urdu(forDevanagari word: String) -> String? {
        let w = word.precomposedStringWithCanonicalMapping
        if let hit = devToUrdu[w] ?? devToUrdu[word] { return hit }
        return romanToUrdu[romanKey(DevanagariRomanizer.romanize(word, style: .casual))]
    }

    private static let romanToDev: [String: String] = {
        var m: [String: String] = [:]
        for (r, d, _) in words where m[romanKey(r)] == nil { m[romanKey(r)] = d }
        return m
    }()

    static func devanagari(forRoman word: String) -> String? { romanToDev[romanKey(word)] }
    static func urdu(forRoman word: String) -> String? { romanToUrdu[romanKey(word)] }

    /// Share of words in `text` that are common Hindustani words written in English letters.
    static func romanHindustaniShare(_ text: String) -> Double {
        let tokens = TextNormalizer.tokens(text)
        guard !tokens.isEmpty else { return 0 }
        let hits = tokens.filter { romanToDev[romanKey($0)] != nil && $0.count > 1 }.count
        return Double(hits) / Double(tokens.count)
    }

    static func devanagari(forUrdu word: String) -> String? {
        urduToDev[ArabicScriptRomanizer.lexiconKey(word, language: .urdu)]
    }

    /// Loose Roman key so "pyaar"/"pyar" and "deewana"/"diwana" meet.
    static func romanKey(_ s: String) -> String {
        var out = s.lowercased()
        for (a, b) in [("ee", "i"), ("oo", "u"), ("w", "v")] { out = out.replacingOccurrences(of: a, with: b) }
        var collapsed = ""
        for c in out where c != collapsed.last { collapsed.append(c) }
        return collapsed
    }
}

// MARK: - Letter rules

enum DevanagariToUrdu {
    private static let consonants: [Unicode.Scalar: String] = [
        "क": "ک", "ख": "کھ", "ग": "گ", "घ": "گھ", "ङ": "ن", "च": "چ", "छ": "چھ", "ज": "ج", "झ": "جھ", "ञ": "ن",
        "ट": "ٹ", "ठ": "ٹھ", "ड": "ڈ", "ढ": "ڈھ", "ण": "ن", "त": "ت", "थ": "تھ", "द": "د", "ध": "دھ", "न": "ن",
        "प": "پ", "फ": "پھ", "ब": "ب", "भ": "بھ", "म": "م", "य": "ی", "र": "ر", "ल": "ل", "व": "و",
        "श": "ش", "ष": "ش", "स": "س", "ह": "ہ", "ळ": "ل",
        "\u{0958}": "ق", "\u{0959}": "خ", "\u{095A}": "غ", "\u{095B}": "ز", "\u{095C}": "ڑ", "\u{095D}": "ڑھ",
        "\u{095E}": "ف", "\u{095F}": "ی",
    ]
    private static let nukta: [Unicode.Scalar: String] = [
        "क": "ق", "ख": "خ", "ग": "غ", "ज": "ز", "ड": "ڑ", "ढ": "ڑھ", "फ": "ف", "य": "ی",
    ]
    /// Independent vowels at the start of a word, and after another vowel (with hamza).
    private static let initialVowels: [Unicode.Scalar: String] = [
        "अ": "ا", "आ": "آ", "इ": "ا", "ई": "ای", "उ": "ا", "ऊ": "او", "ए": "اے", "ऐ": "اے", "ओ": "او", "औ": "او", "ऑ": "آ", "ऋ": "رِ",
    ]
    private static let medialVowels: [Unicode.Scalar: String] = [
        "अ": "ا", "आ": "آ", "इ": "ئ", "ई": "ئی", "उ": "ؤ", "ऊ": "ؤ", "ए": "ئے", "ऐ": "ئے", "ओ": "ؤ", "औ": "ؤ", "ऑ": "آ", "ऋ": "رِ",
    ]

    static func convert(_ word: String) -> String {
        let scalars = Array(word.unicodeScalars)
        var out = ""
        var i = 0
        func isLast(_ i: Int) -> Bool {
            // Last letter, ignoring a trailing nasal mark.
            i == scalars.count - 1 || (i == scalars.count - 2 && ["ं", "ँ"].contains(scalars[scalars.count - 1]))
        }
        while i < scalars.count {
            let s = scalars[i]
            if i + 1 < scalars.count, scalars[i + 1] == "\u{093C}", let n = nukta[s] {
                out += n; i += 2; continue
            }
            if let c = consonants[s] { out += c; i += 1; continue }
            switch s {
            case "ा": out += "ا"
            case "ि", "ु", "्", "\u{093C}": break           // short vowels aren't written in Urdu
            case "ी": out += "ی"
            case "ू", "ो", "ौ", "ॉ": out += "و"
            case "े", "ै": out += isLast(i) ? "ے" : "ی"
            case "ं", "ँ":
                let atEnd = i == scalars.count - 1
                out += atEnd ? "ں" : "ن"
            case "ः": out += "ہ"
            case "ृ": out += "رِ"
            default:
                if let v = (i == 0 ? initialVowels[s] : medialVowels[s]) {
                    if s == "ए" || s == "ऐ" { out += isLast(i) ? v : String(v.dropLast()) + "ی" } else { out += v }
                } else {
                    out.unicodeScalars.append(s)
                }
            }
            i += 1
        }
        // Words ending in the inherent "a" after h-sounds are written with ہ (e.g. "na" → نہ is in the table).
        return out
    }
}

enum RomanToDevanagari {
    private static let consonants: [(String, String)] = [
        ("chh", "छ"), ("kh", "ख"), ("gh", "घ"), ("ch", "च"), ("jh", "झ"), ("th", "थ"), ("dh", "ध"), ("ph", "फ"),
        ("bh", "भ"), ("sh", "श"), ("q", "क़"), ("k", "क"), ("g", "ग"), ("j", "ज"), ("t", "त"), ("d", "द"),
        ("n", "न"), ("p", "प"), ("b", "ब"), ("m", "म"), ("y", "य"), ("r", "र"), ("l", "ल"), ("v", "व"),
        ("w", "व"), ("s", "स"), ("h", "ह"), ("z", "ज़"), ("f", "फ़"), ("x", "क्स"), ("c", "क"),
    ]
    private static let vowels: [(String, independent: String, matra: String)] = [
        ("aa", "आ", "ा"), ("ai", "ऐ", "ै"), ("ei", "ए", "े"), ("au", "औ", "ौ"), ("ee", "ई", "ी"), ("ii", "ई", "ी"), ("oo", "ऊ", "ू"),
        ("a", "अ", ""), ("i", "इ", "ि"), ("u", "उ", "ु"), ("e", "ए", "े"), ("o", "ओ", "ो"),
    ]

    static func convert(_ word: String) -> String {
        var rest = Substring(word.lowercased().folding(options: .diacriticInsensitive, locale: nil))
        var out = ""
        var afterConsonant = false   // last output was a consonant with no vowel yet
        var afterVowel = false
        var lastVowel: String?
        while !rest.isEmpty {
            if let v = vowels.first(where: { rest.hasPrefix($0.0) }) {
                var matra = v.matra, independent = v.independent
                let atEnd = rest.count == v.0.count
                if atEnd && v.0 == "i" { matra = "ी"; independent = "ई" }   // final -i is long in Hindi
                if atEnd && v.0 == "u" { matra = "ू"; independent = "ऊ" }
                out += afterConsonant ? matra : independent
                rest = rest.dropFirst(v.0.count)
                afterConsonant = false; afterVowel = true
                lastVowel = v.0
                continue
            }
            if let c = consonants.first(where: { rest.hasPrefix($0.0) }) {
                let next = rest.dropFirst(c.0.count)
                let nextIsConsonant = next.first.map { !"aeiou".contains($0) } ?? false
                // Nasal before a consonant, or a final nasal vowel ("main", "hoon", "baatein"): anusvara.
                let nasalEnd = next.isEmpty && (["ai", "o", "oo", "u", "e"].contains(lastVowel ?? "") || word.lowercased().hasSuffix("ein"))
                if c.0 == "n", afterVowel, nextIsConsonant || nasalEnd {
                    out += "ं"
                    rest = next
                    afterConsonant = false; afterVowel = false
                    continue
                }
                if afterConsonant { out += "्" }
                out += c.1
                rest = next
                afterConsonant = true; afterVowel = false
                continue
            }
            out.append(rest.removeFirst())
            afterConsonant = false; afterVowel = false
        }
        return out
    }
}

enum Gurmukhi {
    private static let fromDevSpecial: [Unicode.Scalar: String] = [
        "ष": "ਸ਼", "श": "ਸ਼", "ऋ": "ਰਿ", "ृ": "੍ਰਿ", "ॉ": "ੋ", "ऑ": "ਓ", "ऐ": "ਐ", "औ": "ਔ", "ं": "ਂ", "ँ": "ਁ",
        "\u{0958}": "ਕ਼", "\u{0959}": "ਖ਼", "\u{095A}": "ਗ਼", "\u{095B}": "ਜ਼", "\u{095C}": "ੜ", "\u{095D}": "ਢ਼",
        "\u{095E}": "ਫ਼", "\u{095F}": "ਯ", "ळ": "ਲ਼", "ङ": "ਙ", "ञ": "ਞ", "।": "।",
    ]
    private static let toDevSpecial: [Unicode.Scalar: String] = [
        "\u{0A36}": "श", "\u{0A59}": "ख़", "\u{0A5A}": "ग़", "\u{0A5B}": "ज़", "\u{0A5C}": "ड़", "\u{0A5E}": "फ़",
        "\u{0A33}": "ळ", "\u{0A70}": "ं", "\u{0A72}": "इ", "\u{0A73}": "उ",
    ]

    static func fromDevanagari(_ word: String) -> String {
        var out = ""
        for s in word.unicodeScalars {
            if let special = fromDevSpecial[s] { out += special; continue }
            if (0x0900...0x097F).contains(s.value), let g = Unicode.Scalar(s.value + 0x100), g.properties.generalCategory != .unassigned {
                out.unicodeScalars.append(g)
            } else {
                out.unicodeScalars.append(s)
            }
        }
        return out
    }

    static func toDevanagari(_ word: String) -> String {
        var out = ""
        var doubleNext = false
        // ਸ਼ often arrives decomposed (ਸ + nukta); it is श, not स + nukta.
        let word = word.replacingOccurrences(of: "\u{0A38}\u{0A3C}", with: "\u{0A36}")
        for s in word.unicodeScalars {
            if s == "ੱ" { doubleNext = true; continue }   // addak doubles the next consonant
            var piece: String
            if let special = toDevSpecial[s] {
                piece = special
            } else if (0x0A00...0x0A7F).contains(s.value), let d = Unicode.Scalar(s.value - 0x100) {
                piece = String(d)
            } else {
                piece = String(s)
            }
            if doubleNext, let first = piece.unicodeScalars.first, (0x0915...0x0939).contains(first.value) {
                piece = String(first) + "्" + piece
                doubleNext = false
            }
            out += piece
        }
        return out
    }
}

public extension SongLanguage {
    /// Hindi, Urdu and Punjabi songs share most of their words and are often written in
    /// any of their scripts or in English letters.
    var isHindustani: Bool { self == .hindi || self == .urdu || self == .punjabi }

    /// For lyrics in English letters: is this romanised Hindi/Urdu ("tere bina jiya jaye na")?
    static func looksLikeRomanHindustani(_ lines: [String]) -> Bool {
        let text = lines.prefix(40).joined(separator: " ")
        return Hindustani.romanHindustaniShare(text) >= 0.25
    }

    /// Share (0…1) of words in these lines that are common Hindi/Urdu words.
    static func romanHindustaniShare(_ lines: [String]) -> Double {
        Hindustani.romanHindustaniShare(lines.prefix(40).joined(separator: " "))
    }
}

public extension ScriptConverter {
    /// Lines rewritten in Devanagari so a Hindi translator can read them. Urdu and romanised
    /// lyrics are the same spoken language, so this lets on-device Hindi translation cover them.
    static func devanagariForTranslation(_ lines: [String], from script: Script) -> [String] {
        guard script != .devanagari else { return lines }
        return lines.map { convert($0, from: script, to: .devanagari).text }
    }
}
