import XCTest
@testable import UndersongCore

final class SyncTests: XCTestCase {
    let song = LRCParser.parse("""
    [00:05.00]
    [00:20.00]main hoon na
    [00:23.00]tere saath main hoon na
    [00:40.00]kal ho naa ho
    """)

    func testIntroIsABreakWithCountdown() {
        let p = LyricsTracker.position(in: song, at: 10)
        XCTAssertEqual(p?.isBreak, true)
        XCTAssertEqual(p?.upcomingLineIndex, 1)
        XCTAssertEqual(p?.upcomingIn ?? 0, 10, accuracy: 0.01)
    }

    func testLineIsShownWhileSung() {
        let p = LyricsTracker.position(in: song, at: 21)
        XCTAssertEqual(p?.isBreak, false)
        XCTAssertEqual(p?.lineIndex, 1)
    }

    func testInterludeAfterLineIsABreak() {
        // Line 2 starts at 23 s and is short; the next line is at 40 s.
        XCTAssertEqual(LyricsTracker.position(in: song, at: 25)?.isBreak, false)
        let p = LyricsTracker.position(in: song, at: 33)
        XCTAssertEqual(p?.isBreak, true)
        XCTAssertEqual(p?.upcomingLineIndex, 3)
    }

    func testOutroIsABreak() {
        XCTAssertEqual(LyricsTracker.position(in: song, at: 60)?.isBreak, true)
    }

    func testWordsWeightedBySyllables() {
        let lyrics = LRCParser.parse("[00:00.00]o mohabbatein\n[00:10.00]next")
        // "o" is one syllable of five, so it is done well before half the line.
        let early = LyricsTracker.position(in: lyrics, at: 0.5)
        XCTAssertEqual(early?.wordIndex, 0)
        let later = LyricsTracker.position(in: lyrics, at: 1.2)
        XCTAssertEqual(later?.wordIndex, 1)
    }

    func testSmallRecognitionCorrectionsAreEased() {
        var t2 = LyricsTracker(lyrics: song)
        t2.seed(songTime: 20, atClock: 0)
        let e = t2.seed(songTime: 30.3, atClock: 10)
        XCTAssertEqual(e, 0.3, accuracy: 0.001)
        XCTAssertEqual(t2.lyricTime(atClock: 10) ?? 0, 30.15, accuracy: 0.001)
        // A big correction snaps.
        let big = t2.seed(songTime: 50, atClock: 11)
        XCTAssertGreaterThan(big, 10)
        XCTAssertEqual(t2.lyricTime(atClock: 11) ?? 0, 50, accuracy: 0.001)
    }

    func testHoldKeepsThePausedSpot() {
        let lyrics = Lyrics(lines: [LyricLine(id: 0, start: 10, text: "one", source: .community),
                                    LyricLine(id: 1, start: 20, text: "two", source: .community)], source: .community)
        var tracker = LyricsTracker(lyrics: lyrics)
        tracker.seed(songTime: 15, atClock: 100)
        // Paused at clock 102 (song 17) for 30 s: it carries on from 17.
        tracker.hold(for: 30)
        XCTAssertEqual(tracker.lyricTime(atClock: 132) ?? 0, 17, accuracy: 0.01)
    }
}
