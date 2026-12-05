import XCTest
@testable import UndersongCore

final class SurahNamesTests: XCTestCase {
    func testLatinTitles() {
        let titles: [(String, [Int])] = [
            ("Surah Al-Mulk | Mishary Rashid | Surat No 67", [67]),
            ("Surah Mulk with Urdu Translation", [67]),
            ("Tafseer Surah Al-Asr | Mufti Taqi Usmani", [103]),
            ("Surah Yaseen (Yasin) Full", [36]),
            ("Surah Ya-Sin", [36]),
            ("Surah Ar-Rahmān", [55]),
            ("Surah-e-Rahman", [55]),
            ("Surat ul Mulk", [67]),
            ("Surah Rahman, Surah Waqiah, Surah Mulk", [55, 56, 67]),
            ("SURAH AL KAHF FULL", [18]),
            ("Surah Al-A'la", [87]),
            ("Surah Aal-i-Imraan", [3]),
            ("Surah Ad-Dhuhaa", [93]),
            ("Surah Almulk", [67]),
            ("Surah Bani Israil", [17]),
            ("Surah Ha Mim Sajdah", [41]),
            ("Beautiful recitation of Surah 2 Ayat 255", [2]),
            ("Surah Ta-Ha", [20]),
            ("Surah Muzzammil", [73]),
            ("Surah Kausar", [108]),
            ("Surah Al-Kawthar", [108]),
            ("Surah Muddassir", [74]),
            ("Surah Bayyinah", [98]),
            ("Surah Fatihah", [1]),
        ]
        for (title, surahs) in titles { XCTAssertEqual(SurahNames.named(in: title), surahs, title) }
    }

    func testARecognisedRecitationsTitleNeedsNoWordSurah() {
        XCTAssertEqual(SurahNames.namedInRecitation("Al-Mulk"), [67])
        XCTAssertEqual(SurahNames.namedInRecitation("Al-Balad, Ash-Shams, Al-Lail, Ad-Duha, Ash-Sharh, and At-Tin"), [90, 91, 92, 93, 94, 95])
        XCTAssertEqual(SurahNames.namedInRecitation("Surah Yaseen | Mishary Alafasy"), [36])
        XCTAssertEqual(SurahNames.namedInRecitation("Mishary Alafasy"), [])
        // Shazam's French spellings, and a part number.
        XCTAssertEqual(SurahNames.namedInRecitation("Yassine, pt. 2"), [36])
        XCTAssertEqual(SurahNames.named(in: "Sourate Ar-Rahmane"), [55])
    }

    func testOnlyANameAfterTheWordSurah() {
        XCTAssertEqual(SurahNames.named(in: "Muhammad Ali's last fight"), [], "a name alone isn't a surah")
        XCTAssertEqual(SurahNames.named(in: "Surah by Qari Abdul Basit"), [])
        XCTAssertEqual(SurahNames.named(in: "Surah No 200"), [])
    }

    func testArabicAndUrduTitles() {
        XCTAssertEqual(SurahNames.named(in: "سورة الملك كاملة"), [67])
        XCTAssertEqual(SurahNames.named(in: "سورہ ملک اردو ترجمہ کے ساتھ"), [67])
        XCTAssertEqual(SurahNames.named(in: "سورۃ الرحمٰن"), [55])
        XCTAssertEqual(SurahNames.named(in: "سورہ یٰسین شریف"), [36])
        XCTAssertEqual(SurahNames.named(in: "تلاوة سورة آل عمران"), [3])
        XCTAssertEqual(SurahNames.named(in: "سورة ص"), [38])
        XCTAssertEqual(SurahNames.named(in: "سورة حم السجدة"), [41])
        XCTAssertEqual(SurahNames.named(in: "سورة المؤمنون"), [23])
        XCTAssertEqual(SurahNames.named(in: "سورہ مومنون"), [23])
        XCTAssertEqual(SurahNames.named(in: "سورج نکلا"), [], "the sun isn't a surah")
        XCTAssertEqual(SurahNames.named(in: "Surah Mulk | سورة الملك"), [67])
    }

    func testEveryNameIsFound() {
        for (surah, names) in SurahNames.latinNames {
            for name in names { XCTAssertEqual(SurahNames.named(in: "Surah " + name), [surah], name) }
        }
        for (surah, names) in SurahNames.arabicNames {
            for name in names { XCTAssertEqual(SurahNames.named(in: "سورة " + name), [surah], name) }
        }
        XCTAssertEqual(Set(SurahNames.latinNames.keys), Set(1...114))
        XCTAssertEqual(Set(SurahNames.arabicNames.keys), Set(1...114))
    }
}
