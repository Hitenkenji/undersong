import XCTest
@testable import UndersongCore

final class MedleyTests: XCTestCase {
    let songA = LRCParser.parse("""
    [00:10.00]tum hi ho ab tum hi ho
    [00:15.00]zindagi ab tum hi ho
    [00:20.00]chain bhi mera dard bhi
    [00:25.00]meri aashiqui ab tum hi ho
    """)
    let songB = LRCParser.parse("""
    [00:05.00]kal ho naa ho har pal yahan
    [00:10.00]jee bhar jiyo jo hai sama
    [00:15.00]kal ho naa ho chahe jo tumhe
    [00:20.00]poore dil se milta hai woh
    """)

    func heard(_ text: String, from start: TimeInterval, step: TimeInterval = 0.6) -> [HeardWord] {
        text.split(separator: " ").enumerated().map { HeardWord(text: String($0.element), time: start + Double($0.offset) * step) }
    }

    func makeMedley() -> MedleyTracker {
        var m = MedleyTracker()
        m.activate(songKey: "a", lyrics: songA, songTime: 10, atClock: 0)
        m.activate(songKey: "b", lyrics: songB, songTime: 5, atClock: 30)
        m.activate(songKey: "a", lyrics: songA, songTime: 20, atClock: 60)
        return m
    }

    func testSwitchesToTheSongBeingSung() {
        var m = makeMedley()
        XCTAssertEqual(m.activeKey, "a")
        let event = m.ingest(heard("jee bhar jiyo jo hai sama kal ho naa ho", from: 70), atClock: 76)
        XCTAssertEqual(event, .switched(from: "a", to: "b"))
        XCTAssertEqual(m.activeKey, "b")
        XCTAssertTrue(m.isMashup)
        XCTAssertEqual(m.songKeys, ["a", "b"])
    }

    func testStaysOnActiveSongWhenItMatches() {
        var m = makeMedley()
        let event = m.ingest(heard("chain bhi mera dard bhi", from: 60.2, step: 0.9), atClock: 65)
        XCTAssertEqual(event, .following(songKey: "a"))
    }

    func testUnknownSegmentAfterMisses() {
        var m = makeMedley()
        let noise = "completely different remix words over here tonight baby"
        XCTAssertEqual(m.ingest(heard(noise, from: 70), atClock: 76), .quiet)
        XCTAssertEqual(m.ingest(heard(noise, from: 80), atClock: 86), .unknownSegment)
    }

    func testQuietWhenTooFewWords() {
        var m = makeMedley()
        XCTAssertEqual(m.ingest(heard("oh", from: 70), atClock: 71), .quiet)
    }

    func testMedleySwitchWindow() {
        let policy = UsagePolicy()
        XCTAssertTrue(policy.isMedleySwitch(previousSongStartedAt: 100, now: 150))
        XCTAssertFalse(policy.isMedleySwitch(previousSongStartedAt: 100, now: 250))
        XCTAssertFalse(policy.isMedleySwitch(previousSongStartedAt: nil, now: 150))
    }
}
