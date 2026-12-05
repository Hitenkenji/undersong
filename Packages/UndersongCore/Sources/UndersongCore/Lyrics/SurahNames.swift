import Foundation

/// Which surah a video's title names ("Surah Mulk", "Surat Al-Mulk | Surat No 67",
/// "سورة الملك", "سورہ ملک"): the recitation in it is most likely that one. Its words are
/// often found in other surahs too (Al-Mulk's "وهو على كل شيء قدير الذي خلق" lines up
/// with Hud's), so the title tells them apart.
public enum SurahNames {
    /// The surahs the title names after the word surah, in order, each once.
    public static func named(in title: String) -> [Int] {
        var found: [Int] = []
        func add(_ surah: Int?) { if let surah, !found.contains(surah) { found.append(surah) } }
        let latin = latinTokens(title)
        for (i, word) in latin.enumerated() where latinMarkers.contains(word) { add(latinName(after: i, in: latin)) }
        let arabic = TextNormalizer.tokens(title)
        for (i, word) in arabic.enumerated() where arabicMarkers.contains(word) { add(arabicName(after: i, in: arabic)) }
        return found
    }

    /// The surahs a recognised recitation's title names, with or without the word surah:
    /// Shazam names Alafasy's al-Mulk "Al-Mulk", and a compilation "Al-Balad, Ash-Shams,
    /// Al-Lail, Ad-Duha, Ash-Sharh, and At-Tin". Only for a title known to be a recitation's
    /// (a song or a talk may have a surah's name in it).
    public static func namedInRecitation(_ title: String) -> [Int] {
        let marked = named(in: title)
        if !marked.isEmpty { return marked }
        var found: [Int] = []
        for part in title.split(whereSeparator: { ",|&/;()[]–—".contains($0) }) {
            var words = latinTokens(String(part))
            while let first = words.first, ["and", "by", "the", "from"].contains(first) { words.removeFirst() }
            guard !words.isEmpty else { continue }
            for surah in named(in: "surah " + words.joined(separator: " ")) where !found.contains(surah) { found.append(surah) }
        }
        return found
    }

    // MARK: Latin letters

    static let latinMarkers: Set<String> = ["surah", "surat", "sura", "surath", "soorah", "soorat", "sourate", "suraah", "suratul"]
    /// The article and joining words before a name ("Al-Mulk", "Surah-e-Rahman", "Surat ul Mulk", "Aal-i-Imraan").
    static let latinArticles: Set<String> = ["al", "an", "ar", "as", "ash", "at", "ad", "adh", "az", "ath", "aal", "el", "ul", "i", "e"]

    /// Words in Latin letters and digits, apostrophes left out ("A'la" is "ala").
    public static func latinTokens(_ text: String) -> [String] {
        let plain = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
            .filter { !"'’‘`ʿʾ".contains($0) }
        return plain.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.map(String.init)
    }

    /// Spellings of one name made alike: "Yaseen" and "Yasin", "Kawthar" and "Kausar",
    /// "Muddaththir" and "Mudassir", "Baqarah" and "Baqara".
    static func latinKey(_ word: String) -> String {
        var s = String(word.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
            .filter { $0.isASCII && $0.isLetter })
        // French spellings end in a silent e ("Yassine", "Rahmane"): no name in the list does.
        if s.count > 4, s.hasSuffix("e"), let before = s.dropLast().last, !"aeiou".contains(before) { s.removeLast() }
        for (a, b) in [("ee", "i"), ("oo", "u"), ("ou", "u"), ("th", "s"), ("dh", "z"), ("ay", "ai"), ("aw", "au"), ("e", "a"), ("iy", "i")] {
            s = s.replacingOccurrences(of: a, with: b)
        }
        var out = ""
        for c in s where c != out.last { out.append(c) }
        if out.count > 3, out.last == "h", let before = out.dropLast().last, "aiu".contains(before) { out.removeLast() }
        return out
    }

