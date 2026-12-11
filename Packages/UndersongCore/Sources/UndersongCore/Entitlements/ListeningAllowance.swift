import Foundation

/// Listening to the sound costs the most to run (every clip is heard online), so it has an
/// allowance of its own, apart from the songs or videos a day in `UsagePolicy`:
///
/// * Pro and the trial: `proSecondsPerMonth` (20 hours) per calendar month, as fair use.
/// * Free: `freeSecondsPerDay`. Capiche gives 10 minutes a day on top of its video a day.
///   UnderSong gives none of its own, because its 3 songs a day are already the limit.
/// * Captions and lyrics never count, and neither do the short clips that only check the
///   lyrics' timing. Only sound whose words are shown counts.
///
/// These are the same rules as the browser extensions (`extensions/src/lib/plan.js`).
public struct ListeningAllowance: Sendable {
    public enum Period: String, Codable, Sendable { case day, month }

    public enum Decision: Equatable, Sendable {
        /// Keep listening. `secondsLeft` is nil when there's no limit.
        case allowed(secondsLeft: TimeInterval?)
        /// The allowance is used up until `resetsAt`. Captions and lyrics still work.
        case limitReached(period: Period, resetsAt: Date)
    }

    public var freeSecondsPerDay: TimeInterval?
    public var proSecondsPerMonth: TimeInterval?
    public var calendar: Calendar

    public init(freeSecondsPerDay: TimeInterval? = nil, proSecondsPerMonth: TimeInterval? = 20 * 3600, calendar: Calendar = .current) {
        self.freeSecondsPerDay = freeSecondsPerDay
        self.proSecondsPerMonth = proSecondsPerMonth
        self.calendar = calendar
    }

    /// UnderSong: 20 hours a month on Pro. Its free tier has no minutes of its own.
    public static func undersong(calendar: Calendar = .current) -> ListeningAllowance {
        ListeningAllowance(freeSecondsPerDay: nil, calendar: calendar)
    }

    /// Capiche: 20 hours a month on Pro, and 10 minutes a day for free.
    public static func capiche(calendar: Calendar = .current) -> ListeningAllowance {
        ListeningAllowance(freeSecondsPerDay: 10 * 60, calendar: calendar)
    }

    /// The limit that applies (nil for none), and the period it's counted over.
    public func limit(for entitlement: Entitlement) -> (seconds: TimeInterval?, period: Period) {
        if entitlement.isPro { return (proSecondsPerMonth, Period.month) }
        return (freeSecondsPerDay, Period.day)
    }

    /// Seconds already heard in the period that applies.
    public func secondsUsed(_ log: ListeningLog, entitlement: Entitlement, now: Date) -> TimeInterval {
        limit(for: entitlement).period == .month ? log.month(now, calendar: calendar) : log.today(now, calendar: calendar)
    }

    public func decide(entitlement: Entitlement, log: ListeningLog, now: Date) -> Decision {
        let rule = limit(for: entitlement)
        guard let allowed = rule.seconds, allowed > 0 else { return .allowed(secondsLeft: nil) }
        let used = secondsUsed(log, entitlement: entitlement, now: now)
        if used >= allowed { return .limitReached(period: rule.period, resetsAt: resetDate(for: rule.period, after: now)) }
        return .allowed(secondsLeft: allowed - used)
    }

    public func resetDate(for period: Period, after date: Date) -> Date {
        let unit: Calendar.Component = period == .day ? .day : .month
        return calendar.dateInterval(of: unit, for: date)?.end ?? date.addingTimeInterval(period == .day ? 86_400 : 30 * 86_400)
    }
}

/// The seconds of sound heard today and this month.
public struct ListeningLog: Codable, Equatable, Sendable {
    /// The start of the day that `todaySeconds` counts, and of the month that `monthSeconds` counts.
    public var day: Date?
    public var todaySeconds: TimeInterval
    public var monthStart: Date?
    public var monthSeconds: TimeInterval

    public init(day: Date? = nil, todaySeconds: TimeInterval = 0, monthStart: Date? = nil, monthSeconds: TimeInterval = 0) {
        self.day = day
        self.todaySeconds = todaySeconds
        self.monthStart = monthStart
        self.monthSeconds = monthSeconds
    }

    /// Seconds heard on `now`'s day.
    public func today(_ now: Date, calendar: Calendar) -> TimeInterval {
        guard let day, calendar.isDate(day, inSameDayAs: now) else { return 0 }
        return todaySeconds
    }

    /// Seconds heard in `now`'s month.
    public func month(_ now: Date, calendar: Calendar) -> TimeInterval {
        guard let monthStart, calendar.isDate(monthStart, equalTo: now, toGranularity: .month) else { return 0 }
        return monthSeconds
    }

    /// The log with `seconds` more heard at `now`. A new day or month starts its count from zero.
    public func adding(_ seconds: TimeInterval, at now: Date, calendar: Calendar) -> ListeningLog {
        let start = calendar.dateInterval(of: .month, for: now)?.start ?? calendar.startOfDay(for: now)
        return ListeningLog(day: calendar.startOfDay(for: now),
                            todaySeconds: today(now, calendar: calendar) + max(0, seconds),
                            monthStart: start,
                            monthSeconds: month(now, calendar: calendar) + max(0, seconds))
    }
}
