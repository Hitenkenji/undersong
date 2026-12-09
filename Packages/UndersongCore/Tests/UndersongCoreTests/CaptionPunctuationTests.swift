import XCTest
@testable import UndersongCore

final class CaptionPunctuationTests: XCTestCase {
    func testUrduGetsItsOwnMarks() {
        XCTAssertEqual(CaptionPunctuation.native("آپ نے کیا کہا? میں نے سنا, پھر چلا گیا."),
                       "آپ نے کیا کہا؟ میں نے سنا، پھر چلا گیا۔")
        // A short line with no letter only Urdu has: the language says it's Urdu.
        XCTAssertEqual(CaptionPunctuation.native("کیا بات.", language: .urdu), "کیا بات۔")
    }

    func testArabicKeepsItsFullStop() {
        XCTAssertEqual(CaptionPunctuation.native("قال رسول الله, ما هذا?"), "قال رسول الله، ما هذا؟")
        XCTAssertEqual(CaptionPunctuation.native("قال رسول الله."), "قال رسول الله.")
    }

    func testHindiEndsWithADanda() {
        XCTAssertEqual(CaptionPunctuation.native("उन्होंने कहा कि यह सच है."), "उन्होंने कहा कि यह सच है।")
        XCTAssertEqual(CaptionPunctuation.native("क्या यह सच है?"), "क्या यह सच है?")
    }

    func testNumbersLinksAndEllipsesStay() {
        XCTAssertEqual(CaptionPunctuation.native("یہ 3.5 فیصد ہے اور 1,000 لوگ تھے"), "یہ 3.5 فیصد ہے اور 1,000 لوگ تھے")
        XCTAssertEqual(CaptionPunctuation.native("ویب سائٹ youtube.com پر ہے"), "ویب سائٹ youtube.com پر ہے")
        XCTAssertEqual(CaptionPunctuation.native("پھر وہ..."), "پھر وہ…")
        XCTAssertEqual(CaptionPunctuation.native("یہ سن 2020."), "یہ سن 2020۔")
    }

    func testNoSpaceBeforeAMark() {
        XCTAssertEqual(CaptionPunctuation.native("یہ بات ہے , وہ بات ہے ?"), "یہ بات ہے، وہ بات ہے؟")
    }

    func testOtherScriptsAreLeftAlone() {
        XCTAssertEqual(CaptionPunctuation.native("He said, what is this?"), "He said, what is this?")
    }

    func testRomanizedLinesEndWithAFullStop() {
        let hindi = Transliterator.romanize("यह सच है।", language: .hindi, style: .casual).text
        XCTAssertFalse(hindi.contains("।"))
        XCTAssertTrue(hindi.hasSuffix("."))
        let urdu = Transliterator.romanize("یہ سچ ہے۔", language: .urdu, style: .casual).text
        XCTAssertFalse(urdu.contains("۔"))
        XCTAssertTrue(urdu.hasSuffix("."))
    }

    func testChineseAndJapaneseLoseTheSpacesBetweenCharacters() {
        XCTAssertEqual(CJKSpacing.closed("我 们 今 天 去 了 学 校 。"), "我们今天去了学校。")
        XCTAssertEqual(CJKSpacing.closed("さ く ら も も こ の 本"), "さくらももこの本")
        // A word in other letters keeps its spaces; Korean keeps its own.
        XCTAssertEqual(CJKSpacing.closed("我 用 iPhone 很 好"), "我用 iPhone 很好")
        XCTAssertEqual(CJKSpacing.closed("오늘 날씨가 좋아요"), "오늘 날씨가 좋아요")
        XCTAssertEqual(CJKSpacing.joined("我们今天", "去了学校"), "我们今天去了学校")
        XCTAssertEqual(CJKSpacing.joined("I went", "home"), "I went home")
    }
}
