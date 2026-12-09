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
            // A short ayah, said whole.
            ("say qul huwallahu ahad", 112, [1]),
            ("qul huwallahu ahad", 112, [1]),
            // Said as it came in a talk's captions, word by word: before "albab" came, it
            // was taken for 24:4, which ends "wa ulaika humul fasiqun".
            ("Then what does the Quran say next Ulaika hadahumullah wa ulaika hum ulul", 39, [18]),
            ("Then what does the Quran say next: \" Ulaika Ulaika hadahumullah wa ulaika hum ulul", 39, [18]),
            // One surah's refrain: its first.
            ("fabi ayyi ala i rabbikuma tukazziban", 55, [13]),
            ("rabbana atina fid dunya hasanah, that's the dua we all make", 2, [201]),
        ]
        for (caption, surah, ayahs) in quotes {
            let hit = index.match(caption)
            XCTAssertEqual(hit?.surah, surah, caption)
            XCTAssertTrue(hit.map { ayahs.contains($0.ayah) } == true, "\(caption): \(String(describing: hit))")
        }
    }

    func testTheQuotesWordsAreKnown() throws {
        guard let index = Self.index else { throw XCTSkip("Capiche's Quran text isn't next to the package") }
        let caption = "Then the Quran says ulaika allazina hadahumullahu wa ulaika hum ulul albab, those are the wise"
        let hit = try XCTUnwrap(index.match(caption))
        XCTAssertEqual(QuranLatinIndex.replacing(hit.words, in: caption, with: "(Quran 39:18)"),
                       "Then the Quran says (Quran 39:18), those are the wise")
    }

    func testTheQuoteMarksAroundAQuoteGoWithIt() {
        XCTAssertEqual(QuranLatinIndex.replacing(7...9, in: "Then what does the Quran say next: \" Ulaika hadahumullah wa", with: "(Quran 39:18)"),
                       "Then what does the Quran say next: (Quran 39:18)")
        XCTAssertEqual(QuranLatinIndex.replacing(2...4, in: "He said “ulaika hum ulul”, those are the wise", with: "(Quran 39:18)"),
                       "He said (Quran 39:18), those are the wise")
        XCTAssertEqual(QuranLatinIndex.replacing(0...0, in: "albab,\" these are the ones", with: ""), ",\" these are the ones")
        XCTAssertEqual(QuranLatinIndex.replacing(1...2, in: "say ulaika hum", with: "(Quran 39:18)"), "say (Quran 39:18)")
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
            "wa alaikum assalam wa rahmatullahi wa barakatuhu dear brothers and sisters",
            // Part of a short ayah is too little to go on.
            "rabbi zidni ilma",
            // Urdu in English letters shares many words with Arabic.
            "Allah Taala ne insaan ko ashraful makhluqat banaya hai",
            "Allah ke rasool ne farmaya ke tum mein behtareen woh hai jo Quran seekhe aur sikhaye",
            "qayamat ke din har insaan se uske amal ke bare mein poocha jayega",
            "agar tum ne Allah ki rahmat ko pehchana to kamyab ho jaoge",
            "la ilaha illallah muhammadur rasulullah",
            "inna lillahi wa inna ilayhi rajiun",
            "alhamdulillahi rabbil alamin",
            // A phrase many ayahs share: which one is quoted can't be told.
            "wa ulaika hum ul", "wa ulaika humul muflihun", "inna Allaha ala kulli shayin qadir",
        ] {
            XCTAssertNil(index.match(caption), caption)
        }
    }
}
