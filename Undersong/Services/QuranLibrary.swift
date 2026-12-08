import Foundation
import UndersongCore

/// How the Quran's Arabic is written on the card: the mushaf style and the font made for it.
enum QuranFont: String, CaseIterable, Identifiable, Sendable {
    /// The Madinah mushaf's Uthmani script, in the King Fahd Complex's own font.
    case kfgqpcHafs
    case amiriQuran
    case scheherazade
    /// The South Asian (IndoPak) mushaf style, as printed in Pakistan and India.
    case pdmsSaleem
    case kfgqpcNastaleeq

    var id: String { rawValue }

    var title: String {
        switch self {
        case .kfgqpcHafs: "Uthmani · KFGQPC Hafs"
        case .amiriQuran: "Uthmani · Amiri Quran"
        case .scheherazade: "Uthmani · Scheherazade"
        case .pdmsSaleem: "IndoPak · PDMS Saleem"
        case .kfgqpcNastaleeq: "IndoPak · KFGQPC Nastaleeq"
        }
    }

    /// The font's PostScript name (the files are listed under UIAppFonts).
    var fontName: String {
        switch self {
        case .kfgqpcHafs: "KFGQPCHAFSUthmanicScript-Regula"
        case .amiriQuran: "AmiriQuran-Regular"
        case .scheherazade: "ScheherazadeNew-Regular"
        case .pdmsSaleem: "_PDMS_Saleem_QuranFont"
        case .kfgqpcNastaleeq: "KFGQPCNastaleeq-Regular"
        }
    }

    /// The South Asian mushaf style.
    var isIndoPak: Bool { self == .pdmsSaleem || self == .kfgqpcNastaleeq }

    /// How much larger than ordinary text it's drawn, so every font reads at about the
    /// same size (PDMS Saleem's letters are small for their point size, Amiri's large).
    var sizeScale: CGFloat {
        switch self {
        case .kfgqpcHafs, .kfgqpcNastaleeq: 1.15
        case .amiriQuran: 1.0
        case .scheherazade: 1.05
        case .pdmsSaleem: 1.35
        }
    }

    /// Room between lines for the marks above and below the letters, as a share of the
    /// drawn size: Amiri's own line height already leaves room.
    var lineGap: CGFloat {
        switch self {
        case .amiriQuran: 0.05
        case .scheherazade: 0.35
        default: 0.6
        }
    }

    /// The bundled text this font is made for.
    var textFile: String {
        switch self {
        case .kfgqpcHafs, .amiriQuran, .scheherazade: "quran-uthmani"
        case .pdmsSaleem: "quran-indopak"
        case .kfgqpcNastaleeq: "quran-nastaleeq"
        }
    }

    /// Al-Fatiha's first ayah in this font's own text, to show what the font looks like.
    var sample: String {
        switch self {
        case .kfgqpcHafs, .amiriQuran, .scheherazade: display("بِسۡمِ ٱللَّهِ ٱلرَّحۡمَٰنِ ٱلرَّحِيمِ", ayah: 1)
        case .pdmsSaleem: display("بِسۡمِ اللّٰهِ الرَّحۡمٰنِ الرَّحِيۡمِ", ayah: 1)
        case .kfgqpcNastaleeq: display("بِسۡمِ اللّٰهِ الرَّحۡمٰنِ الرَّحِيۡمِ ١", ayah: 1)
        }
    }

