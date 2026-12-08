import XCTest
@testable import UndersongCore

final class SongClockTests: XCTestCase {
    /// Heard words with rough times (±0.8 s, repeating) at the song's place `clock - 100`.
    private func words(_ clock: SongClock, from: Int, to: Int, every: Int = 4, speed: Double = 1, offset: Double = -100) -> SongClock {
        var c = clock
        let jitter = [0.6, -0.8, 0.3, -0.2, 0.8, -0.5]
        for (n, t) in stride(from: from, to: to, by: every).enumerated() {
            c.add(.init(clock: Double(t), lyricTime: (Double(t) + offset) * speed + jitter[n % jitter.count], source: .words))
        }
        return c
    }

    func testRoughWordsAverageOut() {
        let c = words(SongClock(), from: 100, to: 160)
        XCTAssertEqual(c.lyricTime(atClock: 160) ?? 0, 60, accuracy: 0.4)
        XCTAssertEqual(c.rate, 1)
    }

    func testOneStrayMatchDoesNotMoveIt() {
        var c = words(SongClock(), from: 100, to: 140)
        // A repeated chorus matched 40 s later in the song, once.
        guard case .waiting(let by) = c.add(.init(clock: 141, lyricTime: 81, source: .words)) else { return XCTFail("expected to wait") }
        XCTAssertEqual(by, 40, accuracy: 0.5)
        XCTAssertEqual(c.lyricTime(atClock: 142) ?? 0, 42, accuracy: 0.5)
    }

    func testTwoAgreeingReadingsMoveIt() {
        var c = words(SongClock(), from: 100, to: 140)
        c.add(.init(clock: 141, lyricTime: 81, source: .words))
        guard case .jumped = c.add(.init(clock: 145, lyricTime: 85.3, source: .words)) else { return XCTFail("expected a jump") }
        XCTAssertEqual(c.lyricTime(atClock: 146) ?? 0, 86, accuracy: 0.5)
    }

    func testThePlayersTimeMovesItAtOnce() {
        var c = words(SongClock(), from: 100, to: 140)
        guard case .jumped = c.add(.init(clock: 141, lyricTime: 10, source: .playerTime)) else { return XCTFail("expected a jump") }
        XCTAssertEqual(c.lyricTime(atClock: 142) ?? 0, 11, accuracy: 0.01)
    }

    func testRecognitionOutweighsWords() {
        var c = words(SongClock(), from: 100, to: 120)
        // The words were 1.5 s late all along; recognition says so precisely.
        c.add(.init(clock: 121, lyricTime: 22.5, source: .recognition))
        XCTAssertEqual(c.lyricTime(atClock: 121) ?? 0, 22.5, accuracy: 0.4)
        XCTAssertEqual(c.rate, 1, "one precise reading doesn't change the speed")
    }

    func testASlowedUploadIsLearnedNotTakenForAJump() {
        // Played at 0.85×: the song's place drifts away from 1× by 0.15 s each second.
        let c = words(SongClock(), from: 100, to: 170, every: 3, speed: 0.85, offset: 0)
        XCTAssertEqual(c.rate, 0.85, accuracy: 0.04)
        XCTAssertEqual(c.lyricTime(atClock: 170) ?? 0, 170 * 0.85, accuracy: 1)
    }

    func testASlowedUploadHeardRarelyIsStillLearned() {
        // Words only every 20 s: each one is already too far from 1× to agree, so it waits
        // or jumps; the whole run still shows the speed.
        let c = words(SongClock(), from: 100, to: 261, every: 20, speed: 0.85, offset: 0)
        XCTAssertEqual(c.rate, 0.85, accuracy: 0.04)
        XCTAssertEqual(c.lyricTime(atClock: 260) ?? 0, 260 * 0.85, accuracy: 1.5)
    }

    func testALongQuietStretchKeepsThePlace() {
        // Placed and slowed, then nothing heard for two minutes, then a stray far match.
        var c = words(SongClock(), from: 100, to: 170, every: 3, speed: 0.85, offset: 0)
        c.add(.init(clock: 300, lyricTime: 200, source: .words))
        XCTAssertTrue(c.isPlaced)
        // Then the singing again, where the slowed clock says.
        c.add(.init(clock: 303, lyricTime: 303 * 0.85, source: .words))
        XCTAssertEqual(c.rate, 0.85, accuracy: 0.04)
        XCTAssertEqual(c.lyricTime(atClock: 300) ?? 0, 300 * 0.85, accuracy: 2)
    }

    func testAKnownSpeedIsUsedFromTheStart() {
        var c = SongClock()
        c.setBaseRate(0.85)
        c.add(.init(clock: 0, lyricTime: 10, source: .playerTime))
        XCTAssertEqual(c.lyricTime(atClock: 10) ?? 0, 18.5, accuracy: 0.001)
    }

    func testARemixCutIsAStepNotASpeed() {
        // Sung in time, then the remix skips 8 s of the song.
        var c = words(SongClock(), from: 100, to: 140)
        c.add(.init(clock: 141, lyricTime: 49, source: .lineStart))
        guard case .jumped = c.add(.init(clock: 144, lyricTime: 52.2, source: .lineStart)) else { return XCTFail("expected a jump") }
        XCTAssertEqual(c.rate, 1)
        XCTAssertEqual(c.lyricTime(atClock: 150) ?? 0, 58, accuracy: 0.5)
    }

    func testAHoldCarriesOnFromWhereItStopped() {
        var c = SongClock()
        c.add(.init(clock: 100, lyricTime: 30, source: .recognition))
        // The remix's own beat from clock 110 for 20 s: the song stays at 40 meanwhile.
        c.hold(from: 110, for: 20)
        XCTAssertEqual(c.lyricTime(atClock: 130) ?? 0, 40, accuracy: 0.001)
        XCTAssertEqual(c.lyricTime(atClock: 135) ?? 0, 45, accuracy: 0.001)
    }
}
