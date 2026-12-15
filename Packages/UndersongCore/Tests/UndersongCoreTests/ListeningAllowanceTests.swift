import XCTest
@testable import UndersongCore

final class ListeningAllowanceTests: XCTestCase {
    let calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/New_York")!
        return cal
    }()
    let now = ISO8601DateFormatter().date(from: "2026-11-22T15:00:00Z")! // 10:00 in New York
    let pro = Entitlement.pro(plan: .yearly, renewsAt: nil)

    func testCapicheFreeHasTenMinutesADay() {
        let rules = ListeningAllowance.capiche(calendar: calendar)
        XCTAssertEqual(rules.decide(entitlement: .free, log: ListeningLog(), now: now), .allowed(secondsLeft: 600))
        let log = ListeningLog().adding(540, at: now, calendar: calendar)
        XCTAssertEqual(rules.decide(entitlement: .free, log: log, now: now), .allowed(secondsLeft: 60))
        let used = log.adding(60, at: now, calendar: calendar)
        let midnight = ISO8601DateFormatter().date(from: "2026-11-23T05:00:00Z")!
        XCTAssertEqual(rules.decide(entitlement: .free, log: used, now: now), .limitReached(period: .day, resetsAt: midnight))
        // The next day it's back.
        XCTAssertEqual(rules.decide(entitlement: .free, log: used, now: now.addingTimeInterval(86_400)), .allowed(secondsLeft: 600))
    }

    func testUnderSongFreeHasNoMinutesOfItsOwn() {
        let rules = ListeningAllowance.undersong(calendar: calendar)
        let log = ListeningLog().adding(5_000, at: now, calendar: calendar)
        XCTAssertEqual(rules.decide(entitlement: .free, log: log, now: now), .allowed(secondsLeft: nil))
    }

    func testProAndTrialHaveTwentyHoursAMonth() {
        let rules = ListeningAllowance.capiche(calendar: calendar)
        let trial = Entitlement.trial(endsAt: now.addingTimeInterval(86_400))
        // A free day's minutes count toward the month too, but the day's limit doesn't apply.
        var log = ListeningLog().adding(600, at: now, calendar: calendar)
        XCTAssertEqual(rules.decide(entitlement: pro, log: log, now: now), .allowed(secondsLeft: 20 * 3600 - 600))
        XCTAssertEqual(rules.decide(entitlement: trial, log: log, now: now), .allowed(secondsLeft: 20 * 3600 - 600))
        log = log.adding(20 * 3600 - 600, at: now.addingTimeInterval(3 * 86_400), calendar: calendar)
        let firstOfDecember = ISO8601DateFormatter().date(from: "2026-12-01T05:00:00Z")!
        XCTAssertEqual(rules.decide(entitlement: pro, log: log, now: now.addingTimeInterval(3 * 86_400)), .limitReached(period: .month, resetsAt: firstOfDecember))
        // A new month starts again from zero.
        XCTAssertEqual(rules.decide(entitlement: pro, log: log, now: firstOfDecember.addingTimeInterval(3600)), .allowed(secondsLeft: 20 * 3600))
    }

    func testLogStartsANewDayAndMonthFromZero() {
        let log = ListeningLog().adding(100, at: now, calendar: calendar)
        let tomorrow = log.adding(30, at: now.addingTimeInterval(86_400), calendar: calendar)
        XCTAssertEqual(tomorrow.today(now.addingTimeInterval(86_400), calendar: calendar), 30)
        XCTAssertEqual(tomorrow.month(now.addingTimeInterval(86_400), calendar: calendar), 130)
        let december = tomorrow.adding(10, at: now.addingTimeInterval(10 * 86_400), calendar: calendar)
        XCTAssertEqual(december.month(now.addingTimeInterval(10 * 86_400), calendar: calendar), 10)
        XCTAssertEqual(ListeningLog().adding(-5, at: now, calendar: calendar).todaySeconds, 0, "never negative")
    }

    func testLogRoundTripsThroughJSON() throws {
        let log = ListeningLog().adding(42, at: now, calendar: calendar)
        let back = try JSONDecoder().decode(ListeningLog.self, from: JSONEncoder().encode(log))
        XCTAssertEqual(back, log)
    }
}
