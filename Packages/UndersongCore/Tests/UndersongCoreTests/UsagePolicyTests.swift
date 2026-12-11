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

    func testThreeNewSongsADayAreFree() {
        let one = [SongUse(songKey: "a", countedAt: now)]
        XCTAssertEqual(policy.decide(songKey: "b", entitlement: .free, uses: one, history: [], now: now), .allowed(willCount: true))
        let two = one + [SongUse(songKey: "b", countedAt: now)]
        XCTAssertEqual(policy.decide(songKey: "c", entitlement: .free, uses: two, history: [], now: now), .allowed(willCount: true))
        XCTAssertEqual(policy.freeSongsLeft(uses: [], now: now), 3)
        XCTAssertEqual(policy.freeSongsLeft(uses: two, now: now), 1)
    }

    func testFourthNewSongHitsLimitAndResetsAtLocalMidnight() {
        let uses = ["a", "b", "c"].map { SongUse(songKey: $0, countedAt: now.addingTimeInterval(-3600)) }
        let d = policy.decide(songKey: "d", entitlement: .free, uses: uses, history: [], now: now)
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

    func testBonusSongsAreSpentAfterTheFreeOnes() {
        let free = ["a", "b", "c"].map { SongUse(songKey: $0, countedAt: now) }
        XCTAssertFalse(policy.spendsBonus(uses: Array(free.prefix(2)), now: now), "a free song is left")
        XCTAssertEqual(policy.decide(songKey: "d", entitlement: .free, uses: free, history: [], now: now, bonus: 2), .allowed(willCount: true))
        XCTAssertTrue(policy.spendsBonus(uses: free, now: now))
        XCTAssertEqual(policy.freeSongsLeft(uses: free, now: now, bonus: 2), 2)
        // The bonus song spent doesn't use up another free one: the next one is decided by the bonus left.
        let spent = free + [SongUse(songKey: "d", countedAt: now, usedBonus: true)]
        XCTAssertEqual(policy.decide(songKey: "e", entitlement: .free, uses: spent, history: [], now: now, bonus: 1), .allowed(willCount: true))
        if case .limitReached = policy.decide(songKey: "e", entitlement: .free, uses: spent, history: [], now: now, bonus: 0) {} else {
            XCTFail("expected the limit once the bonus is spent")
        }
        XCTAssertFalse(policy.spendsBonus(uses: [], now: now))
        XCTAssertEqual(policy.freeSongsLeft(uses: [], now: now, bonus: 5), 5, "3 free and at most 2 bonus songs a day")
    }

    func testAtMostTwoBonusSongsADay() {
        let uses = ["a", "b", "c"].map { SongUse(songKey: $0, countedAt: now) }
            + [SongUse(songKey: "d", countedAt: now, usedBonus: true), SongUse(songKey: "e", countedAt: now, usedBonus: true)]
        if case .limitReached = policy.decide(songKey: "f", entitlement: .free, uses: uses, history: [], now: now, bonus: 6) {} else {
            XCTFail("expected the daily limit with bonus songs left")
        }
        XCTAssertEqual(policy.freeSongsLeft(uses: uses, now: now, bonus: 6), 0)
        // Tomorrow they can be spent again.
        let tomorrow = now.addingTimeInterval(86_400)
        XCTAssertEqual(policy.decide(songKey: "f", entitlement: .free, uses: uses, history: [], now: tomorrow, bonus: 6), .allowed(willCount: true))
        XCTAssertEqual(policy.freeSongsLeft(uses: uses, now: tomorrow, bonus: 6), 5)
    }

    func testOldUsesWithoutTheBonusFieldStillDecode() throws {
        let data = #"[{"songKey":"a","countedAt":0}]"#.data(using: .utf8)!
        let uses = try JSONDecoder().decode([SongUse].self, from: data)
        XCTAssertNil(uses.first?.usedBonus)
    }

    func testTimingAVideoEarnsSongsOnceAndWithinTheCaps() {
        let rewards = ContributorRewards()
        XCTAssertEqual(rewards.award(lineTaps: 12, span: 120, alreadyCredited: false, creditsToday: 0, bonus: 0, videosTimed: 2), 1)
        XCTAssertEqual(rewards.award(lineTaps: 12, span: 120, alreadyCredited: false, creditsToday: 0, bonus: 0, videosTimed: 1), 2, "first timing: rank bonus")
        XCTAssertEqual(rewards.award(lineTaps: 12, span: 120, alreadyCredited: false, creditsToday: 0, bonus: 0, videosTimed: 10), 3, "Timekeeper")
        XCTAssertEqual(rewards.award(lineTaps: 5, span: 120, alreadyCredited: false, creditsToday: 0, bonus: 0), 0, "too few lines")
        XCTAssertEqual(rewards.award(lineTaps: 12, span: 20, alreadyCredited: false, creditsToday: 0, bonus: 0), 0, "too short")
        XCTAssertEqual(rewards.award(lineTaps: 12, span: 120, alreadyCredited: true, creditsToday: 0, bonus: 0), 0, "same video again")
        XCTAssertEqual(rewards.award(lineTaps: 12, span: 120, alreadyCredited: false, creditsToday: 3, bonus: 0), 0, "daily cap")
        XCTAssertEqual(rewards.award(lineTaps: 12, span: 120, alreadyCredited: false, creditsToday: 0, bonus: 10, videosTimed: 2), 0, "bonus cap")
        XCTAssertEqual(rewards.agreed(bonus: 0), 1)
        XCTAssertEqual(rewards.agreed(bonus: 10), 0)
        XCTAssertEqual(ContributorRewards.rank(videosTimed: 0).title, nil)
        XCTAssertEqual(ContributorRewards.rank(videosTimed: 0).next, 1)
        XCTAssertEqual(ContributorRewards.rank(videosTimed: 4).title, "Rhythm keeper")
        XCTAssertEqual(ContributorRewards.rank(videosTimed: 4).next, 10)
        XCTAssertNil(ContributorRewards.rank(videosTimed: 80).next)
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
