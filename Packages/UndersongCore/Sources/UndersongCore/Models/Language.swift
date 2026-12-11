import Foundation

/// Languages Undersong understands. `rawValue` is a BCP-47 code.
public enum SongLanguage: String, Codable, CaseIterable, Sendable, Identifiable {
    case urdu = "ur"
    case hindi = "hi"
    case punjabi = "pa"
    case spanish = "es"
    case arabic = "ar"
    case persian = "fa"
    case english = "en"
    case portuguese = "pt"
    case turkish = "tr"
    case korean = "ko"
    case french = "fr"
    case russian = "ru"
    case uzbek = "uz"
    case chinese = "zh"
    case japanese = "ja"
    case indonesian = "id"

    public var id: String { rawValue }

    /// Launch languages from the product plan.
    public static let launchSet: [SongLanguage] = [.urdu, .hindi, .spanish, .arabic, .persian]

    public var displayName: String {
        switch self {
        case .urdu: "Urdu"
        case .hindi: "Hindi"
        case .punjabi: "Punjabi"
        case .spanish: "Spanish"
        case .arabic: "Arabic"
        case .persian: "Farsi"
        case .english: "English"
        case .portuguese: "Portuguese"
        case .turkish: "Turkish"
        case .korean: "Korean"
        case .french: "French"
        case .russian: "Russian"
        case .uzbek: "Uzbek"
        case .chinese: "Chinese"
        case .japanese: "Japanese"
        case .indonesian: "Indonesian"
        }
    }

    /// Name in the language itself, for pickers.
    public var nativeName: String {
        switch self {
        case .urdu: "اردو"
        case .hindi: "हिन्दी"
        case .punjabi: "ਪੰਜਾਬੀ"
        case .spanish: "Español"
        case .arabic: "العربية"
        case .persian: "فارسی"
        case .english: "English"
        case .portuguese: "Português"
        case .turkish: "Türkçe"
        case .korean: "한국어"
        case .french: "Français"
        case .russian: "Русский"
        case .uzbek: "Oʻzbekcha"
        case .chinese: "中文"
        case .japanese: "日本語"
        case .indonesian: "Bahasa Indonesia"
        }
    }

    /// The script lyrics in this language are normally written in.
    public var script: Script {
        switch self {
        case .urdu: .nastaliq
        case .arabic: .arabic
        case .persian: .persian
        case .hindi: .devanagari
        case .punjabi: .gurmukhi
        case .korean: .hangul
        case .russian: .cyrillic
        case .chinese: .han
        case .japanese: .japanese
        // Uzbek is written in Latin letters today (Cyrillic in older songs: detected per line).
        case .spanish, .english, .portuguese, .turkish, .french, .uzbek, .indonesian: .latin
        }
    }

    /// Locale identifier used for on-device speech recognition.
    public var speechLocaleIdentifier: String {
        switch self {
        case .urdu: "ur-PK"
        case .hindi: "hi-IN"
        case .punjabi: "pa-IN"
        case .spanish: "es-ES"
        case .arabic: "ar-SA"
        case .persian: "fa-IR"
        case .english: "en-US"
        case .portuguese: "pt-BR"
        case .turkish: "tr-TR"
        case .korean: "ko-KR"
        case .french: "fr-FR"
        case .russian: "ru-RU"
        case .uzbek: "uz-UZ"
        case .chinese: "zh-CN"
        case .japanese: "ja-JP"
        case .indonesian: "id-ID"
        }
    }
}

/// Writing systems, with the layout facts the lyrics card needs.
public enum Script: String, Codable, CaseIterable, Sendable {
    case latin, devanagari, gurmukhi, arabic, persian, nastaliq, hangul, cyrillic, han, japanese

    public var isRightToLeft: Bool {
        switch self {
        case .arabic, .persian, .nastaliq: true
        default: false
        }
    }

    /// Nastaliq stacks diagonally and needs far more line height than Latin.
    public var lineHeightMultiplier: Double {
        switch self {
        case .nastaliq: 1.9
        case .arabic, .persian: 1.45
        case .devanagari, .gurmukhi: 1.35
        default: 1.2
        }
    }

    /// Preferred font. Nastaliq, Kohinoor, Geeza Pro and Mukta Mahee ship with iOS;
    /// Vazirmatn is bundled for Farsi. `Font.custom` falls back to the system font.
    public var preferredFontName: String? {
        switch self {
        case .nastaliq: "NotoNastaliqUrdu"
        case .arabic: "GeezaPro"
        case .persian: "Vazirmatn-Regular"
        case .devanagari: "KohinoorDevanagari-Regular"
        case .gurmukhi: "MuktaMahee-Regular"
        case .hangul, .latin, .cyrillic, .han, .japanese: nil
        }
    }