    /// An ayah as this font shows it, with its number in the end-of-ayah sign.
    func display(_ text: String, ayah: Int) -> String {
        switch self {
        case .kfgqpcNastaleeq:
            // This text carries its own numbers and signs, in the Complex's encoding.
            return text
        case .kfgqpcHafs:
            // The text was moved to standard Unicode for the open tanween marks; the
            // Complex's font has them where its own text puts them.
            let swaps: [UInt32: Unicode.Scalar] = [0x08F2: "\u{0656}", 0x08F0: "\u{0657}", 0x08F1: "\u{065E}"]
            var own = String.UnicodeScalarView()
            for scalar in text.unicodeScalars { own.append(swaps[scalar.value] ?? scalar) }
            // Its digits draw inside the end-of-ayah rosette on their own.
            return String(own) + " " + Self.arabicDigits(ayah)
        case .pdmsSaleem:
            // Its end-of-ayah sign doesn't hold a number and its Arabic digits are blank:
            // the number in ornate brackets, in the Urdu digits it does draw. Its space
            // is narrow, so words get two.
            return text.replacingOccurrences(of: " ", with: "  ") + " \u{FD3F}" + Self.arabicDigits(ayah, urdu: true) + "\u{FD3E}"
        default:
            return text + " \u{06DD}" + Self.arabicDigits(ayah)
        }
    }

    static func arabicDigits(_ n: Int, urdu: Bool = false) -> String {
        let zero: UInt32 = urdu ? 0x06F0 : 0x0660
        return String(String(n).compactMap { $0.wholeNumberValue.map { Character(Unicode.Scalar(zero + UInt32($0))!) } })
    }
}