    static func latinName(after marker: Int, in words: [String]) -> Int? {
        var i = marker + 1
        while i < words.count, ["no", "number", "num", "nr"].contains(words[i]) || latinArticles.contains(words[i]) { i += 1 }
        guard i < words.count else { return nil }
        if words[i].allSatisfy(\.isNumber) { return Int(words[i]).flatMap { (1...114).contains($0) ? $0 : nil } }
        // The longest name first: "Ya Sin", "Bani Israil", "Ha Mim Sajdah".
        for length in stride(from: 3, through: 1, by: -1) where i + length <= words.count {
            if let surah = latinTable[latinKey(words[i..<(i + length)].joined())] { return surah }
        }
        // Run together with its article ("Almulk").
        for article in ["al", "an", "ar", "as", "ash", "at", "ad", "az"] where words[i].hasPrefix(article) && words[i].count > article.count + 2 {
            if let surah = latinTable[latinKey(String(words[i].dropFirst(article.count)))] { return surah }
        }
        return nil
    }

    static let latinTable: [String: Int] = {
        var table: [String: Int] = [:]
        for (surah, names) in SurahNames.latinNames { for name in names { table[SurahNames.latinKey(name)] = surah } }
        return table
    }()

    static let latinNames: [Int: [String]] = [
        1: ["Fatiha", "Fatihah", "Faatiha"], 2: ["Baqarah", "Baqara"],
        3: ["Imran", "Imraan", "Al Imran", "Aal Imran", "Ale Imran"], 4: ["Nisa", "Nisaa"],
        5: ["Maidah", "Maida", "Maaida"], 6: ["Anam", "An'aam", "Anaam", "Inam"], 7: ["Araf", "A'raaf", "Aaraf"],
        8: ["Anfal", "Anfaal"], 9: ["Tawbah", "Taubah", "Baraah"], 10: ["Yunus", "Younus", "Yoonus"],
        11: ["Hud", "Hood"], 12: ["Yusuf", "Yousuf", "Yoosuf", "Yusuff"], 13: ["Rad", "Ra'd", "Raad"],
        14: ["Ibrahim", "Ibraheem"], 15: ["Hijr"], 16: ["Nahl"],
        17: ["Isra", "Israa", "Bani Israil", "Bani Israel", "Bani Isra'il"], 18: ["Kahf", "Kahaf", "Kehf"],
        19: ["Maryam", "Mariam", "Maryum"], 20: ["Taha", "Ta Ha", "Taa Haa", "Toha", "Ta-Ha"],
        21: ["Anbiya", "Anbiyaa"], 22: ["Hajj", "Haj"],
        23: ["Muminun", "Muminoon", "Mu'minun", "Mominoon", "Mominun"], 24: ["Nur", "Noor"],
        25: ["Furqan", "Furqaan"], 26: ["Shuara", "Shu'araa", "Shuaraa", "Shoara"], 27: ["Naml"], 28: ["Qasas"],
        29: ["Ankabut", "Ankaboot"], 30: ["Rum", "Room"], 31: ["Luqman", "Luqmaan", "Lukman"],
        32: ["Sajdah", "Sajda"], 33: ["Ahzab", "Ahzaab"], 34: ["Saba", "Saba'"], 35: ["Fatir", "Faatir"],
        36: ["Yasin", "Yaseen", "Ya Sin"], 37: ["Saffat", "Saaffaat", "Saffaat"], 38: ["Sad", "Saad", "Swad"],
        39: ["Zumar"], 40: ["Ghafir", "Ghaafir", "Momin", "Mumin", "Mu'min"],
        41: ["Fussilat", "Ha Mim Sajdah", "Hamim Sajdah"], 42: ["Shura", "Shoora"], 43: ["Zukhruf"],
        44: ["Dukhan", "Dukhaan"], 45: ["Jathiyah", "Jathiya", "Jaathiya", "Jasiyah"], 46: ["Ahqaf", "Ahqaaf"],
        47: ["Muhammad", "Mohammad"], 48: ["Fath", "Fatah"], 49: ["Hujurat", "Hujuraat"], 50: ["Qaf", "Qaaf"],
        51: ["Dhariyat", "Zariyat", "Dhaariyat", "Zariyaat"], 52: ["Tur", "Toor"], 53: ["Najm"], 54: ["Qamar"],
        55: ["Rahman", "Rahmaan", "Rehman", "Rahmān"],
        56: ["Waqiah", "Waqia", "Waqiya", "Waqi'ah", "Waaqia", "Waqiyah"], 57: ["Hadid", "Hadeed"],
        58: ["Mujadila", "Mujadilah", "Mujaadila", "Mujadalah"], 59: ["Hashr"],
        60: ["Mumtahanah", "Mumtahana", "Mumtahina"], 61: ["Saff", "Saf"],
        62: ["Jumuah", "Jumu'a", "Jumua", "Juma", "Jumah"], 63: ["Munafiqun", "Munaafiqoon", "Munafiqoon"],
        64: ["Taghabun", "Taghaabun"], 65: ["Talaq", "Talaaq"], 66: ["Tahrim", "Tahreem"], 67: ["Mulk"],
        68: ["Qalam"], 69: ["Haqqah", "Haaqqa", "Haqqa"], 70: ["Maarij", "Ma'aarij", "Ma'arij"], 71: ["Nuh", "Nooh"],
        72: ["Jinn", "Jin"], 73: ["Muzzammil", "Muzammil", "Muzzamil"],
        74: ["Muddaththir", "Muddathir", "Muddassir", "Mudassir", "Mudathir"],
        75: ["Qiyamah", "Qiyama", "Qiyaamah", "Qiyaama"], 76: ["Insan", "Insaan", "Dahr"],
        77: ["Mursalat", "Mursalaat"], 78: ["Naba", "Naba'"], 79: ["Naziat", "Nazi'at", "Naazi'aat"], 80: ["Abasa"],
        81: ["Takwir", "Takweer"], 82: ["Infitar", "Infitaar"], 83: ["Mutaffifin", "Mutaffifeen", "Tatfif"],
        84: ["Inshiqaq", "Inshiqaaq"], 85: ["Buruj", "Burooj"], 86: ["Tariq", "Taariq"],
        87: ["Ala", "A'la", "A'laa", "Aala"], 88: ["Ghashiyah", "Ghashiya", "Ghaashiya"], 89: ["Fajr"],
        90: ["Balad"], 91: ["Shams"], 92: ["Layl", "Lail"], 93: ["Duha", "Dhuha", "Zuha", "Dhuhaa"],
        94: ["Sharh", "Inshirah", "Alam Nashrah"], 95: ["Tin", "Teen"], 96: ["Alaq", "Iqra"], 97: ["Qadr", "Qadar"],
        98: ["Bayyinah", "Bayyina", "Bayinah"], 99: ["Zalzalah", "Zalzala", "Zilzal", "Zilzaal"],
        100: ["Adiyat", "Aadiyaat", "Adiyaat"], 101: ["Qariah", "Qari'a", "Qaari'a", "Qariyah"],
        102: ["Takathur", "Takaathur"], 103: ["Asr"], 104: ["Humazah", "Humaza"], 105: ["Fil", "Feel"],
        106: ["Quraish", "Quraysh"], 107: ["Maun", "Ma'un", "Maa'un", "Maoon"],
        108: ["Kawthar", "Kausar", "Kauthar", "Kawsar"], 109: ["Kafirun", "Kaafiroon", "Kafiroon"], 110: ["Nasr"],
        111: ["Masad", "Lahab", "Tabbat"], 112: ["Ikhlas", "Ikhlaas"], 113: ["Falaq"], 114: ["Nas", "Naas"]
    ]

