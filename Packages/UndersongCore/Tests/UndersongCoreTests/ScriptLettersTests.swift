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

    func testTatweelIsDropped() {
        XCTAssertEqual(ScriptLetters.standard("بـــات", for: .urdu), "بات")
    }
}
