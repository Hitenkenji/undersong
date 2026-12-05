import XCTest
@testable import UndersongCore

final class NewLanguageTests: XCTestCase {
    func testScriptsAreDetected() {
        XCTAssertEqual(Script.detect(in: "Я люблю тебя"), .cyrillic)
        XCTAssertEqual(Script.detect(in: "我爱你"), .han)
        XCTAssertEqual(Script.detect(in: "君が好きだ"), .japanese)
        XCTAssertEqual(Script.detect(in: "Aku cinta kamu"), .latin)
    }

    func testRussianInEnglishLetters() {
        XCTAssertEqual(CyrillicRomanizer.romanize("Я люблю тебя"), "Ya lyublyu tebya")
        XCTAssertEqual(CyrillicRomanizer.romanize("ещё"), "yeshchyo")
    }

    func testUzbekCyrillicUsesItsLatinAlphabet() {
        XCTAssertEqual(CyrillicRomanizer.romanize("қўшиқ", uzbek: true), "qo'shiq")
    }

    func testChineseAndJapaneseAreSplitIntoCharacters() {
        XCTAssertEqual(TextNormalizer.tokens("我爱你"), ["我", "爱", "你"])
        XCTAssertEqual(TextNormalizer.tokens("love 君"), ["love", "君"])
    }

    #if canImport(Darwin)
    func testPinyinAndRomaji() {
        XCTAssertEqual(Transliterator.romanize("我爱你", language: .chinese).text.lowercased(), "wo ai ni")
        XCTAssertFalse(Transliterator.romanize("君が好きだ", language: .japanese).text.isEmpty)
    }
    #endif
}
