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