    /// A line mostly in English letters with a clause in others ("Did you do it? इसमें हाथ
    /// तो नहीं था?"): the script of the others, when there are at least `atLeast` of them.
    public static func other(in text: String, than latin: Script = .latin, atLeast: Int = 6) -> Script? {
        guard latin == .latin else { return nil }
        let rest = String(String.UnicodeScalarView(text.unicodeScalars.filter { v in
            !(v.isASCII || (0x00C0...0x024F).contains(v.value)) && CharacterSet.letters.contains(v)
        }))
        guard rest.unicodeScalars.count >= atLeast else { return nil }
        let script = detect(in: rest)
        return script == .latin ? nil : script
    }

    /// Detects the dominant script of a string by counting letters per Unicode block.
    public static func detect(in text: String) -> Script {
        var counts: [Script: Int] = [:]
        var sawPersianLetter = false
        var sawUrduLetter = false
        for scalar in text.unicodeScalars {
            let v = scalar.value
            switch v {
            case 0x0900...0x097F: counts[.devanagari, default: 0] += 1
            case 0x0A00...0x0A7F: counts[.gurmukhi, default: 0] += 1
            case 0xAC00...0xD7AF, 0x1100...0x11FF: counts[.hangul, default: 0] += 1
            case 0x0400...0x04FF: counts[.cyrillic, default: 0] += 1
            // Kana only appears in Japanese; Han characters alone are Chinese (or Japanese
            // kanji, decided below by any kana with them).
            case 0x3040...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9D: counts[.japanese, default: 0] += 1
            case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0xF900...0xFAFF: counts[.han, default: 0] += 1
            case 0x0600...0x06FF, 0x0750...0x077F, 0xFB50...0xFDFF, 0xFE70...0xFEFF:
                counts[.arabic, default: 0] += 1
                // ٹ ڈ ڑ ں ے ہ ھ are Urdu-only; پ چ ژ گ ک ی are shared by Urdu and Farsi.
                if [0x0679, 0x0688, 0x0691, 0x06BA, 0x06D2, 0x06C1, 0x06BE].contains(v) { sawUrduLetter = true }
                if [0x067E, 0x0686, 0x0698, 0x06AF, 0x06A9, 0x06CC].contains(v) { sawPersianLetter = true }
            case 0x0041...0x005A, 0x0061...0x007A, 0x00C0...0x024F: counts[.latin, default: 0] += 1
            default: break
            }
        }
        // Japanese mixes kanji with kana: any kana makes the Han characters Japanese.
        if let kana = counts[.japanese], kana > 0 {
            counts[.japanese] = kana + (counts[.han] ?? 0)
            counts[.han] = nil
        }
        guard let top = counts.max(by: { $0.value < $1.value })?.key else { return .latin }
        if top == .arabic {
            if sawUrduLetter { return .nastaliq }
            if sawPersianLetter { return .persian }
        }
        return top
    }
}

extension SongLanguage {
    /// Uzbek heard as Turkish: speech recognisers know Uzbek poorly and tag it "tr" (a talk
    /// in Uzbek was taken for Turkish or Urdu, and translated as Turkish or Indonesian).
    /// Uzbek's Latin letters have q, x, oʻ and gʻ, which Turkish's don't, and none of
    /// Turkish's ç ş ğ ı ö ü. Uzbek written out as Turkish ("öyle bir şey") isn't caught.
    public static func looksUzbek(_ text: String) -> Bool {
        let lower = text.lowercased()
        guard !lower.contains(where: { "çşğıöü".contains($0) }) else { return false }
        let words = lower.split(whereSeparator: { !$0.isLetter && !"'ʻʼ‘’".contains($0) })
        guard words.count >= 3 else { return false }
        return words.contains { word in
            word.contains("q") || word.contains("x")
                || ["o'", "g'", "oʻ", "gʻ", "o‘", "g‘", "oʼ", "gʼ", "o’", "g’"].contains(where: { word.contains($0) })
                || uzbekWords.contains(String(word))
        }
    }

    /// Common Uzbek words that Turkish doesn't have.
    static let uzbekWords: Set<String> = [
        "nima", "ikkita", "emas", "bilan", "uchun", "kerak", "ekan", "edi", "hozir", "juda", "endi", "keyin",
        "ular", "menga", "senga", "sizga", "bizga", "shunday", "aytdi", "kechir", "kechirasiz", "rahmat",
    ]

    /// Urdu and Hindi are one spoken language written two ways, and speech recognition
    /// tells them apart only by the odd word (Urdu speech is often named Hindi): either is
    /// written in the one the listener reads, the first of the two in their languages.
    /// Punjabi is close enough that Whisper names it Hindi too (93% sure, of a clip in
    /// Punjabi): for a listener who reads Punjabi and neither of the others first, Urdu or
    /// Hindi heard is Punjabi. Punjabi heard stays Punjabi.
    public static func written(_ heard: SongLanguage, for listening: [SongLanguage]) -> SongLanguage {
        guard heard == .urdu || heard == .hindi,
              let reads = listening.first(where: { $0 == .urdu || $0 == .hindi || $0 == .punjabi }) else { return heard }
        return reads
    }
}
