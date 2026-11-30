import Foundation
import Observation
import StoreKit
import UndersongCore
import UserNotifications

/// Undersong Pro via StoreKit 2: monthly ($4.99) and yearly ($34.99), both with a 3-day
/// free trial as the introductory offer (configured in App Store Connect and in
/// Products.storekit for local testing).
///
/// RevenueCat can replace this later for cross-platform entitlements; the rest of the app
/// only reads `entitlement`.
@MainActor
@Observable
final class SubscriptionStore {
    private(set) var products: [Product] = []
    private(set) var entitlement: Entitlement = SubscriptionStore.unlockedForTesting ? .pro(plan: .yearly, renewsAt: nil) : .free
    /// Test builds, and builds installed for testers (UNDERSONG_TESTER=1 when building):
    /// every Pro feature, no purchase. App Store builds leave the setting empty.
    #if DEBUG
    static let unlockedForTesting = true
    #else
    static let unlockedForTesting = (Bundle.main.object(forInfoDictionaryKey: "UndersongTester") as? String) == "1"
    #endif
    private(set) var isEligibleForTrial = true
    private(set) var isLoading = false
    var lastError: String?

    private var updates: Task<Void, Never>?

    var monthly: Product? { products.first { $0.id == ProductIDs.monthly } }
    var yearly: Product? { products.first { $0.id == ProductIDs.yearly } }

    func start() async {
        guard updates == nil else { return }
        updates = Task { [weak self] in
            for await result in Transaction.updates {
                if case .verified(let transaction) = result { await transaction.finish() }
                await self?.refreshEntitlement()
            }
        }
        await loadProducts()
        await refreshEntitlement()
    }

    func loadProducts() async {
        isLoading = true
        defer { isLoading = false }
        do {
            products = try await Product.products(for: ProductIDs.all).sorted { $0.price > $1.price }
            if let yearly {
                isEligibleForTrial = await yearly.subscription?.isEligibleForIntroOffer ?? false
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    func purchase(_ product: Product) async -> Bool {
        do {
            switch try await product.purchase() {
            case .success(let verification):
                guard case .verified(let transaction) = verification else {
                    lastError = "The App Store could not verify this purchase."
                    return false
                }
                await transaction.finish()
                await refreshEntitlement()
                return true
            case .userCancelled, .pending:
                return false
            @unknown default:
                return false
            }
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    func restore() async {
        do {
            try await AppStore.sync()
            await refreshEntitlement()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func refreshEntitlement() async {
        var best: Entitlement = .free
        for await result in Transaction.currentEntitlements {
            guard case .verified(let t) = result, ProductIDs.all.contains(t.productID), t.revocationDate == nil else { continue }
            let plan: ProPlan = t.productID == ProductIDs.yearly ? .yearly : .monthly
            if t.offer?.type == .introductory, let ends = t.expirationDate {
                best = .trial(endsAt: ends)
                scheduleTrialReminder(endsAt: ends)
            } else {
                best = .pro(plan: plan, renewsAt: t.expirationDate)
            }
        }
        // Testing builds, and builds installed for testers: everything unlocked, no daily
        // limit. App Store builds have the tester setting empty, so never take this path.
        if Self.unlockedForTesting { best = .pro(plan: .yearly, renewsAt: nil) }
        entitlement = best
        SharedStore.isPro = best.isPro
    }

    /// The plan promises a reminder 24 hours before the trial ends.
    private func scheduleTrialReminder(endsAt: Date) {
        let fireAt = endsAt.addingTimeInterval(-86_400)
        guard fireAt > .now else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "Your UnderSong trial ends tomorrow"
            content.body = "Keep unlimited songs, or cancel anytime in Settings before it renews."
            let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fireAt)
            let request = UNNotificationRequest(identifier: "trial-reminder",
                                                content: content,
                                                trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false))
            center.add(request)
        }
    }
}
