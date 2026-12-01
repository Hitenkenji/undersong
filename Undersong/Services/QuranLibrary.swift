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

    /// The bundled text this font is made for.
    var textFile: String {
        switch self {
        case .kfgqpcHafs, .amiriQuran, .scheherazade: "quran-uthmani"
        case .pdmsSaleem: "quran-indopak"
        case .kfgqpcNastaleeq: "quran-nastaleeq"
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
            let own = String(String.UnicodeScalarView(text.unicodeScalars.map {
                switch $0.value {
                case 0x08F2: Unicode.Scalar(0x0656)!
                case 0x08F0: Unicode.Scalar(0x0657)!
                case 0x08F1: Unicode.Scalar(0x065E)!
                default: $0
                }
            }))
            return own + " \u{06DD}" + Self.arabicDigits(ayah)
        default:
            return text + " \u{06DD}" + Self.arabicDigits(ayah)
        }
    }

    static func arabicDigits(_ n: Int) -> String {
        String(String(n).compactMap { $0.wholeNumberValue.map { Character(Unicode.Scalar(0x0660 + UInt32($0))!) } })
    }
}

/// The Quran's text (bundled with Capiche), and its translations and transliteration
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
    nonisolated static var isAvailable: Bool { Bundle.main.url(forResource: "quran-match", withExtension: "txt") != nil }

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

    /// The surah in Latin letters, as it's recited.
    func transliteration(surah: Int) async -> [String]? {
        await edition("ara-quran-la", surah: surah)
    }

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
        let file = Self.cacheFolder?.appendingPathComponent("\(edition)-\(surah).json")
        var data = file.flatMap { try? Data(contentsOf: $0) }
        if data == nil {
            for suffix in [".min.json", ".json"] {
                guard let url = URL(string: "https://cdn.jsdelivr.net/gh/fawazahmed0/quran-api@1/editions/\(key)\(suffix)") else { continue }
                if let (body, response) = try? await URLSession.shared.data(from: url),
                   (response as? HTTPURLResponse)?.statusCode == 200 {
                    data = body
                    if let file { try? body.write(to: file, options: .atomic) }
                    break
                }
            }
        }
        struct Chapter: Decodable { struct Verse: Decodable { let verse: Int; let text: String }; let chapter: [Verse] }
        guard let data, let chapter = try? JSONDecoder().decode(Chapter.self, from: data) else {
            print("[Undersong] quran: \(edition) for surah \(surah) not available")
            return nil
        }
        let lines = chapter.chapter.sorted { $0.verse < $1.verse }.map { Self.plain($0.text) }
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
