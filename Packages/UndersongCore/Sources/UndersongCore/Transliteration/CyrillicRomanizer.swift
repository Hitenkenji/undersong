import Foundation

/// Russian (and older Uzbek) Cyrillic in the Latin spelling people use for lyrics online:
/// "ya lyublyu tebya", not the scholarly "â lûblû tebâ".
public enum CyrillicRomanizer {
    static let russian: [Character: String] = [
        "а": "a", "б": "b", "в": "v", "г": "g", "д": "d", "е": "e", "ё": "yo", "ж": "zh", "з": "z", "и": "i",
        "й": "y", "к": "k", "л": "l", "м": "m", "н": "n", "о": "o", "п": "p", "р": "r", "с": "s", "т": "t",
        "у": "u", "ф": "f", "х": "kh", "ц": "ts", "ч": "ch", "ш": "sh", "щ": "shch", "ъ": "", "ы": "y", "ь": "",
        "э": "e", "ю": "yu", "я": "ya",
    ]
    /// Uzbek's own letters, as in its official Latin alphabet.
    static let uzbek: [Character: String] = [
        "ў": "o'", "қ": "q", "ғ": "g'", "ҳ": "h", "х": "x", "ц": "s", "щ": "sh", "ъ": "'", "е": "e", "й": "y",
    ]

    public static func romanize(_ text: String, uzbek isUzbek: Bool = false) -> String {
        var out = ""
        var previous: Character = " "
        for ch in text {
            let lower = Character(ch.lowercased())
            var latin = (isUzbek ? uzbek[lower] : nil) ?? russian[lower]
            // "е" at the start of a word, or after a vowel, sounds "ye" in Russian.
            if !isUzbek, lower == "е", !previous.isLetter || "аеёиоуыэюя".contains(previous) { latin = "ye" }
            if let latin {
                let isUpper = ch.isUppercase && !latin.isEmpty
                out += isUpper ? latin.prefix(1).uppercased() + latin.dropFirst() : latin
            } else {
                out.append(ch)
            }
            previous = lower
        }
        return out
    }
}
