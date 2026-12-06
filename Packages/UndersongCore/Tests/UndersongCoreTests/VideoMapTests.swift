import XCTest
@testable import UndersongCore

final class VideoMapTests: XCTestCase {
    let song = LRCParser.parse("""
    [00:10.00]pehli line
    [00:15.00]doosri line
    [00:20.00]teesri line
    [00:25.00]chauthi line
    [00:30.00]paanchvi line
    """)

    /// A remix: 8 s of its own beat, lines 1-2, a beat drop, then the hook (line 4) twice.
    let map = VideoMap(recordID: 1, title: "Song", artist: "Singer", cues: [
        .init(video: 0, lyricTime: -1),
        .init(video: 8, lyricTime: 10),
        .init(video: 18, lyricTime: -1),
        .init(video: 30, lyricTime: 25),
        .init(video: 35, lyricTime: 25),
    ])

    func testBeatBeforeTheSingingIsABreakWithTheFirstLineNext() {
        let p = map.position(in: song, atVideo: 3)
        XCTAssertEqual(p?.isBreak, true)
        XCTAssertEqual(p?.upcomingLineIndex, 0)
        XCTAssertEqual(p?.upcomingIn ?? 0, 5, accuracy: 0.01)
    }

    func testLinesFollowTheirCue() {
        XCTAssertEqual(map.position(in: song, atVideo: 9)?.lineIndex, 0)
        XCTAssertEqual(map.position(in: song, atVideo: 14)?.lineIndex, 1)
        XCTAssertEqual(map.lyricTime(atVideo: 14) ?? 0, 16, accuracy: 0.001)
    }

    func testTheRemixsOwnBeatShowsNoLine() {
        let p = map.position(in: song, atVideo: 22)
        XCTAssertEqual(p?.isBreak, true)
        XCTAssertEqual(p?.upcomingLineIndex, 3)
        XCTAssertNil(map.lyricTime(atVideo: 22))
    }

    func testARepeatedHookGoesBackToIt() {
        XCTAssertEqual(map.position(in: song, atVideo: 31)?.lineIndex, 3)
        XCTAssertEqual(map.position(in: song, atVideo: 36)?.lineIndex, 3)
        XCTAssertEqual(map.lyricTime(atVideo: 36) ?? 0, 26, accuracy: 0.001)
    }

    func testSlowedRate() {
        let slowed = VideoMap(recordID: 1, title: "Song", artist: "Singer", rate: 0.8, cues: [.init(video: 0, lyricTime: 0)])
        XCTAssertEqual(slowed.lyricTime(atVideo: 20) ?? 0, 16, accuracy: 0.001)
        XCTAssertEqual(slowed.position(in: song, atVideo: 20)?.lineIndex, 1)
    }

    func testDecodesCompactCues() throws {
        let json = #"{"recordID":7,"title":"T","artist":"A","rate":1,"cues":[[0,-1],[8.5,10]]}"#
        let decoded = try JSONDecoder().decode(VideoMap.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.cues, [.init(video: 0, lyricTime: -1), .init(video: 8.5, lyricTime: 10)])
        XCTAssertEqual(decoded.recordID, 7)
    }
}

final class TimingQualityTests: XCTestCase {
    /// A song whose lines start every 4 s.
    let lines: [TimeInterval] = (0..<12).map { 10 + Double($0) * 4 }

    func testCleanDropsDoubleTapsAndRepeats() {
        let cues: [VideoMap.Cue] = [.init(video: 5, lyricTime: 10), .init(video: 5.2, lyricTime: 14),
                                    .init(video: 9, lyricTime: 14), .init(video: 10, lyricTime: 14),
                                    .init(video: 13, lyricTime: -1), .init(video: 14, lyricTime: -1), .init(video: 2, lyricTime: 6)]
        let clean = TimingQuality.clean(cues)
        // 5.2 replaces 5 (the later of a double tap), 10 repeats 9's line within 1.5 s, 14 is a second "no singing".
        XCTAssertEqual(clean.map(\.video), [2, 5.2, 9, 13])
    }

