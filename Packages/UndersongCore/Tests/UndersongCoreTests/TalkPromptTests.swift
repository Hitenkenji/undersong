import XCTest
@testable import UndersongCore

final class TalkPromptTests: XCTestCase {
    func testNothingSaidAndNoVocabularyIsNoPrompt() {
        XCTAssertNil(TalkPrompt.make(vocabulary: nil, said: []))
        XCTAssertNil(TalkPrompt.make(vocabulary: "", said: ["  "]))
    }

    func testTheLastLinesAreTheWholePromptWhenShort() {
        XCTAssertEqual(TalkPrompt.make(vocabulary: nil, said: ["Merhaba,\nnasılsın?", "İyiyim, sen?"]),
                       "Merhaba, nasılsın? İyiyim, sen?")
    }

    func testALongLineKeepsItsEndFromAWord() {
        let line = (1...60).map { "word\($0)" }.joined(separator: " ")
        let prompt = TalkPrompt.make(vocabulary: nil, said: [line])!
        XCTAssertLessThanOrEqual(prompt.utf16.count, TalkPrompt.saidLimit)
        XCTAssertTrue(prompt.hasSuffix("word60"))
        XCTAssertTrue(prompt.hasPrefix("word"), prompt)
        XCTAssertTrue(line.contains(" " + prompt))
    }

    func testTheVocabularyMakesRoomForWhatWasSaid() throws {
        let vocabulary = try XCTUnwrap(IslamicVocabulary.prompt(for: .urdu))
        let said = String(repeating: "یہ بات سنو ", count: 20)
        let prompt = try XCTUnwrap(TalkPrompt.make(vocabulary: vocabulary, said: [said]))
        XCTAssertLessThanOrEqual(prompt.utf16.count, TalkPrompt.limit)
        XCTAssertTrue(prompt.hasPrefix("اللہ تعالیٰ"))
        XCTAssertTrue(prompt.hasSuffix("یہ بات سنو"))
        // The vocabulary ends with a whole phrase, not a comma or half a word.
        XCTAssertFalse(prompt.contains("، یہ"))
        XCTAssertLessThan(prompt.utf16.count, vocabulary.utf16.count + said.utf16.count)
    }

    func testTheVocabularyEndsAtAWholeItem() {
        XCTAssertEqual(TalkPrompt.head("Allah, the Quran, hadith, salah", atMost: 20), "Allah, the Quran")
        XCTAssertEqual(TalkPrompt.head("الله، القرآن، الحديث", atMost: 12), "الله، القرآن")
        XCTAssertEqual(TalkPrompt.head("Allah, the Quran", atMost: 3), "")
        XCTAssertEqual(TalkPrompt.head("Allah, the Quran", atMost: 100), "Allah, the Quran")
    }

    func testTheVocabularyAloneWhenNothingWasSaidYet() {
        let vocabulary = IslamicVocabulary.prompt(for: .english)!
        XCTAssertEqual(TalkPrompt.make(vocabulary: vocabulary, said: []), vocabulary)
    }
}
