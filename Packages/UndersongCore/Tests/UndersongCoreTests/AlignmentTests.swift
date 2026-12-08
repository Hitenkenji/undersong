import XCTest
@testable import UndersongCore

final class AlignmentTests: XCTestCase {
    /// A song whose original has 8 lines, 5 s apart.
    let original = LRCParser.parse("""
    [00:10.00]tum hi ho ab tum hi ho
    [00:15.00]zindagi ab tum hi ho
    [00:20.00]chain bhi mera dard bhi
    [00:25.00]meri aashiqui ab tum hi ho
    [00:30.00]hum tere bin ab reh nahin sakte
    [00:35.00]tere bina kya wajood mera
    [00:40.00]tujh se juda gar ho jaayenge
    [00:45.00]to khud se hi ho jaayenge juda
    """)

    func heard(_ text: String, from start: TimeInterval, step: TimeInterval = 0.6) -> [HeardWord] {
        text.split(separator: " ").enumerated().map { HeardWord(text: String($0.element), time: start + Double($0.offset) * step) }
    }

    func testFindsPositionMidSong() {
        // A Reel starting at line 5: clock 0 is where the clip starts.
        let aligner = LyricAligner(lyrics: original)
        let r = aligner.align(heard("hum tere bin ab reh nahin sakte tere bina kya", from: 0))
        XCTAssertNotNil(r)
        XCTAssertEqual(r?.lineIndex, 5)
        XCTAssertGreaterThan(r!.confidence, 0.9)
    }

    func testFuzzyRecognizerSpelling() {
        let aligner = LyricAligner(lyrics: original)
        let r = aligner.align(heard("chain bi mera dardh bhi meri ashiqui", from: 0))
        XCTAssertEqual(r?.lineIndex, 3)
        XCTAssertGreaterThan(r!.confidence, 0.6)
    }

    func testDetectsCutVerseAsJump() {
        var tracker = LyricsTracker(lyrics: original)
        tracker.seed(songTime: 20, atClock: 100)
        // Clock 100 → song 20 s. Two seconds in, the radio edit skips to line 5 (35 s).
        // One window of words could be a repeated line matched elsewhere: it waits…
        XCTAssertEqual(tracker.ingest(heard("tere bina kya wajood mera", from: 102, step: 0.5)), .locked)
        XCTAssertEqual(tracker.lyricTime(atClock: 104) ?? 0, 24, accuracy: 0.01)
        // …and the next one, a line further on, agrees: it jumps.
        let status = tracker.ingest(heard("tere bina kya wajood mera", from: 102, step: 0.5) + heard("tujh se juda gar", from: 107, step: 0.5))
        guard case .jumped(let by) = status else { return XCTFail("expected jump, got \(status)") }
        XCTAssertGreaterThan(by, 10)
        // Last heard word "mera" was at clock 104 ≈ song 37 s (the line began at 35 with "tere" at 102), still line 5.
        let pos = tracker.position(atClock: 104.5)
        XCTAssertEqual(pos?.lineIndex, 5)
    }

    func testALinesFirstWordPlacesItNotTheSpreadGuess() {
        // Each line is sung in its first 2 s and the rest of its 5 s is music. Heard from
        // clock 100 = song 20 s: the last word ("ho", line 3, 2 s after its start at 25) is
        // at song 27 s, not near the end of the line as spreading its words would guess.
        let aligner = LyricAligner(lyrics: original)
        let words = heard("chain bhi mera dard bhi", from: 100, step: 0.4) + heard("meri aashiqui ab tum hi ho", from: 105, step: 0.4)
        let r = aligner.align(words)
        XCTAssertEqual(r?.lineIndex, 3)
        XCTAssertEqual(r?.heardAt ?? 0, 107, accuracy: 0.001)
        XCTAssertEqual(r?.lyricTime ?? 0, 27, accuracy: 0.05)
    }

    func testASlowedUploadsLaterWordsAreScaledBySpeed() {
        // Slowed to 0.8x: "meri" (line 3's first word, song 25 s) heard at clock 105, the last
        // word 2.5 s later is only 2 s of song on: 27 s, not 27.5 s.
        let aligner = LyricAligner(lyrics: original)
        let words = heard("chain bhi mera dard bhi", from: 100, step: 0.5) + heard("meri aashiqui ab tum hi ho", from: 105, step: 0.5)
        let r = aligner.align(words, rate: 0.8)
        XCTAssertEqual(r?.heardAt ?? 0, 107.5, accuracy: 0.001)
        XCTAssertEqual(r?.lyricTime ?? 0, 27, accuracy: 0.05)
    }

    func testStaysLockedWhenInTime() {
        var tracker = LyricsTracker(lyrics: original)
        tracker.seed(songTime: 20, atClock: 0)
        let status = tracker.ingest(heard("chain bhi mera dard bhi", from: 0.2, step: 0.9))
        XCTAssertEqual(status, .locked)
        XCTAssertEqual(tracker.position(atClock: 6)?.lineIndex, 3)
    }