    func testABeatCorrectedToALineKeepsTheLineAndAPileUpKeepsTheLast() {
        let cues: [VideoMap.Cue] = [.init(video: 0.58, lyricTime: 10), .init(video: 0.58, lyricTime: 14), .init(video: 0.58, lyricTime: 18),
                                    .init(video: 159.36, lyricTime: -1), .init(video: 159.63, lyricTime: 359.38),
                                    .init(video: 170, lyricTime: 360), .init(video: 175, lyricTime: 360)]
        let clean = TimingQuality.clean(cues)
        XCTAssertEqual(clean.map(\.lyricTime), [18, 359.38, 360, 360], "the hook sung twice in a row stays twice")
    }

    func testCarefulTimingIsPlausible() {
        // Slowed to 0.85x, tapped a little unevenly.
        let cues = lines.enumerated().map { i, t in VideoMap.Cue(video: 3 + Double(i) * 4 / 0.85 + (i.isMultiple(of: 2) ? 0.3 : -0.2), lyricTime: t) }
        XCTAssertGreaterThan(TimingQuality.plausibility(cues, rate: 0.85) ?? 0, 0.9)
        XCTAssertTrue(TimingQuality.isPlausible(cues, rate: 0.85))
    }

    func testRandomTappingIsNot() {
        // Lines tapped in order at random moments: bursts of fast taps, then long waits.
        let gaps: [TimeInterval] = [0.5, 0.6, 11, 0.4, 9, 0.7, 0.5, 12, 0.6, 10, 0.5]
        var t: TimeInterval = 3
        var cues = [VideoMap.Cue(video: t, lyricTime: lines[0])]
        for (i, gap) in gaps.enumerated() { t += gap; cues.append(.init(video: t, lyricTime: lines[i + 1])) }
        XCTAssertLessThan(TimingQuality.plausibility(cues, rate: 1) ?? 1, 0.6)
        XCTAssertFalse(TimingQuality.isPlausible(cues, rate: 1))
    }

    func testARemixThatJumpsAroundIsNotJudged() {
        let order = [0, 6, 2, 9, 4, 11]
        let cues = order.enumerated().map { i, l in VideoMap.Cue(video: Double(i) * 5, lyricTime: lines[l]) }
        XCTAssertNil(TimingQuality.plausibility(cues, rate: 1))
        XCTAssertTrue(TimingQuality.isPlausible(cues, rate: 1))
    }
}

final class VideoMapAlignerTests: XCTestCase {
    /// A remix: verse (song 10–30 s) at video 5–25, its own beat, the hook (song 60–70 s)
    /// at video 30–40, the verse's second half (song 20–30) at 40–50, the hook again at 55–65.
    let map = VideoMap(recordID: 1, title: "t", artist: "a", rate: 1, cues: [
        .init(video: 5, lyricTime: 10), .init(video: 25, lyricTime: -1), .init(video: 30, lyricTime: 60),
        .init(video: 40, lyricTime: 20), .init(video: 50, lyricTime: -1), .init(video: 55, lyricTime: 60), .init(video: 65, lyricTime: -1),
    ])
    /// The video started playing at clock 100.
    let start: TimeInterval = 100

    func testTheHookFitsTwoMomentsAndTheVerseOne() {
        let aligner = VideoMapAligner(map: map)
        XCTAssertEqual(aligner.videoTimes(forLyric: 65), [35, 60])
        XCTAssertEqual(aligner.videoTimes(forLyric: 22).count, 2, "the verse's second half is sung twice")
        XCTAssertEqual(aligner.videoTimes(forLyric: 12), [7])
    }

