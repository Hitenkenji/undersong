import XCTest
@testable import UndersongCore

final class UsagePolicyTests: XCTestCase {
    var policy: UsagePolicy = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/New_York")!
        return UsagePolicy(calendar: cal)
    }()
    let now = ISO8601DateFormatter().date(from: "2026-11-22T15:00:00Z")! // 10:00 in New York

    func testFirstSongOfTheDayIsAllowed() {
        XCTAssertEqual(policy.decide(songKey: "a", entitlement: .free, uses: [], history: [], now: now), .allowed(willCount: true))
    }

    func testSecondNewSongHitsLimitAndResetsAtLocalMidnight() {
        let uses = [SongUse(songKey: "a", countedAt: now.addingTimeInterval(-3600))]
        let d = policy.decide(songKey: "b", entitlement: .free, uses: uses, history: [], now: now)
        let midnight = ISO8601DateFormatter().date(from: "2026-11-23T05:00:00Z")!
        XCTAssertEqual(d, .limitReached(resetsAt: midnight))
    }

    func testReplayOfTodaysSongAndHistoryAreFree() {
        let uses = [SongUse(songKey: "a", countedAt: now)]
        XCTAssertEqual(policy.decide(songKey: "a", entitlement: .free, uses: uses, history: [], now: now), .replay)
        XCTAssertEqual(policy.decide(songKey: "old", entitlement: .free, uses: uses, history: ["old"], now: now), .replay)
    }

    func testYesterdaysUseDoesNotCount() {
        let uses = [SongUse(songKey: "a", countedAt: now.addingTimeInterval(-86_400))]
        XCTAssertEqual(policy.decide(songKey: "b", entitlement: .free, uses: uses, history: [], now: now), .allowed(willCount: true))
    }

    func testTrialAndProAreUnlimitedUpToFairUse() {
        let uses = (0..<10).map { SongUse(songKey: "s\($0)", countedAt: now) }
        XCTAssertEqual(policy.decide(songKey: "new", entitlement: .trial(endsAt: now.addingTimeInterval(3600)), uses: uses, history: [], now: now), .allowed(willCount: true))
        let many = (0..<50).map { SongUse(songKey: "s\($0)", countedAt: now) }
        if case .fairUseCap = policy.decide(songKey: "new", entitlement: .pro(plan: .yearly, renewsAt: nil), uses: many, history: [], now: now) {} else {
            XCTFail("expected fair-use cap")
        }
    }

    func testSongOnlyCountsAfterThirtySeconds() {
        XCTAssertFalse(policy.shouldCount(shownFor: 29))
        XCTAssertTrue(policy.shouldCount(shownFor: 30))
    }

    func testStableKeyPrefersISRC() {
        XCTAssertEqual(SongIdentity(title: "X", artist: "Y", isrc: "usabc123").stableKey, "isrc:USABC123")
        XCTAssertEqual(SongIdentity(title: "Tum Hi Ho!", artist: "Arijit Singh").stableKey, "meta:arijit singh|tum hi ho")
    }
}
