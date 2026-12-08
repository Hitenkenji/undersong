import XCTest
@testable import UndersongCore

final class TranslationCheckTests: XCTestCase {
    func testUrduInEnglishLettersIsCaught() {
        XCTAssertEqual(TranslationCheck.problem(meaning: "Unke liye sirf chaar ya paanch naare", source: "Only four or five slogans for them",
                                                target: .urdu, hadContext: false), .romanised)
        XCTAssertNil(TranslationCheck.problem(meaning: "ان کے لیے صرف چار یا پانچ نعرے", source: "Only four or five slogans for them",
                                              target: .urdu, hadContext: false))
        XCTAssertNil(TranslationCheck.problem(meaning: "Solo cuatro o cinco lemas", source: "Only four or five slogans",
                                              target: .spanish, hadContext: false))
        // A name alone is the same in any letters.
        XCTAssertNil(TranslationCheck.problem(meaning: "Jannah", source: "Jannah", target: .urdu, hadContext: false))
    }

    func testAParagraphForOneLineIsCaughtOnlyWithContext() {
        let paragraph = String(repeating: "یہ ایک لمبا جملہ ہے جو پچھلی سطروں کا ترجمہ بھی کرتا ہے۔ ", count: 4)
        XCTAssertEqual(TranslationCheck.problem(meaning: paragraph, source: "He said yes", target: .urdu, hadContext: true), .overlong)
        XCTAssertNil(TranslationCheck.problem(meaning: paragraph, source: "He said yes", target: .urdu, hadContext: false))
        XCTAssertNil(TranslationCheck.problem(meaning: "اس نے ہاں کہا", source: "He said yes", target: .urdu, hadContext: true))
    }

    func testKnownWordsAreWrittenInTheTargetsLetters() {
        XCTAssertEqual(TranslationCheck.inTargetLetters("dil mera", target: .urdu), "دل میرا")
        XCTAssertEqual(TranslationCheck.inTargetLetters("dil mera", target: .hindi), "दिल मेरा")
        XCTAssertNil(TranslationCheck.inTargetLetters("Thursday afternoon traffic reports", target: .urdu))
        XCTAssertNil(TranslationCheck.inTargetLetters("dil mera", target: .arabic))
    }
}
