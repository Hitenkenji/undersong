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
        // Clock 100 → song 20 s. Two seconds in, the radio edit skips to line 6 (35 s).
        let status = tracker.ingest(heard("tere bina kya wajood mera", from: 102, step: 0.5))
        guard case .jumped(let by) = status else { return XCTFail("expected jump, got \(status)") }
        XCTAssertGreaterThan(by, 10)
        // Last heard word "mera" was at clock 104 ≈ song 39 s, still line 5.
        let pos = tracker.position(atClock: 104.5)
        XCTAssertEqual(pos?.lineIndex, 5)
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
}
