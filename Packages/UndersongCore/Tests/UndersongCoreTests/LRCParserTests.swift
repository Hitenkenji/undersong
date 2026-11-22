import XCTest
@testable import UndersongCore

final class LRCParserTests: XCTestCase {
    func testParsesSyncedLinesAndMetadata() {
        let lrc = """
        [ar:Test Artist]
        [ti:Test Song]
        [offset:+500]
        [00:12.50]Tere bina zindagi se
        [00:16.00]
        [00:20.25][01:20.25]Koi shikwa to nahin
        """
        let lyrics = LRCParser.parse(lrc)
        XCTAssertTrue(lyrics.isSynced)
        XCTAssertEqual(lyrics.lines.map(\.text), ["Tere bina zindagi se", "", "Koi shikwa to nahin", "Koi shikwa to nahin"])
        XCTAssertEqual(lyrics.lines[0].start!, 12.0, accuracy: 0.001) // offset subtracted
        XCTAssertEqual(lyrics.lines[3].start!, 79.75, accuracy: 0.001)
    }

    func testParsesEnhancedWordTimes() {
        let lyrics = LRCParser.parse("[00:15.00]<00:15.00>Koi <00:15.40>shikwa <00:16.10>to nahin")
        let line = lyrics.lines[0]
        XCTAssertEqual(line.text, "Koi shikwa to nahin")
        XCTAssertEqual(line.words.count, 4)
        XCTAssertEqual(line.words[1].start!, 15.4, accuracy: 0.001)
        XCTAssertNil(line.words[3].start)
    }

    func testPlainLyrics() {
        let lyrics = LRCParser.plain("line one\n\n line two ")
        XCTAssertFalse(lyrics.isSynced)
        XCTAssertEqual(lyrics.lines.map(\.text), ["line one", "line two"])
    }
}
