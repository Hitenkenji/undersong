import Foundation
import Observation
import UndersongCore

/// Remembers which new songs used the daily free credit. Kept on device; trimmed to 60 days.
/// Also keeps the free songs a listener earned by timing videos (see `ContributorRewards`).
@Observable
final class UsageStore {
    private(set) var uses: [SongUse] = []
    let policy = UsagePolicy()
    let rewards = ContributorRewards()
    /// Free songs earned by timing videos, not spent yet.
    private(set) var bonusSongs = 0
    /// Videos this listener timed, and when (each one earns songs once).
    private(set) var timedVideos: [String: Date] = [:]
    private let key = "songUses"
    private let bonusKey = "bonusSongs"
    private let timedKey = "timedVideos"

    init() {
        if let data = SharedStore.defaults.data(forKey: key),
           let decoded = try? JSONDecoder().decode([SongUse].self, from: data) {
            uses = decoded
        }
        bonusSongs = SharedStore.defaults.integer(forKey: bonusKey)
        if let data = SharedStore.defaults.data(forKey: timedKey),
           let decoded = try? JSONDecoder().decode([String: Date].self, from: data) {
            timedVideos = decoded
        }
    }

    func decide(songKey: String, entitlement: Entitlement, history: Set<String>, now: Date = .now) -> UsagePolicy.Decision {
        policy.decide(songKey: songKey, entitlement: entitlement, uses: uses, history: history, now: now, bonus: bonusSongs)
    }

    /// `isPro`: Pro never spends bonus songs.
    func record(songKey: String, isPro: Bool = false, now: Date = .now) {
        guard !uses.contains(where: { $0.songKey == songKey && policy.calendar.isDate($0.countedAt, inSameDayAs: now) }) else { return }
        let spend = !isPro && bonusSongs > 0 && policy.spendsBonus(uses: uses, now: now)
        uses.append(SongUse(songKey: songKey, countedAt: now, usedBonus: spend ? true : nil))
        let cutoff = now.addingTimeInterval(-60 * 86_400)
        uses.removeAll { $0.countedAt < cutoff }
        if let data = try? JSONEncoder().encode(uses) { SharedStore.defaults.set(data, forKey: key) }
        if spend { setBonus(bonusSongs - 1) }
    }

    func freeSongsLeft(now: Date = .now) -> Int { policy.freeSongsLeft(uses: uses, now: now, bonus: bonusSongs) }

    // MARK: Rewards for timing videos

    var videosTimed: Int { timedVideos.count }

    /// Credits a finished timing of `videoID` (its taps, beats included) and says what it earned.
    /// `plausible`: spaced like the song (see `TimingQuality`); random tapping earns nothing.
    func creditTiming(videoID: String, cues: [VideoMap.Cue], plausible: Bool, now: Date = .now) -> TimingReward {
        let lines = cues.filter { !$0.isBeat }
        let span = (lines.map(\.video).max() ?? 0) - (lines.map(\.video).min() ?? 0)
        let creditsToday = timedVideos.values.filter { policy.calendar.isDate($0, inSameDayAs: now) }.count
        let before = ContributorRewards.rank(videosTimed: videosTimed).title
        let qualifies = plausible && timedVideos[videoID] == nil && lines.count >= rewards.minLineTaps && span >= rewards.minSpan
        let earned = !plausible ? 0 : rewards.award(lineTaps: lines.count, span: span, alreadyCredited: timedVideos[videoID] != nil,
                                   creditsToday: creditsToday, bonus: bonusSongs, videosTimed: videosTimed + (qualifies ? 1 : 0))
        if qualifies {
            timedVideos[videoID] = now
            if let data = try? JSONEncoder().encode(timedVideos) { SharedStore.defaults.set(data, forKey: timedKey) }
        }
        if earned > 0 { setBonus(bonusSongs + earned) }
        let rank = ContributorRewards.rank(videosTimed: videosTimed)
        let tooShort = lines.count < rewards.minLineTaps || span < rewards.minSpan
        let capped = !tooShort && plausible && earned == 0
        print("[Undersong] timing reward: +\(earned) songs (\(lines.count) lines over \(Int(span)) s, \(videosTimed) videos timed, \(bonusSongs) bonus)")
        return TimingReward(earned: earned, lines: lines.count, videosTimed: videosTimed, rank: rank.title,
                            newRank: rank.title != before ? rank.title : nil, nextRankAt: rank.next,
                            bonusSongs: bonusSongs, tooShort: tooShort, capped: capped, offBeat: !plausible)
    }

    /// The server published the timing (it matched another listener's): it plays for everyone now.
    func creditAgreement() -> Int {
        let earned = rewards.agreed(bonus: bonusSongs)
        if earned > 0 { setBonus(bonusSongs + earned) }
        return earned
    }

    private func setBonus(_ value: Int) {
        bonusSongs = max(0, value)
        SharedStore.defaults.set(bonusSongs, forKey: bonusKey)
    }
}

/// What finishing a timing earned, for the thank-you card.
struct TimingReward: Equatable {
    var earned: Int
    var lines: Int
    var videosTimed: Int
    var rank: String?
    /// Set when this timing reached a new rank.
    var newRank: String?
    var nextRankAt: Int?
    var bonusSongs: Int
    /// Fewer lines or seconds than a reward takes (the map is still saved and shared).
    var tooShort: Bool
    /// A real timing that earned nothing: this video was credited before, the day's limit
    /// was reached, or the bonus songs are full.
    var capped: Bool
    /// The taps weren't spaced like the song (see `TimingQuality`): kept on this phone only.
    var offBeat: Bool
    /// More songs earned once the server confirmed the timing.
    var agreedEarned = 0
}
