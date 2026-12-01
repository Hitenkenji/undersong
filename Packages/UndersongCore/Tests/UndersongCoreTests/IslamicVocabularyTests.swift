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

    func testAClipBoundaryInsideAnHonorificIsSeen() {
        XCTAssertTrue(IslamicVocabulary.cutsPhrase("ایک عورت نبی صلی", "اللہ علیہ وسلم کے سامنے آئی"))
        XCTAssertTrue(IslamicVocabulary.cutsPhrase("حضرت ابوبکر رضی اللہ", "عنہ نے فرمایا"))
        XCTAssertFalse(IslamicVocabulary.cutsPhrase("نبی صلی اللہ علیہ وسلم نے فرمایا", "کہ نماز پڑھو"))
        XCTAssertFalse(IslamicVocabulary.cutsPhrase("آج ہم بات کریں گے", "صبر کے بارے میں"))
    }

    func testAClipStartingWithAnHonorificsEndContinuesTheLastOne() {
        XCTAssertTrue(IslamicVocabulary.continuesHonorific("اللہ علیہ وسلم نے اقرار کیا کہ میں اس گناہ کی مرتکب ہوئی"))
        XCTAssertTrue(IslamicVocabulary.continuesHonorific("علیہ السلام نے حد کا جاری کرنا مؤخر فرمایا"))
        XCTAssertFalse(IslamicVocabulary.continuesHonorific("اللہ تعالیٰ فرماتے ہیں"))
        XCTAssertFalse(IslamicVocabulary.continuesHonorific("السلام علیکم"))
    }

    func testTheBasmalaIsWrittenAsSaid() {
        let r = ArabicScriptRomanizer.romanize("بسم اللہ الرحمن الرحیم", language: .urdu, style: .casual)
        XCTAssertEqual(r.text, "Bismillahir Rahmanir Raheem")
    }
}
