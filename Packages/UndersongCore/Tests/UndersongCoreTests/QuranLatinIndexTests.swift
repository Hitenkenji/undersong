import XCTest
@testable import UndersongCore

final class QuranLatinIndexTests: XCTestCase {
    func testSpellingsFoldAlike() {
        XCTAssertEqual(QuranLatinIndex.foldLetters("Dhaalikal-kitaabu"), QuranLatinIndex.foldLetters("zalikal kitabu"))
        XCTAssertEqual(QuranLatinIndex.foldLetters("wa'ulaa'ika humul-muflihoon"), QuranLatinIndex.foldLetters("wa ulaika humul muflihun"))
        XCTAssertEqual(QuranLatinIndex.foldLetters("Rabbil-'aalameen"), QuranLatinIndex.foldLetters("rabil alamin"))
    }

    /// Capiche's bundled Quran, read in Latin letters, against captions of talks.
    static let index: QuranLatinIndex? = {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Capiche/Resources/Quran/quran-uthmani.txt")
        guard let raw = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        var entries: [QuranLatinIndex.Entry] = []
        for line in raw.split(separator: "\n") {
            let parts = line.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3, let surah = Int(parts[0]), let ayah = Int(parts[1]) else { continue }
            entries.append(.init(surah: surah, ayah: ayah, latin: QuranTransliteration.latin(String(parts[2]), surah: surah, ayah: ayah)))
        }
        return QuranLatinIndex(entries)
    }()

    func testQuotesInATalksCaptionsAreFound() throws {
        guard let index = Self.index else { throw XCTSkip("Capiche's Quran text isn't next to the package") }
        let quotes: [(String, Int, [Int])] = [
            ("Allah says in the Quran, wa ma khalaqtul jinna wal insa illa liyabudun", 51, [56]),
            ("la yukallifullahu nafsan illa wusaha", 2, [286]),
            ("Ulaika allazina hadahumullahu wa ulaika hum ulul albab", 39, [18]),
            ("Allah says inna maal usri yusra, so be patient", 94, [5, 6]),
        ]
        for (caption, surah, ayahs) in quotes {
            let hit = index.match(caption)
            XCTAssertEqual(hit?.surah, surah, caption)
            XCTAssertTrue(hit.map { ayahs.contains($0.ayah) } == true, "\(caption): \(String(describing: hit))")
        }
    }

    func testEnglishAndEverydayPhrasesAreNotQuotes() throws {
        guard let index = Self.index else { throw XCTSkip("Capiche's Quran text isn't next to the package") }
        for caption in [
            "and they would ignore it and make a mockery of it and would not listen",
            "when you come to Friday sermons or whenever there are lectures by scholars",
            "the people who were in the masjid at that time were talking among themselves",
            "Allah Taala has said that the Prophet sallallahu alaihi wasallam",
            "Jazakallah khair for watching till the end of this bayan, may Allah accept",
            "subhanallah alhamdulillah allahu akbar",
            "Assalamu alaikum wa rahmatullahi wa barakatuh",
            "la ilaha illallah muhammadur rasulullah",
            "inna lillahi wa inna ilayhi rajiun",
        ] {
            XCTAssertNil(index.match(caption), caption)
        }
    }
}