/// The Quran's text (bundled with Capiche) and its transliteration, and its translations
/// (fetched once per surah, then kept), for following a recitation ayah by ayah.
actor QuranLibrary {
    struct Surah: Sendable, Decodable {
        let n: Int
        /// Its name as usually written in English ("Al-Mulk").
        let name: String
        /// What the name means ("The Sovereignty").
        let meaning: String
        let arabic: String
        let ayahs: Int
    }

    /// Only Capiche carries the Quran's text.
    static var isAvailable: Bool { Bundle.main.url(forResource: "quran-match", withExtension: "txt") != nil }

    private var index: QuranIndex?
    private var texts: [String: [Int: [String]]] = [:]
    private var surahList: [Int: Surah]?
    private var fetched: [String: [String]] = [:]

    /// The text the heard words are matched against: plain spelling, no marks.
    func matchIndex() -> QuranIndex? {
        if let index { return index }
        guard let byFile = load("quran-match") else { return nil }
        var ayahs: [QuranIndex.Ayah] = []
        ayahs.reserveCapacity(6236)
        for (surah, lines) in byFile {
            for (i, text) in lines.enumerated() { ayahs.append(.init(surah: surah, ayah: i + 1, text: text)) }
        }
        let built = QuranIndex(ayahs: ayahs)
        index = built
        print("[Undersong] quran: \(ayahs.count) ayahs ready to follow")
        return built
    }

    /// Every ayah in Latin letters as it's recited, to find the Quran quoted in a talk's
    /// English captions ("wa ma khalaqtul jinna…"). Written from the Uthmani text on the phone.
    func latinIndex() -> QuranLatinIndex? {
        if let latin { return latin }
        guard let uthmani = load("quran-uthmani") else { return nil }
        var entries: [QuranLatinIndex.Entry] = []
        entries.reserveCapacity(6236)
        for (surah, lines) in uthmani {
            for (i, text) in lines.enumerated() {
                entries.append(.init(surah: surah, ayah: i + 1, latin: QuranTransliteration.latin(text, surah: surah, ayah: i + 1)))
            }
        }
        let built = QuranLatinIndex(entries)
        latin = built
        print("[Undersong] quran: \(entries.count) ayahs ready to find in Latin letters")
        return built
    }
    private var latin: QuranLatinIndex?

    /// Where the mushaf marks a place to pause inside each ayah, by surah: the words, as
    /// counted in the text matched against, after which it does (see `QuranIndex.waqfStops`).
    func waqfStops() -> [Int: [[Int]]] {
        if let stops { return stops }
        guard let uthmani = load("quran-uthmani"), let plain = load("quran-match") else { return [:] }
        var bySurah: [Int: [[Int]]] = [:]
        for (surah, lines) in plain {
            let marked = uthmani[surah] ?? []
            bySurah[surah] = lines.enumerated().map { i, line in
                guard i < marked.count else { return [] }
                return QuranIndex.waqfStops(uthmani: marked[i], words: TextNormalizer.tokens(line).count)
            }
        }
        stops = bySurah
        return bySurah
    }
    private var stops: [Int: [[Int]]]?

    func surah(_ n: Int) -> Surah? {
        if surahList == nil,
           let url = Bundle.main.url(forResource: "surahs", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let list = try? JSONDecoder().decode([Surah].self, from: data) {
            surahList = Dictionary(uniqueKeysWithValues: list.map { ($0.n, $0) })
        }
        return surahList?[n]
    }

    /// A surah's ayahs as `font` writes them (index 0 is ayah 1).
    func ayahs(surah: Int, font: QuranFont) -> [String]? {
        guard let lines = load(font.textFile)?[surah] else { return nil }
        return lines.enumerated().map { font.display($0.element, ayah: $0.offset + 1) }
    }

    /// The surah's meaning in `language`, one line per ayah, from a translation scholars
    /// trust (Mufti Taqi Usmani's in English and Urdu). Nil for Arabic, or offline the first time.
    func translation(surah: Int, into language: SongLanguage) async -> [String]? {
        guard let name = Self.translationEdition[language] else { return nil }
        return await edition(name, surah: surah)
    }

    /// The surah in Latin letters, as it's recited: written from the Uthmani text on the
    /// phone, so it's there offline too.
    func transliteration(surah: Int) async -> [String]? {
        let key = "latin/\(surah)"
        if let lines = fetched[key] { return lines }
        guard let lines = load("quran-uthmani")?[surah] else { return nil }
        let latin = lines.enumerated().map { QuranTransliteration.latin($0.element, surah: surah, ayah: $0.offset + 1) }
        fetched[key] = latin
        return latin
    }

    /// The words of the surah's meaning in `language`, per ayah, from the translations
    /// most often read out in recitation videos (Jalandhari's, Junagarhi's, Mufti Taqi
    /// Usmani's, Maududi's in Urdu): speech that shares many of them is a translation being
    /// read, not a talk. Only the words that carry meaning, not "ہے", "اور", "the".
    func meaningWords(surah: Int, language: SongLanguage) async -> [Set<String>]? {
        guard let names = Self.readAloudEditions[language] else { return nil }
        var perAyah: [Set<String>] = []
        for name in names {
            guard let lines = await edition(name, surah: surah) else { continue }
            if perAyah.isEmpty { perAyah = Array(repeating: [], count: lines.count) }
            guard lines.count == perAyah.count else { continue }
            for (i, line) in lines.enumerated() { perAyah[i].formUnion(Self.meaningTokens(line)) }
        }
        return perAyah.isEmpty ? nil : perAyah
    }

    static func meaningTokens(_ text: String) -> Set<String> {
        Set(TextNormalizer.tokens(text).filter { $0.count >= 3 && !meaningStopwords.contains($0) })
    }

    static let readAloudEditions: [SongLanguage: [String]] = [
        .urdu: ["urd-fatehmuhammadja", "urd-muhammadjunagar", "urd-muhammadtaqiusm", "urd-abulaalamaududi"],
        .english: ["eng-ummmuhammad", "eng-muftitaqiusmani", "eng-abdullahyusufal"],
    ]

    /// Words every sentence has, in Urdu and English.
    static let meaningStopwords: Set<String> = Set([
        "اور", "ہیں", "تھا", "تھے", "تھی", "جس", "بھی", "کیا", "گیا", "ہوں", "ہوا", "ایک", "لیے", "لئے",
        "والا", "والے", "والی", "نہیں", "پھر", "اپنے", "اپنی", "اپنا", "کوئی", "کچھ", "ساتھ", "بعد", "پہلے",
        "طرح", "جائے", "جاتا", "جاتی", "رہا", "رہی", "رہے", "دیا", "لیا", "کرتے", "کرتا", "کرنے", "ہوتا",
        "ہوتی", "ہوتے", "سکتا", "ایسا", "ایسے", "یعنی", "بلکہ", "لیکن", "اگر", "مگر", "کیونکہ", "وہاں",
        "یہاں", "جن", "جنہوں", "انہوں", "ان کے", "کرو", "کرے", "کریں", "ہوگا", "ہوگی", "ہونے", "دیتا",
        "the", "and", "that", "they", "them", "their", "those", "these", "this", "with", "who", "which",
        "will", "have", "has", "had", "not", "but", "are", "was", "were", "from", "him", "his", "her",
        "there", "what", "been", "upon", "unto", "shall", "then", "your", "you", "when", "all", "one",
        "any", "its", "our", "indeed", "verily", "surely", "for", "may", "did", "does", "into", "over",
    ].flatMap { TextNormalizer.tokens($0) })

    static let translationEdition: [SongLanguage: String] = [
        .english: "eng-muftitaqiusmani",
        .urdu: "urd-muhammadtaqiusm",
        .hindi: "hin-maulanaazizulha",
        .punjabi: "pan-drmuhamadhabibb",
        .spanish: "spa-islamicfoundati",
        .persian: "fas-hussainansarian",
        .turkish: "tur-diyanetisleri",
        .french: "fra-muhammadhamidul",
        .russian: "rus-elmirkuliev",
        .indonesian: "ind-indonesianislam",
        .portuguese: "por-samirelhayek",
        .korean: "kor-hamidchoi",
        .japanese: "jpn-ryoichimita",
        .uzbek: "uzb-muhammadsodikmu",
    ]

    // MARK: - Loading

    /// "surah|ayah|text" lines, by surah.
    private func load(_ file: String) -> [Int: [String]]? {
        if let cached = texts[file] { return cached }
        guard let url = Bundle.main.url(forResource: file, withExtension: "txt"),
              let raw = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        var bySurah: [Int: [String]] = [:]
        for line in raw.split(separator: "\n", omittingEmptySubsequences: true) {
            let parts = line.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3, let surah = Int(parts[0]) else { continue }
            bySurah[surah, default: []].append(String(parts[2]))
        }
        texts[file] = bySurah
        return bySurah
    }

    /// One surah of an edition of the open Quran API (fawazahmed0/quran-api on jsDelivr),
    /// kept on the phone after the first time.
    private func edition(_ edition: String, surah: Int) async -> [String]? {
        let key = "\(edition)/\(surah)"
        if let lines = fetched[key] { return lines }
        // Kept only once it reads as the surah: an error page, or a reply cut short, would
        // otherwise stay in the cache for good.
        func verses(_ data: Data?) -> [String]? {
            struct Chapter: Decodable { struct Verse: Decodable { let verse: Int; let text: String }; let chapter: [Verse] }
            guard let data, let chapter = try? JSONDecoder().decode(Chapter.self, from: data), !chapter.chapter.isEmpty else { return nil }
            return chapter.chapter.sorted { $0.verse < $1.verse }.map { Self.plain($0.text) }
        }
        let file = Self.cacheFolder?.appendingPathComponent("\(edition)-\(surah).json")
        var got = verses(file.flatMap { try? Data(contentsOf: $0) })
        if got == nil {
            for suffix in [".min.json", ".json"] {
                guard let url = URL(string: "https://cdn.jsdelivr.net/gh/fawazahmed0/quran-api@1/editions/\(key)\(suffix)") else { continue }
                if let reply = try? await URLSession.shared.data(from: url),
                   (reply.1 as? HTTPURLResponse)?.statusCode == 200, let read = verses(reply.0) {
                    got = read
                    if let file { try? reply.0.write(to: file, options: .atomic) }
                    break
                }
            }
        }
        guard let lines = got else {
            print("[Undersong] quran: \(edition) for surah \(surah) not available")
            return nil
        }
        fetched[key] = lines
        return lines
    }

    /// Some editions carry markup (<b>, <sup>) or footnote numbers in brackets: plain text only.
    static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let cacheFolder: URL? = {
        guard let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let folder = base.appendingPathComponent("Quran", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()
}