    func testTwoReadingsFindTheVideoAndAHookIsPlacedRight() {
        var aligner = VideoMapAligner(map: map)
        // Heard the hook at video 33 (song 63): fits 33 and 58.
        aligner.add(lyricTime: 63, atClock: start + 33)
        XCTAssertNil(aligner.offset, "one reading of a repeated hook isn't enough")
        // Again 4 s later (video 37, song 67): both hooks still fit.
        aligner.add(lyricTime: 67, atClock: start + 37)
        XCTAssertNil(aligner.offset, "the hook is the same both times")
        // Then the verse's second half (video 43, song 23): only the first hook leads there.
        aligner.add(lyricTime: 23, atClock: start + 43)
        XCTAssertEqual(aligner.videoTime(atClock: start + 45) ?? 0, 45, accuracy: 0.01)
        // The map then puts video 45 in the verse's second half (song 25), not the hook.
        XCTAssertEqual(map.lyricTime(atVideo: 45) ?? 0, 25, accuracy: 0.01)
    }

    func testWordsThatFitSeveralLyricPlacesVoteForEach() {
        var aligner = VideoMapAligner(map: map)
        // Heard at video 7 (song 12): the words fit song 12 and, wrongly, song 62.
        aligner.add(lyricTimes: [12, 62], atClock: start + 7)
        XCTAssertNil(aligner.offset)
        // Then words that fit one place, 4 s on (song 16 at video 11): the first reading
        // backs it too, so the video is found.
        aligner.add(lyricTime: 16, atClock: start + 11)
        XCTAssertEqual(aligner.offset ?? 0, -start, accuracy: 0.01)
    }

    func testTwoHalfReadingsArentEnoughForAFirstPlace() {
        var aligner = VideoMapAligner(map: map)
        aligner.add(lyricTime: 12, atClock: start + 7, weight: 0.5)
        aligner.add(lyricTime: 16, atClock: start + 11, weight: 0.5)
        XCTAssertNil(aligner.offset)
        aligner.add(lyricTime: 20, atClock: start + 15)
        XCTAssertEqual(aligner.offset ?? 0, -start, accuracy: 0.01)
    }

    func testANoisyReadingDoesntMoveIt() {
        var aligner = VideoMapAligner(map: map)
        aligner.add(lyricTime: 12, atClock: start + 7)
        aligner.add(lyricTime: 16, atClock: start + 11)
        XCTAssertEqual(aligner.offset ?? 0, -start, accuracy: 0.01)
        // A wrong match (song 27 at video 13): one reading, the place stays.
        aligner.add(lyricTime: 27, atClock: start + 13)
        XCTAssertEqual(aligner.offset ?? 0, -start, accuracy: 0.01)
    }

    func testMovingTheVideoIsFollowed() {
        var aligner = VideoMapAligner(map: map)
        aligner.add(lyricTime: 12, atClock: start + 7)
        aligner.add(lyricTime: 16, atClock: start + 11)
        // The listener skipped back 20 s at clock 120: the video is at 0 + ... the verse again.
        let skipped = start + 20 // video now = clock - skipped + 5
        for t in stride(from: 2.0, through: 14, by: 4) {
            aligner.add(lyricTime: 10 + t, atClock: skipped + t)
        }
        XCTAssertEqual(aligner.videoTime(atClock: skipped + 14) ?? 0, 19, accuracy: 0.6)
    }

    func testARepeatedChorusNeverMovesItAndLateReadingsDontStepItBack() {
        var aligner = VideoMapAligner(map: map)
        aligner.add(lyricTime: 12, atClock: start + 7)
        aligner.add(lyricTime: 16, atClock: start + 11)
        // The second hook (video 58, song 63) fits the first hook too (video 33): it stays.
        aligner.add(lyricTime: 63, atClock: start + 58)
        aligner.add(lyricTime: 66, atClock: start + 61)
        XCTAssertEqual(aligner.offset ?? 0, -start, accuracy: 0.5)
        // Readings 1.5 s late move it only a little at a time.
        aligner.add(lyricTime: 60.5, atClock: start + 57)
        XCTAssertEqual(aligner.offset ?? 0, -start, accuracy: 0.6)
    }

    func testThePlayersOwnTimeSettlesItAtOnce() {
        var aligner = VideoMapAligner(map: map)
        aligner.add(videoTime: 42, atClock: start + 42)
        XCTAssertEqual(aligner.videoTime(atClock: start + 50) ?? 0, 50, accuracy: 0.01)
    }
}
