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

    func testAnEnglishLineWithAClauseInOtherLetters() {
        XCTAssertEqual(Script.other(in: "Did you have anything to do with it? इसमें हाथ तो नहीं था?"), .devanagari)
        XCTAssertNil(Script.other(in: "Did you have anything to do with it?"))
        // A word or two isn't a clause.
        XCTAssertNil(Script.other(in: "He said shukriya, شکریہ and left"))
        XCTAssertNil(Script.other(in: "Ça va très bien, merci beaucoup"))
    }

    func testUzbekTaggedAsTurkishIsKnown() {
        XCTAssertTrue(SongLanguage.looksUzbek("Nima, nima oqarib ketibdi?"))
        XCTAssertTrue(SongLanguage.looksUzbek("Mana ikkita musorga"))
        XCTAssertTrue(SongLanguage.looksUzbek("Farrux, kechir meni iltimos"))
        XCTAssertTrue(SongLanguage.looksUzbek("Bu yerda hech narsa yoʻq ekan"))
        // Turkish, and Uzbek written out as Turkish.
        XCTAssertFalse(SongLanguage.looksUzbek("Ama benim gözümde öyle bir şey yok"))
        XCTAssertFalse(SongLanguage.looksUzbek("Bu ne demek acaba"))
        XCTAssertFalse(SongLanguage.looksUzbek("Bugün hava çok güzel"))
    }
}