    func testMismatchAfterRepeatedMisses() {
        var tracker = LyricsTracker(lyrics: original)
        for i in 0..<3 {
            tracker.ingest(heard("completely different remix words over here tonight baby", from: Double(i) * 10))
        }
        XCTAssertEqual(tracker.status, .mismatch)
    }

    func testUnsyncedLyricsFollowHeardLine() {
        var tracker = LyricsTracker(lyrics: LRCParser.plain("one two three four\nfive six seven eight\nnine ten eleven twelve"))
        tracker.ingest(heard("six seven eight", from: 0))
        XCTAssertEqual(tracker.position(atClock: 1)?.lineIndex, 1)
    }

    func testNormalizerFoldsArabicVariants() {
        XCTAssertEqual(TextNormalizer.normalize("عَلِيّ"), TextNormalizer.normalize("علی"))
        XCTAssertEqual(TextNormalizer.normalize("Canción!"), "cancion")
    }

    func testARepeatedChorusIsPlacedNearestTheClock() {
        let lines = [(10.0, "verse one goes here"), (20.0, "the chorus line"), (25.0, "second chorus line"),
                     (40.0, "verse two goes here"), (50.0, "the chorus line"), (55.0, "second chorus line")]
        let lyrics = Lyrics(lines: lines.enumerated().map { LyricLine(id: $0.offset, start: $0.element.0, text: $0.element.1, source: .community) }, source: .community)
        let result = AlignmentResult(lineIndex: 2, wordIndex: 1, confidence: 0.9, lyricTime: 26, heardAt: 100, matchedWords: 6)
        XCTAssertEqual(LyricAligner.nearestOccurrence(of: result, in: lyrics, near: 54) ?? 0, 56, accuracy: 0.001)
        XCTAssertEqual(LyricAligner.nearestOccurrence(of: result, in: lyrics, near: 24) ?? 0, 26, accuracy: 0.001)
    }

    func chorusSong() -> Lyrics {
        let lines = [(10.0, "verse one goes here"), (20.0, "the chorus line"), (25.0, "second chorus line"),
                     (40.0, "another verse comes now"), (50.0, "the chorus line"), (55.0, "second chorus line")]
        return Lyrics(lines: lines.enumerated().map { LyricLine(id: $0.offset, start: $0.element.0, text: $0.element.1, source: .community) }, source: .community)
    }

    func testWordsReachingIntoAVerseFitOnePlace() {
        let lyrics = chorusSong()
        let hook = AlignmentResult(lineIndex: 2, wordIndex: 1, confidence: 0.9, lyricTime: 26, heardAt: 100, matchedWords: 6, firstLineIndex: 1)
        XCTAssertEqual(LyricAligner.occurrences(of: hook, in: lyrics), [26, 56])
        let fromVerse = AlignmentResult(lineIndex: 2, wordIndex: 1, confidence: 0.9, lyricTime: 26, heardAt: 100, matchedWords: 9, firstLineIndex: 0)
        XCTAssertEqual(LyricAligner.occurrences(of: fromVerse, in: lyrics), [26])
        // A hook sung once with an extra word is still the same part.
        var alike = lyrics.lines
        alike[5].text = "second chorus line ho"
        let withExtra = Lyrics(lines: alike, source: .community)
        XCTAssertEqual(LyricAligner.occurrences(of: hook, in: withExtra), [26, 56])
        // From the aligner: a verse then the chorus is one place only.
        let r = LyricAligner(lyrics: lyrics).align(heard("another verse comes now the chorus line", from: 0))
        XCTAssertEqual(r?.firstLineIndex, 3)
        XCTAssertLessThan(r?.rivalShare ?? 1, 0.7, "the verse makes it this place only")
        // The chorus alone fits both of its places equally.
        let chorus = LyricAligner(lyrics: lyrics).align(heard("the chorus line second chorus line", from: 0))
        XCTAssertEqual(chorus?.rivalShare ?? 0, 1, accuracy: 0.001)
        XCTAssertEqual(r.map { LyricAligner.occurrences(of: $0, in: lyrics).count }, 1)
    }

    func testARemixTakesTheChorusAheadOfTheClock() {
        let lyrics = chorusSong()
        let hook = AlignmentResult(lineIndex: 2, wordIndex: 1, confidence: 0.9, lyricTime: 26, heardAt: 100, matchedWords: 6, firstLineIndex: 1)
        // Nearer the clock (40 s) is 26 s, behind it: a remix only cuts ahead.
        XCTAssertEqual(LyricAligner.nearestOccurrence(of: hook, in: lyrics, near: 40) ?? 0, 26, accuracy: 0.001)
        XCTAssertEqual(LyricAligner.nearestOccurrence(of: hook, in: lyrics, near: 40, aheadOnly: true) ?? 0, 56, accuracy: 0.001)
        // Nothing ahead: the nearest.
        XCTAssertEqual(LyricAligner.nearestOccurrence(of: hook, in: lyrics, near: 70, aheadOnly: true) ?? 0, 56, accuracy: 0.001)
    }
}
