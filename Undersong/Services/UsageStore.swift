import Foundation
import Observation
import UndersongCore

/// Remembers which new songs used the daily free credit. Kept on device; trimmed to 60 days.
@Observable
final class UsageStore {
    private(set) var uses: [SongUse] = []
    let policy = UsagePolicy()
    private let key = "songUses"

    init() {
        if let data = SharedStore.defaults.data(forKey: key),
           let decoded = try? JSONDecoder().decode([SongUse].self, from: data) {
            uses = decoded
        }
    }

    func decide(songKey: String, entitlement: Entitlement, history: Set<String>, now: Date = .now) -> UsagePolicy.Decision {
        policy.decide(songKey: songKey, entitlement: entitlement, uses: uses, history: history, now: now)
    }

    func record(songKey: String, now: Date = .now) {
        guard !uses.contains(where: { $0.songKey == songKey && policy.calendar.isDate($0.countedAt, inSameDayAs: now) }) else { return }
        uses.append(SongUse(songKey: songKey, countedAt: now))
        let cutoff = now.addingTimeInterval(-60 * 86_400)
        uses.removeAll { $0.countedAt < cutoff }
        if let data = try? JSONEncoder().encode(uses) { SharedStore.defaults.set(data, forKey: key) }
    }

    func freeSongsLeft(now: Date = .now) -> Int { policy.freeSongsLeft(uses: uses, now: now) }
}
