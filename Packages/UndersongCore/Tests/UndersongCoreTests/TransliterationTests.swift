import XCTest
@testable import UndersongCore

final class TransliterationTests: XCTestCase {
    func hi(_ s: String, _ style: RomanizationStyle = .casual) -> String {
        Transliterator.romanize(s, language: .hindi, style: style).text
    }

    func testHindiSchwaDeletion() {
        XCTAssertEqual(hi("दिल"), "dil")
        XCTAssertEqual(hi("मोहब्बत"), "mohabbat")
        XCTAssertEqual(hi("ज़िंदगी"), "zindagi")
        XCTAssertEqual(hi("समझना"), "samajhna")
        XCTAssertEqual(hi("धड़कन"), "dhadkan")
        XCTAssertEqual(hi("तुम ही हो"), "tum hi ho")
        XCTAssertEqual(hi("प्यार"), "pyar")
    }

    func testHindiScholarly() {
        XCTAssertEqual(hi("ज़िंदगी", .scholarly), "ziṃdagī")
        XCTAssertEqual(hi("मोहब्बत", .scholarly), "mohabbat")
        XCTAssertEqual(hi("शाम", .scholarly), "śām")
    }

    func testUrduLexicon() {
        let r = Transliterator.romanize("دل میں تیری محبت ہے", language: .urdu)
        XCTAssertEqual(r.text, "dil main teri mohabbat hai")
        XCTAssertEqual(r.certainty, 1)
    }

    func testUrduVariantLettersStillHitLexicon() {
        // Arabic yeh/kaf/heh instead of Urdu forms, as many lyric sites type them.
        XCTAssertEqual(Transliterator.romanize("زندگي", language: .urdu).text, "zindagi")
        XCTAssertEqual(Transliterator.romanize("كيا", language: .urdu).text, "kya")
    }

    func testFarsiEncliticOnKnownStem() {
        XCTAssertEqual(Transliterator.romanize("چشمم", language: .persian).text, "cheshmam")
    }

    func testArabicArticleAndLexicon() {
        XCTAssertEqual(Transliterator.romanize("يا حبيبي", language: .arabic).text, "ya habibi")
        XCTAssertEqual(Transliterator.romanize("القمر", language: .arabic).text, "al-qamar")
    }

    func testUnknownWordIsGuessedWithLowerCertainty() {
        let r = Transliterator.romanize("درد کتاب", language: .urdu)
        XCTAssertLessThan(r.certainty, 1)
        XCTAssertTrue(r.text.hasPrefix("dard "))
    }

    func testHarakatAreUsedWhenPresent() {
        XCTAssertEqual(Transliterator.romanize("كَتَبَ", language: .arabic).text, "kataba")
    }

    func testScriptDetection() {
        XCTAssertEqual(Script.detect(in: "میں تیرے بغیر نہیں رہ سکتا"), .nastaliq)
        XCTAssertEqual(Script.detect(in: "من بی تو می‌میرم"), .persian)
        XCTAssertEqual(Script.detect(in: "حبيبي يا نور العين"), .arabic)
        XCTAssertEqual(Script.detect(in: "तुम ही हो"), .devanagari)
        XCTAssertEqual(Script.detect(in: "Despacito"), .latin)
    }

    func testSpanishPassesThrough() {
        XCTAssertEqual(Transliterator.romanize("Despacito, quiero respirar tu cuello", language: .spanish).text,
                       "Despacito, quiero respirar tu cuello")
    }
}