    // MARK: Arabic letters

    /// سورة, سورہ, سورۃ, سورت (as `TextNormalizer` writes them).
    static let arabicMarkers: Set<String> = ["سوره", "سورۃ", "سورت"]

    /// Without hamza seats or the article, as Urdu often writes them ("سورہ ملک", "سورہ مومنون").
    static func arabicKey(_ word: String) -> String {
        var w = word.replacingOccurrences(of: "ء", with: "").replacingOccurrences(of: "ئ", with: "ی").replacingOccurrences(of: "ؤ", with: "و")
        if w.count >= 4, w.hasPrefix("ال") { w.removeFirst(2) }
        return w
    }

    static func arabicName(after marker: Int, in words: [String]) -> Int? {
        var i = marker + 1
        while i < words.count, words[i] == "ال" { i += 1 }
        guard i < words.count else { return nil }
        if i + 1 < words.count, let surah = arabicTable[arabicKey(words[i]) + " " + arabicKey(words[i + 1])] { return surah }
        return arabicTable[arabicKey(words[i])]
    }

    static let arabicTable: [String: Int] = {
        var table: [String: Int] = [:]
        for (surah, names) in SurahNames.arabicNames {
            for name in names { table[TextNormalizer.tokens(name).drop(while: { $0 == "ال" }).map(SurahNames.arabicKey).joined(separator: " ")] = surah }
        }
        return table
    }()

