import Foundation

/// Captions: where the words heard in one clip break into lines. Where the speech paused
/// (someone answering, a new thought) or a sentence ended, a new line starts, as long as
/// both sides have enough words to read (and translate) on their own, so a conversation
/// reads turn by turn instead of in clip-sized pieces.
public enum CaptionBreaks {
    /// From one word's start to the next's: a word itself lasts about half a second, so
    /// this is a pause of about a second or more.
    public static let pause: TimeInterval = 1.6

    public static func split(_ words: [HeardWord], pause: TimeInterval = pause, minimumWords: Int = 3) -> [[HeardWord]] {
        guard !words.isEmpty else { return [] }
        guard words.count >= minimumWords * 2 else { return [words] }
        var parts: [[HeardWord]] = []
        var current: [HeardWord] = []
        for (i, word) in words.enumerated() {
            if let previous = current.last, current.count >= minimumWords, words.count - i >= minimumWords,
               word.time - previous.time >= pause || endsSentence(previous.text) {
                parts.append(current)
                current = []
            }
            current.append(word)
        }
        if !current.isEmpty { parts.append(current) }
        return parts
    }

    /// A word that ends a sentence: ".", "?", "!", Urdu's "۔", Arabic's "؟", Hindi's "।",
    /// and Chinese and Japanese "。？！".
    public static func endsSentence(_ word: String) -> Bool {
        guard let last = word.trimmingCharacters(in: .whitespacesAndNewlines).last else { return false }
        return ".?!۔؟।。？！".contains(last)
    }

    /// Words a line can't end on without leaving its clause open: a translator given
    /// "…created heaven with difficulty and hell" | "with desire, those who…" or "…and would
    /// not" | "listen to it…" makes up an ending for the first ("and hell with ease") and drops
    /// the start of the next.
    static let openWords: Set<String> = [
        "and", "or", "but", "nor", "if", "which", "who", "whom", "whose", "where", "when", "because", "as", "than",
        "the", "a", "an", "of", "to", "for", "from", "with", "into", "upon", "by",
        "at", "about", "between", "during", "among", "towards", "toward", "against", "every", "each", "these", "those", "his",
        "we", "they", "he", "she", "i", "my", "our", "your", "their", "its",
        "would", "should", "must", "shall", "not", "very",
        "aur", "agar", "lekin", "magar", "kyunki", "taake", "phir", "kya",
        // Who did it, its verb still to come ("…kya aapne" | "kabhi ye socha hai…").
        "maine", "humne", "hamne", "aapne", "tumne", "usne", "unhone", "isne", "inhone",
        "اور", "کہ", "اگر", "لیکن", "مگر", "کیونکہ", "تاکہ", "یا", "جو", "جب", "پھر",
        "और", "कि", "अगर", "लेकिन", "मगर", "क्योंकि", "ताकि", "या", "जो", "जब", "फिर", "क्या",
        "मैंने", "हमने", "आपने", "तुमने", "उसने", "उन्होंने", "इसने", "इन्होंने",
    ]

    /// Hindustani words that follow the word they belong to, never opening a sentence: a
    /// caption starting with one ("ka sabab ban sakta hai.") finishes the line before's
    /// clause ("…kai dinon ki sharmindagi ya afsos"). Not "toh", "par" and "main", which can
    /// ("Toh phir…", "Par…", "Main…"), nor a word in capitals.
    static let followers: Set<String> = [
        "ka", "ki", "ke", "ko", "se", "ne", "bhi", "bhee",
        "کا", "کے", "کو", "سے", "نے", "بھی",
        "का", "की", "के", "को", "से", "ने", "भी",
    ]

    /// English words that open a new speaker's turn when a caption starts with them, capital
    /// and all ("I'm from Pakistan" | "Are you Pakistani?" isn't one line).
    static let turnOpeners: Set<String> = [
        "Are", "Is", "Do", "Does", "Did", "What", "Where", "When", "Why", "How", "Who", "Which", "Can", "Could", "Would",
        "Will", "Have", "Has", "Yes", "Yeah", "No", "Okay", "OK", "Hello", "Hi", "Thanks", "Thank",
    ]

    /// Whether a caption starts a new speaker's turn: a question or an answer, capitalised.
    public static func opensTurn(_ text: String) -> Bool {
        guard let first = text.split(whereSeparator: \.isWhitespace).first else { return false }
        return turnOpeners.contains(String(first).trimmingCharacters(in: .punctuationCharacters))
    }

