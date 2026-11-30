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

    func testFirstLineIsNotShownBeforeItsSung() {
        // Half a second before it: still coming up, on time once it starts.
        let before = LyricsTracker.position(in: song, at: 19.5)
        XCTAssertEqual(before?.isBreak, true)
        XCTAssertEqual(before?.upcomingLineIndex, 1)
        let plain = LRCParser.parse("[00:12.00]tere bina\n[00:18.00]jiya jaye na")
        XCTAssertEqual(LyricsTracker.position(in: plain, at: 11.4)?.isBreak, true)
        XCTAssertEqual(LyricsTracker.position(in: plain, at: 12.1)?.isBreak, false)
        XCTAssertEqual(LyricsTracker.position(in: plain, at: 12.1)?.lineIndex, 0)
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

    func testHeldLinesAreNotBreaks() {
        // Slow singing: short lines held for 8 s each, one after another. No "music playing" between them.
        let slow = LRCParser.parse("[00:10.00]tere bina\n[00:18.00]jiya jaye na\n[00:26.00]tere bina\n[00:34.00]jiya jaye na")
        for t in stride(from: 10.5, to: 34, by: 1.0) {
            XCTAssertEqual(LyricsTracker.position(in: slow, at: t)?.isBreak, false, "at \(t) s")
        }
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

    func testTappedUntimedLyricsFollowOn() {
        let lyrics = LRCParser.plain("one two three four\nfive six seven eight\n\nnine ten", source: .community)
        var tracker = LyricsTracker(lyrics: lyrics)
        XCTAssertNil(tracker.position(atClock: 100))
        tracker.placeUntimed(line: 0, atClock: 100)
        XCTAssertEqual(tracker.position(atClock: 100.5)?.lineIndex, 0)
        // A few seconds later it has moved on to the next line, not stayed put.
        XCTAssertGreaterThan(tracker.position(atClock: 108)?.lineIndex ?? 0, 0)
        // Paused for 60 s: it carries on from where it was.
        tracker.hold(for: 60)
        XCTAssertEqual(tracker.position(atClock: 160.5)?.lineIndex, 0)
    }

    func testSlowedVersionMovesAtItsSpeed() {
        let lyrics = Lyrics(lines: [LyricLine(id: 0, start: 10, text: "one", source: .community),
                                    LyricLine(id: 1, start: 20, text: "two", source: .community)], source: .community)
        var tracker = LyricsTracker(lyrics: lyrics)
        tracker.seed(songTime: 10, atClock: 0)
        tracker.setBaseRate(0.85, atClock: 0)
        XCTAssertEqual(tracker.lyricTime(atClock: 10) ?? 0, 18.5, accuracy: 0.001)
        // A new exact position keeps the version's speed.
        tracker.seed(songTime: 20, atClock: 20)
        XCTAssertEqual(tracker.rate, 0.85, accuracy: 0.001)
        XCTAssertEqual(tracker.lyricTime(atClock: 30) ?? 0, 28.5, accuracy: 0.001)
    }
}