    static let arabicNames: [Int: [String]] = [
        1: ["الفاتحة"], 2: ["البقرة"], 3: ["آل عمران"], 4: ["النساء"], 5: ["المائدة"], 6: ["الأنعام"],
        7: ["الأعراف"], 8: ["الأنفال"], 9: ["التوبة", "براءة"], 10: ["يونس"], 11: ["هود"], 12: ["يوسف"],
        13: ["الرعد"], 14: ["إبراهيم"], 15: ["الحجر"], 16: ["النحل"], 17: ["الإسراء", "بني إسرائيل"],
        18: ["الكهف"], 19: ["مريم"], 20: ["طه"], 21: ["الأنبياء"], 22: ["الحج"], 23: ["المؤمنون"],
        24: ["النور"], 25: ["الفرقان"], 26: ["الشعراء"], 27: ["النمل"], 28: ["القصص"], 29: ["العنكبوت"],
        30: ["الروم"], 31: ["لقمان"], 32: ["السجدة"], 33: ["الأحزاب"], 34: ["سبأ"], 35: ["فاطر"],
        36: ["يس", "يسين", "ياسين"], 37: ["الصافات"], 38: ["ص"], 39: ["الزمر"], 40: ["غافر", "المؤمن"],
        41: ["فصلت", "حم السجدة"], 42: ["الشورى"], 43: ["الزخرف"], 44: ["الدخان"], 45: ["الجاثية"],
        46: ["الأحقاف"], 47: ["محمد"], 48: ["الفتح"], 49: ["الحجرات"], 50: ["ق"], 51: ["الذاريات"],
        52: ["الطور"], 53: ["النجم"], 54: ["القمر"], 55: ["الرحمن"], 56: ["الواقعة"], 57: ["الحديد"],
        58: ["المجادلة"], 59: ["الحشر"], 60: ["الممتحنة"], 61: ["الصف"], 62: ["الجمعة"], 63: ["المنافقون"],
        64: ["التغابن"], 65: ["الطلاق"], 66: ["التحريم"], 67: ["الملك"], 68: ["القلم"], 69: ["الحاقة"],
        70: ["المعارج"], 71: ["نوح"], 72: ["الجن"], 73: ["المزمل"], 74: ["المدثر"], 75: ["القيامة"],
        76: ["الإنسان", "الدهر"], 77: ["المرسلات"], 78: ["النبأ"], 79: ["النازعات"], 80: ["عبس"],
        81: ["التكوير"], 82: ["الانفطار"], 83: ["المطففين"], 84: ["الانشقاق"], 85: ["البروج"],
        86: ["الطارق"], 87: ["الأعلى"], 88: ["الغاشية"], 89: ["الفجر"], 90: ["البلد"], 91: ["الشمس"],
        92: ["الليل"], 93: ["الضحى"], 94: ["الشرح", "الانشراح", "ألم نشرح"], 95: ["التين"], 96: ["العلق"],
        97: ["القدر"], 98: ["البينة"], 99: ["الزلزلة", "الزلزال"], 100: ["العاديات"], 101: ["القارعة"],
        102: ["التكاثر"], 103: ["العصر"], 104: ["الهمزة"], 105: ["الفيل"], 106: ["قريش"], 107: ["الماعون"],
        108: ["الكوثر"], 109: ["الكافرون"], 110: ["النصر"], 111: ["المسد", "اللهب", "تبت"], 112: ["الإخلاص"],
        113: ["الفلق"], 114: ["الناس"]
    ]
}