    /// A title's first word and the words that finish it: captions punctuated by a machine
    /// put a full stop between them ("…sabr ikhtiyar kare Nabi." | "Kareem ne…"), and the
    /// first word then hangs off the end of the sentence before.
    static let titles: [String: Set<String>] = [
        "nabi": ["kareem", "karim", "pak", "paak", "akram"], "allah": ["taala", "tala", "ta'ala", "pak", "paak"],
        "rasool": ["allah", "ullah", "kareem", "pak", "akram"], "rasul": ["allah", "ullah", "kareem", "pak"], "huzoor": ["pak", "akram"],
        "نبی": ["کریم", "پاک", "اکرم"], "اللہ": ["تعالیٰ", "تعالی", "پاک"], "رسول": ["اللہ", "کریم", "پاک", "اکرم"], "حضور": ["پاک", "اکرم"],
        "नबी": ["करीम", "पाक"], "अल्लाह": ["तआला", "ताला", "पाक"], "रसूल": ["अल्लाह", "करीम", "पाक"], "हुज़ूर": ["पाक"],
    ]

    /// Hindustani words a line can end on with its verb still to come ("…doosre pahluon mein
    /// bhee" | "nazm-o-zabt qaim kar sakta hai."): after a noun, so they stay with it.
    static let postpositions: Set<String> = [
        "bhi", "bhee", "mein", "main", "ko", "ka", "ki", "ke", "se", "par", "ne", "toh",
        "بھی", "میں", "کو", "کا", "کی", "کے", "سے", "پر", "نے", "تو",
        "भी", "में", "को", "का", "की", "के", "से", "पर", "ने", "तो",
    ]

    /// Hindustani verbs and helpers that end a clause, said after what they're about: a line
    /// starting with them finishes the line before ("…thanda karta hai yaad" | "rakhen Agar…").
    static let clauseEnders: Set<String> = [
        "hai", "hain", "tha", "thi", "thay", "hoga", "hogi", "honge", "rakhen", "rakhein", "rakhna", "rakho",
        "karen", "karein", "karna", "karo", "karta", "karti", "karte", "jaye", "jayen", "jaen", "jata", "jati", "jate",
        "sakta", "sakti", "sakte", "chahiye", "chahie", "dena", "dein", "lena", "lein", "diya", "liya",
        "gaya", "gayi", "gaye", "raha", "rahi", "rahe",
        // The future, written as one word in English letters ("bach jayenge") and as its own
        // word in Urdu and Hindi ones ("بچ جائیں گے").
        "jayega", "jayegi", "jayenge", "jaega", "jaegi", "jaenge", "jaoge", "karega", "karegi", "karenge", "karoge",
        "dega", "degi", "denge", "doge", "lega", "legi", "lenge", "loge", "sakega", "sakegi", "sakenge", "sakoge",
        "milega", "milegi", "milenge", "rahega", "rahegi", "rahenge", "hoge", "padega", "padegi", "padenge",
        "گا", "گی", "گے", "जाएगा", "जाएगी", "जाएंगे", "जायेंगे", "करेगा", "करेंगे", "देगा", "देंगे", "मिलेगा", "होंगे",
        "ہے", "ہیں", "تھا", "تھی", "تھے", "ہوگا", "ہوگی", "رکھیں", "کریں", "کرنا", "کرو", "کرتا", "کرتی", "کرتے",
        "جائیں", "جاتا", "جاتی", "جاتے", "سکتا", "سکتی", "سکتے", "چاہیے", "دیں", "لیں", "دیا", "لیا", "گیا", "گئی", "گئے", "رہا", "رہی", "رہے",
        "है", "हैं", "था", "थी", "थे", "होगा", "रखें", "करें", "करना", "करता", "करती", "करते", "जाएं", "जाता",
        "सकता", "सकती", "सकते", "चाहिए", "दें", "लें", "दिया", "लिया", "गया", "गई", "गए", "रहा", "रही", "रहे",
    ]

    /// Helpers said after a verb ("sikhata hai", "سکھاتا ہے"). Not English's "the".
    static let auxiliaries: Set<String> = [
        "hai", "hain", "tha", "thi", "thay", "hoga", "hogi", "honge",
        "ہے", "ہیں", "تھا", "تھی", "تھے", "ہوگا", "ہوگی",
        "है", "हैं", "था", "थी", "थे", "होगा", "होगी",
    ]

