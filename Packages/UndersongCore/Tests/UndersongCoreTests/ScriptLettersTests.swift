import XCTest
@testable import UndersongCore

final class ScriptLettersTests: XCTestCase {
    func testUrduGetsItsOwnLetterForms() {
        XCTAssertEqual(ScriptLetters.standard("كيا يه ٹھيك ہے", for: .urdu), "کیا یہ ٹھیک ہے")
        // Already standard: unchanged, do-chashmi he (ھ) included.
        XCTAssertEqual(ScriptLetters.standard("مجھے یہ کتاب چاہیے", for: .urdu), "مجھے یہ کتاب چاہیے")
    }

    func testFarsiKeepsItsHe() {
        XCTAssertEqual(ScriptLetters.standard("كتاب خوبي است و اين خانه", for: .persian), "کتاب خوبی است و این خانه")
    }

    func testArabicAndOtherLanguagesAreLeftAlone() {
        XCTAssertEqual(ScriptLetters.standard("في كتاب الله", for: .arabic), "في كتاب الله")
        XCTAssertEqual(ScriptLetters.standard("hello كيا", for: .english), "hello كيا")
        XCTAssertEqual(ScriptLetters.standard("كيا", for: nil), "كيا")
    }

    func testBeforeTheLanguageSettlesALineKeepsItsOwnLetters() {
        // An Arabic podcast taken for Urdu at first: its first line stays in Arabic's letters.
        let arabic = "كيف حالك يا صديقي. هذه حلقة جديدة"
        XCTAssertNil(ScriptLetters.language(for: arabic, said: .urdu, settled: false))
        XCTAssertEqual(CaptionPunctuation.native(ScriptLetters.standard(arabic, for: nil), language: nil), arabic)
        // A Farsi one: Farsi's forms, ه kept, and no Urdu full stop.
        let farsi = "سلام به همه. امروز درباره این کتاب صحبت می کنیم."
        XCTAssertEqual(ScriptLetters.language(for: farsi, said: .urdu, settled: false), .persian)
        let written = CaptionPunctuation.native(ScriptLetters.standard(farsi, for: .persian), language: .persian)
        XCTAssertFalse(written.contains("ہ") || written.contains("۔"))
        // Urdu with a letter only Urdu uses: Urdu's forms at once.
        XCTAssertEqual(ScriptLetters.language(for: "يه بات ٹھيك ہے", said: .urdu, settled: false), .urdu)
        // Once settled, the language set.
        XCTAssertEqual(ScriptLetters.language(for: arabic, said: .urdu, settled: true), .urdu)
        XCTAssertEqual(ScriptLetters.language(for: "hello", said: .spanish, settled: false), .spanish)
    }

    func testTatweelIsDropped() {
        XCTAssertEqual(ScriptLetters.standard("بـــات", for: .urdu), "بات")
    }
}
