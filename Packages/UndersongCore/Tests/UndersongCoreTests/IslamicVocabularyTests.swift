import XCTest
@testable import UndersongCore

final class IslamicVocabularyTests: XCTestCase {
    func testATalkOnTheDeenIsNoticedInEachScript() {
        XCTAssertTrue(IslamicVocabulary.isReligious("نبی کریم نے فرمایا کہ ماں کا حق"))
        XCTAssertTrue(IslamicVocabulary.isReligious("अल्लाह ने फ़रमाया"))
        XCTAssertTrue(IslamicVocabulary.isReligious("The Prophet said that a mother's right comes first"))
        XCTAssertTrue(IslamicVocabulary.isReligious("قال رسول الله"))
    }

    func testEverydayTalkIsNot() {
        XCTAssertFalse(IslamicVocabulary.isReligious("آج موسم بہت اچھا ہے"))
        XCTAssertFalse(IslamicVocabulary.isReligious("Add the onions and cook for five minutes"))
    }

    func testThePromptIsInTheSpokenLanguagesScript() {
        let urdu = IslamicVocabulary.prompt(for: .urdu) ?? ""
        XCTAssertEqual(Script.detect(in: urdu), Script.detect(in: "نبی کریم نے فرمایا"))
        XCTAssertEqual(Script.detect(in: IslamicVocabulary.prompt(for: .hindi) ?? ""), .devanagari)
        XCTAssertNotNil(IslamicVocabulary.prompt(for: .english))
        XCTAssertNil(IslamicVocabulary.prompt(for: .korean))
    }
}
