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

/// One "new song" the user has spent one of their daily free credits on.
public struct SongUse: Codable, Hashable, Sendable {
    public var songKey: String
    public var countedAt: Date
    /// Paid for with a bonus song earned by timing videos (see `ContributorRewards`), not
    /// with one of the day's free songs.
    public var usedBonus: Bool?
    public init(songKey: String, countedAt: Date, usedBonus: Bool? = nil) {
        self.songKey = songKey
        self.countedAt = countedAt
        self.usedBonus = usedBonus
    }
}

/// The free-tier and fair-use rules from the plan, as pure functions so they're easy to test:
///
/// * Free: 3 new songs per calendar day (enough to feel the app on a few favourites, with a
///   daily reason to go Pro). Replays of those songs, and anything already in history, are free.
/// * A song only counts once its lyrics have been on screen for 30 seconds, so a
///   mis-identified song never burns a credit.
/// * Pro and trial: unlimited, with a soft fair-use cap of 50 new songs a day.
/// * Bonus songs, earned by timing videos, are spent once the day's free songs are used, at
///   most `maxBonusPerDay` a day, so rewards stretch listening without replacing Pro.
public struct UsagePolicy: Sendable {
    public enum Decision: Equatable, Sendable {
        /// Show lyrics. `willCount` is true when this would use one of today's free credits
        /// once the song has been shown for `countAfter` seconds.
        case allowed(willCount: Bool)
        /// Already in history or already counted today: free to show.
        case replay
        /// Daily free songs used. Show the paywall; credits reset at `resetsAt`.
        case limitReached(resetsAt: Date)
        /// Pro fair-use cap hit; resets at `resetsAt`.
        case fairUseCap(resetsAt: Date)
    }

    public var freeSongsPerDay = 3
    /// Bonus songs (see `ContributorRewards`) a free listener can spend in one day.
    public var maxBonusPerDay = 2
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
                       now: Date,
                       bonus: Int = 0) -> Decision {
        if history.contains(songKey) { return .replay }
        let today = uses.filter { calendar.isDate($0.countedAt, inSameDayAs: now) }
        if today.contains(where: { $0.songKey == songKey }) { return .replay }

        let reset = nextReset(after: now)
        if entitlement.isPro {
            return today.count >= proFairUsePerDay ? .fairUseCap(resetsAt: reset) : .allowed(willCount: true)
        }
        let canSpend = bonus > 0 && bonusUsed(today) < maxBonusPerDay
        return freeUsed(today) >= freeSongsPerDay && !canSpend ? .limitReached(resetsAt: reset) : .allowed(willCount: true)
    }

    private func freeUsed(_ today: [SongUse]) -> Int { today.filter { $0.usedBonus != true }.count }
    private func bonusUsed(_ today: [SongUse]) -> Int { today.filter { $0.usedBonus == true }.count }

    /// True when a free listener's next new song is paid with a bonus song (today's free ones are used).
    public func spendsBonus(uses: [SongUse], now: Date) -> Bool {
        freeUsed(uses.filter { calendar.isDate($0.countedAt, inSameDayAs: now) }) >= freeSongsPerDay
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
    /// Bonus songs count too, as many as can still be spent today.
    public func freeSongsLeft(uses: [SongUse], now: Date, bonus: Int = 0) -> Int {
        let today = uses.filter { calendar.isDate($0.countedAt, inSameDayAs: now) }
        return max(0, freeSongsPerDay - freeUsed(today)) + min(max(0, bonus), max(0, maxBonusPerDay - bonusUsed(today)))
    }
}

/// Listeners who time a video by tapping along (lyrics a remix or trimmed upload threw off)
/// make it play right for everyone after them, so they earn free songs. Sized so a regular
/// contributor gets real value without free listening replacing Pro:
///
/// * `songsPerVideo` for a real timing: at least `minLineTaps` lines over `minSpan` seconds
///   (about the effort of following a whole song), once per video, for at most
///   `maxCreditsPerDay` videos a day.
/// * `agreedBonus` more when the server says the timing matched another listener's and now
///   plays for everyone, so careful timings earn double and random tapping doesn't.
/// * A one-time bonus on reaching each rank (`ranks`), so the first timings feel rewarding.
/// * Unspent bonus songs never pile up past `maxBonus`: worth about a week and a half of
///   listening, never a substitute for Pro.
public struct ContributorRewards: Sendable {
    public var songsPerVideo = 1
    public var agreedBonus = 1
    public var minLineTaps = 8
    public var minSpan: TimeInterval = 60
    public var maxCreditsPerDay = 3
    public var maxBonus = 10

    public init() {}

    /// Songs earned for one timing (0 when it doesn't qualify), with the rank bonus when this
    /// timing (the `videosTimed`-th, counting it) reaches a new rank.
    public func award(lineTaps: Int, span: TimeInterval, alreadyCredited: Bool, creditsToday: Int, bonus: Int, videosTimed: Int = 0) -> Int {
        guard lineTaps >= minLineTaps, span >= minSpan, !alreadyCredited, creditsToday < maxCreditsPerDay else { return 0 }
        let rankBonus = Self.ranks.first { $0.count == videosTimed }?.bonus ?? 0
        return max(0, min(songsPerVideo + rankBonus, maxBonus - bonus))
    }

    /// Songs earned when the server publishes the timing.
    public func agreed(bonus: Int) -> Int { max(0, min(agreedBonus, maxBonus - bonus)) }

    /// Titles earned by timing videos, with the songs each one gives once.
    public static let ranks: [(count: Int, title: String, bonus: Int)] = [
        (1, "First beat", 1), (3, "Rhythm keeper", 1), (10, "Timekeeper", 2), (25, "Beat master", 3), (50, "Maestro", 5),
    ]

    /// The title earned by timing `videosTimed` videos, and how many it takes to reach the next.
    public static func rank(videosTimed: Int) -> (title: String?, next: Int?) {
        let title = ranks.last { videosTimed >= $0.count }?.title
        let next = ranks.first { videosTimed < $0.count }?.count
        return (title, next)
    }
}
