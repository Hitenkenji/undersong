import XCTest
@testable import UndersongCore

final class VersionTimingTests: XCTestCase {
    /// A remix heard from session clock 100 (video 0:00): 14 lines, one remix-only gap.
    private func played(offsetJitter: (Int) -> Double = { _ in 0 }) -> VersionTimingRecorder {
        var r = VersionTimingRecorder()
        for i in 0..<40 { r.noteVideoClock(Double(i) * 5 + 0.1 * Double(i % 3) + offsetJitter(i), at: 100 + Double(i) * 5) }
        for i in 0..<14 {
            r.noteLine("Line \(i) of the song", at: 110 + Double(i) * 6)
            if i == 6 { r.noteGap(at: 110 + Double(i) * 6 + 4) }
        }
        return r
    }

    func testTimingBecomesLRCOnTheVideosClock() throws {
        let lrc = try XCTUnwrap(played().lrc(videoLength: 180))
        let lines = lrc.components(separatedBy: "\n")
        XCTAssertEqual(lines.first, "[00:10.10]Line 0 of the song")
        XCTAssertTrue(lines.contains { $0.hasSuffix("]") }, "the remix's own part ends the line before it")
        let parsed = LRCParser.parse(lrc)
        XCTAssertTrue(parsed.isSynced)
        XCTAssertEqual(parsed.lines.filter { !$0.text.isEmpty }.count, 14)
    }

    func testAPausedOrSkippedPlayIsNotOffered() {
        // Halfway through, the video's clock moved 30 s against the session's (a skip).
        XCTAssertNil(played(offsetJitter: { $0 >= 20 ? 30 : 0 }).lrc(videoLength: 200))
    }

    func testTooLittleIsNotOffered() {
        var r = VersionTimingRecorder()
        for i in 0..<20 { r.noteVideoClock(Double(i), at: Double(i)) }
        for i in 0..<5 { r.noteLine("Line \(i)", at: Double(i) * 4) }
        XCTAssertNil(r.lrc(videoLength: 200))
    }

    func testACorrectedPlacementReplacesTheLineBefore() {
        var r = VersionTimingRecorder()
        r.noteLine("First", at: 10)
        r.noteLine("Second", at: 14)
        r.noteLine("First again, placed better", at: 13.9)
        XCTAssertEqual(r.lines.map(\.text), ["First", "First again, placed better"])
    }
}
