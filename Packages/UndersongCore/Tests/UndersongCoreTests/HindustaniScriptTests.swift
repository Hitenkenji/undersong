import XCTest
@testable import UndersongCore

final class HindustaniScriptTests: XCTestCase {
    func testUrduSpeechNamedHindiIsWrittenInUrdu() {
        // A new phone lists Urdu, then Hindi.
        XCTAssertEqual(SongLanguage.written(.hindi, for: [.urdu, .hindi]), .urdu)
        XCTAssertEqual(SongLanguage.written(.urdu, for: [.urdu, .hindi]), .urdu)
        XCTAssertEqual(SongLanguage.written(.hindi, for: [.urdu]), .urdu)
    }

    func testAHindiReaderGetsHindi() {
        XCTAssertEqual(SongLanguage.written(.urdu, for: [.hindi, .urdu]), .hindi)
        XCTAssertEqual(SongLanguage.written(.urdu, for: [.english, .hindi]), .hindi)
    }

    func testOtherLanguagesAreLeftAlone() {
        XCTAssertEqual(SongLanguage.written(.turkish, for: [.urdu, .hindi]), .turkish)
        XCTAssertEqual(SongLanguage.written(.punjabi, for: [.urdu, .hindi]), .punjabi)
        // Punjabi speech named Hindi (or Urdu) by Whisper, for a Punjabi listener.
        XCTAssertEqual(SongLanguage.written(.hindi, for: [.punjabi]), .punjabi)
        XCTAssertEqual(SongLanguage.written(.urdu, for: [.punjabi, .english]), .punjabi)
        XCTAssertEqual(SongLanguage.written(.hindi, for: [.urdu, .punjabi]), .urdu)
        XCTAssertEqual(SongLanguage.written(.punjabi, for: [.punjabi, .hindi]), .punjabi)
        // Neither read: written as heard.
        XCTAssertEqual(SongLanguage.written(.hindi, for: [.english]), .hindi)
        XCTAssertEqual(SongLanguage.written(.urdu, for: []), .urdu)
    }
}
