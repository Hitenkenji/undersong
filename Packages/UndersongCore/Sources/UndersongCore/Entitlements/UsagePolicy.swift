import Foundation

/// What the user is entitled to right now. Filled from StoreKit on device.
public enum Entitlement: Equatable, Codable, Sendable {
    case free
    /// 3-day introductory offer on either Pro plan.
    case trial(endsAt: Date)
    case pro(plan: ProPlan, renewsAt: Date?)

    public var isPro: Bool {
        if case .free = self { return false }
        return true
    }
}

public enum ProPlan: String, Codable, CaseIterable, Sendable {
    case monthly, yearly

    public var productID: String {
        switch self {
        case .monthly: ProductIDs.monthly
        case .yearly: ProductIDs.yearly
        }
    }
}

public enum ProductIDs {
    public static let monthly = "com.undersong.pro.monthly"
    public static let yearly = "com.undersong.pro.yearly"
    public static let subscriptionGroup = "Undersong Pro"
    public static let all = [monthly, yearly]
}

/// One "new song" the user has spent their daily free credit on.
public struct SongUse: Codable, Hashable, Sendable {
    public var songKey: String
    public var countedAt: Date
    public init(songKey: String, countedAt: Date) {
        self.songKey = songKey
        self.countedAt = countedAt
    }
}

/// The free-tier and fair-use rules from the plan, as pure functions so they're easy to test:
///
/// * Free: 1 new song per calendar day. Replays of that song, and anything already in
///   history, are free.
/// * A song only counts once its lyrics have been on screen for 30 seconds, so a
///   mis-identified song never burns the credit.
/// * Pro and trial: unlimited, with a soft fair-use cap of 50 new songs a day.
public struct UsagePolicy: Sendable {
    public enum Decision: Equatable, Sendable {
        /// Show lyrics. `willCount` is true when this would use today's free credit
        /// once the song has been shown for `countAfter` seconds.
        case allowed(willCount: Bool)
        /// Already in history or already counted today: free to show.
        case replay
        /// Daily free song used. Show the paywall; credit resets at `resetsAt`.
        case limitReached(resetsAt: Date)
        /// Pro fair-use cap hit; resets at `resetsAt`.
        case fairUseCap(resetsAt: Date)
    }

    public var freeSongsPerDay = 1
    public var proFairUsePerDay = 50
    public var countAfter: TimeInterval = 30
    public var calendar: Calendar

    public init(calendar: Calendar = .current) {
        self.calendar = calendar
    }

    public func decide(songKey: String,
                       entitlement: Entitlement,
                       uses: [SongUse],
                       history: Set<String>,
                       now: Date) -> Decision {
        if history.contains(songKey) { return .replay }
        let today = uses.filter { calendar.isDate($0.countedAt, inSameDayAs: now) }
        if today.contains(where: { $0.songKey == songKey }) { return .replay }

        let reset = nextReset(after: now)
        if entitlement.isPro {
            return today.count >= proFairUsePerDay ? .fairUseCap(resetsAt: reset) : .allowed(willCount: true)
        }
        return today.count >= freeSongsPerDay ? .limitReached(resetsAt: reset) : .allowed(willCount: true)
    }

    /// Songs that take over less than this long after the previous one started are treated
    /// as parts of a mashup or medley, so a whole mashup costs one free song.
    public var medleyWindow: TimeInterval = 90

    /// True when switching to a new song now is part of a mashup rather than a new track.
    public func isMedleySwitch(previousSongStartedAt: TimeInterval?, now: TimeInterval) -> Bool {
        guard let previousSongStartedAt else { return false }
        return now - previousSongStartedAt < medleyWindow
    }

    /// Whether a song shown for `shownFor` seconds should now be recorded as used.
    public func shouldCount(shownFor: TimeInterval) -> Bool { shownFor >= countAfter }

    public func nextReset(after date: Date) -> Date {
        let start = calendar.startOfDay(for: date)
        return calendar.date(byAdding: .day, value: 1, to: start) ?? date.addingTimeInterval(86_400)
    }

    /// Free songs left today, for the little counter on the home screen.
    public func freeSongsLeft(uses: [SongUse], now: Date) -> Int {
        let today = uses.filter { calendar.isDate($0.countedAt, inSameDayAs: now) }.count
        return max(0, freeSongsPerDay - today)
    }
}