    /// A verb in its "-ta" form ("sikhata", "سکھاتا", "सिखाता"), which a helper follows.
    static func isParticiple(_ word: Substring) -> Bool {
        let k = key(word)
        if k.unicodeScalars.allSatisfy(\.isASCII) {
            return k.count >= 4 && ["ta", "ti", "te", "tay"].contains(where: { k.hasSuffix($0) }) && !(word.first?.isUppercase ?? false)
        }
        return k.count >= 3 && ["تا", "تی", "تے", "ता", "ती", "ते"].contains(where: { k.hasSuffix($0) })
    }

    /// Whether a line ends with its clause still open: on a word that opens one, or a
    /// Hindustani postposition with its verb still to come.
    public static func hangs(_ text: String) -> Bool {
        guard let last = text.split(whereSeparator: \.isWhitespace).last, !endsSentence(String(last)),
              let end = last.last, !",;:،".contains(end) else { return false }
        return openEnd(text) > 0 || postpositions.contains(key(last))
    }

    private static func key(_ word: Substring) -> String { word.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "'" } }

    /// How many of the last words of a line (up to three) leave its clause open.
    public static func openEnd(_ text: String) -> Int {
        let words = text.split(whereSeparator: \.isWhitespace)
        var n = 0
        for word in words.reversed().prefix(3) {
            // "…very afraid, we": a comma closes what's before it.
            guard let last = word.last, !",;:،".contains(last), !endsSentence(String(word)) else { break }
            guard openWords.contains(key(word)) else { break }
            n += 1
        }
        return n
    }

    /// Where a caption starting a new line breaks from the line before it, when that line was
    /// left mid-clause. Both keep at least three words; unchanged otherwise.
    /// - The start of a sentence the line before ends on goes onto the new line ("…focus on
    ///   it. The Quran says" | "Ma Rabbim…").
    /// - Else a short clause the caption starts with, ended by a comma ("with desire, those
    ///   who follow…", or one word in small letters: "…who would ignore" | "it, make a
    ///   mockery…"), goes onto the line before; ended by a full stop, only when the line
    ///   before ends on a word that leaves it open ("…they would not" | "listen. Then…"), since
    ///   a short sentence ("Believe this.") is as likely to open what follows.
    /// - Else the words the line before ends on that leave it open ("…of it and would not")
    ///   go onto the new one.
    /// A caption that's all the end of the line before's clause ("nazm U jabt kayam kar
    /// sakta hai.") goes onto it whole: the new line is empty. One or two words after that
    /// clause's full stop ("…sakta hai. Number") start the new line, which grows as the
    /// caption does.
    /// A title cut by a full stop ("…kare Nabi." | "Kareem ne…") is put back together on the
    /// new line.
    public static func rebreak(_ before: String, _ next: String) -> (before: String, next: String) {
        let had = before.split(whereSeparator: \.isWhitespace)
        let words = next.split(whereSeparator: \.isWhitespace)
        // A title cut by a full stop: its first word goes onto the new line, and the stop to
        // the word before it ("…kare Nabi." | "Kareem ne…" → "…kare." | "Nabi Kareem ne…").
        if had.count >= 4, let lastWord = had.last, let stop = lastWord.last, ".۔।".contains(stop), let first = words.first,
           titles[key(lastWord)]?.contains(key(first)) == true, let previous = had.dropLast().last,
           let end = previous.last, !",;:،.?!۔؟।".contains(end) {
            return ((had.dropLast(2) + [Substring(previous + String(stop))]).joined(separator: " "), ([lastWord.dropLast()] + words).joined(separator: " "))
        }
        guard let lastWord = had.last, let end = lastWord.last, !",;:،".contains(end), !endsSentence(String(lastWord)) else { return (before, next) }
        if let stop = had.dropLast().lastIndex(where: { endsSentence(String($0)) && !isAbbreviation($0) }),
           had.count - (stop + 1) <= 5, stop + 1 >= 3 {
            return (had[...stop].joined(separator: " "), (had[(stop + 1)...] + words).joined(separator: " "))
        }
        // Verbs that end the line before's clause (in small letters, written in English ones).
        var enders = words.prefix(3).prefix { clauseEnders.contains(key($0)) && !($0.first?.isUppercase ?? false) }.count
        // A verb and its helper too ("…Islam hamen" | "sikhata hai ki…": translated apart,
        // both lines said "Islam teaches us"), and any helpers after them.
        if enders == 0, words.count >= 2, auxiliaries.contains(key(words[1])), isParticiple(words[0]), openEnd(before) == 0 {
            enders = 2 + words.dropFirst(2).prefix(2).prefix { clauseEnders.contains(key($0)) && !($0.first?.isUppercase ?? false) }.count
        }
        if enders > 0, words.count - enders >= 3 || enders == words.count {
            return ((had + words.prefix(enders)).joined(separator: " "), words.dropFirst(enders).joined(separator: " "))
        }
        let open = openEnd(before)
        let continues = words.first.map { followers.contains(key($0)) && !($0.first?.isUppercase ?? false) } ?? false
        let hangs = open > 0 || postpositions.contains(key(lastWord)) || continues
        if let k = words.indices.prefix(hangs ? 8 : 4).first(where: { k in
            (k < 4 && words[k].last.map { ",;:،".contains($0) } == true) || (hangs && endsSentence(String(words[k])))
        }), k >= 1 || hangs || words[0].first?.isLowercase == true,
           words.count - (k + 1) >= 3 || hangs && (k == words.count - 1 || endsSentence(String(words[k])) && words.count - (k + 1) <= 2) {
            return ((had + words[...k]).joined(separator: " "), words[(k + 1)...].joined(separator: " "))
        }
        // Hindustani captions written by a machine seldom have a full stop: the clause ends
        // after its verb ("ka sabab ban sakta hai" | "Islam hamen…"). Not after "ki" (also
        // "that") or "toh" ("then"): a whole clause follows those ("…kaha ki" | "Ho sakta hai
        // ki woh aaye").
        let afterNoun = postpositions.contains(key(lastWord)) && !["ki", "toh", "to"].contains(key(lastWord))
        // (A line ending on words that open a clause gives them to the new line instead, below.)
        if open == 0, continues || afterNoun, let k = words.indices.prefix(8).first(where: { k in
            k >= 1 && clauseEnders.contains(key(words[k])) && (k + 1 == words.count || !clauseEnders.contains(key(words[k + 1])))
        }) {
            return ((had + words[...k]).joined(separator: " "), words[(k + 1)...].joined(separator: " "))
        }
        if open > 0, had.count - open >= 3 {
            return (had.dropLast(open).joined(separator: " "), (had.suffix(open) + words).joined(separator: " "))
        }
        // "…Ek lamhe ka" | "gussa sau din ke…": the word the line before's "ka" belongs to, at
        // least (not "ki", also "that", which a whole clause follows).
        if ["ka", "ke", "کا", "کے", "का", "के"].contains(key(lastWord)), words.count >= 4, let first = words.first,
           !openWords.contains(key(first)), !followers.contains(key(first)), !clauseEnders.contains(key(first)) {
            return ((had + [first]).joined(separator: " "), words.dropFirst().joined(separator: " "))
        }
        return (before, next)
    }

    /// "Mr.", "Dr.", "St.": a full stop that doesn't end a sentence.
    private static func isAbbreviation(_ word: Substring) -> Bool {
        ["mr.", "mrs.", "ms.", "dr.", "st.", "sr.", "jr.", "vs.", "etc.", "no.", "prof."].contains(word.lowercased())
    }

    /// A caption joined onto the one before, without the words it starts with that the one
    /// before ended with: a word-by-word caption wrapping to a new line can show its last
    /// word again first ("…say next: \"Ulaika" | "Ulaika hadahumullah…" read "Ulaika Ulaika").
    /// Up to three words.
    public static func withoutRepeat(of before: String, in next: String) -> String {
        func key(_ word: Substring) -> String { word.lowercased().filter { $0.isLetter || $0.isNumber } }
        let had = before.split(whereSeparator: \.isWhitespace).map(key).filter { !$0.isEmpty }
        let words = next.split(whereSeparator: \.isWhitespace)
        let keys = words.map(key)
        for n in stride(from: min(3, had.count, words.count - 1), through: 1, by: -1)
            where Array(had.suffix(n)) == Array(keys.prefix(n)) && !keys.prefix(n).contains("") {
            return words.dropFirst(n).joined(separator: " ")
        }
        return next
    }
}
