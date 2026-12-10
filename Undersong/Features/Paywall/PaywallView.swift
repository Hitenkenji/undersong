import StoreKit
import SwiftUI
import UndersongCore

/// Undersong Pro. Yearly is pre-selected ("best value"); the 3-day trial applies to either plan.
struct PaywallView: View {
    enum Reason { case onboarding, dailyLimit, upgrade }

    let reason: Reason
    @Environment(SubscriptionStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selected: ProPlan = .yearly
    @State private var purchasing = false

    var body: some View {
        ZStack {
            GlowBackground()
            ScrollView {
                VStack(spacing: 22) {
                    Image(systemName: "waveform.circle.fill").font(.system(size: 64)).foregroundStyle(Theme.accent)
                        .symbolEffect(.breathe, isActive: !reduceMotion)
                        .riseIn()
                    Group {
                        Text(headline).font(.title.bold()).foregroundStyle(Theme.ink).multilineTextAlignment(.center)
                        Text(subhead).font(.subheadline).foregroundStyle(Theme.softInk).multilineTextAlignment(.center)
                    }
                    .riseIn(delay: 0.06)

                    // What Pro gives, one line after another.
                    VStack(alignment: .leading, spacing: 12) {
                        feature("infinity", "Unlimited songs, every day", 0)
                        feature("pip", "Floating lyrics over any app", 1)
                        feature("platter.filled.top.iphone", "Lyrics on your Lock Screen and Dynamic Island", 2)
                        feature("arrow.down.circle", "Saved songs work offline", 3)
                        feature("text.book.closed", "Learn mode and cultural notes", 4)
                        feature("globe", "Translate into more than one language", 5)
                        feature("photo", "Share cards without a watermark", 6)
                    }
                    .padding(20)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
                    .riseIn(delay: 0.12)

                    VStack(spacing: 10) {
                        planCard(.yearly, product: store.yearly)
                        planCard(.monthly, product: store.monthly)
                    }
                    .riseIn(delay: 0.22)

                    Button {
                        Task { await buy() }
                    } label: {
                        ZStack {
                            if purchasing {
                                ProgressView().tint(Theme.midnight).transition(.scale(scale: 0.6).combined(with: .opacity))
                            } else {
                                Text(ctaTitle).transition(.opacity)
                            }
                        }
                        .animation(Motion.snappy, value: purchasing)
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(purchasing || product == nil)
                    .riseIn(delay: 0.28)

                    Text(smallPrint).font(.caption2).foregroundStyle(Theme.softInk).multilineTextAlignment(.center)

                    HStack(spacing: 18) {
                        Button("Restore") { Task { await store.restore(); if store.entitlement.isPro { dismiss() } } }
                        Link("Terms", destination: URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!)
                        Link("Privacy", destination: URL(string: "https://undersong.app/privacy")!)
                    }
                    .font(.footnote).foregroundStyle(Theme.softInk)

                    if let error = store.lastError {
                        Text(error).font(.caption).foregroundStyle(Theme.saffron)
                            .transition(.reveal(reduceMotion: reduceMotion))
                    }
                }
                .animation(Motion.respecting(reduceMotion, Motion.line), value: store.lastError)
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
            }
            // "Not now" stays at the top, and what scrolls up fades out under it instead of
            // running into the sheet's rounded edge.
            .safeAreaInset(edge: .top, spacing: 0) {
                HStack {
                    Spacer()
                    Button(reason == .onboarding ? "Maybe later" : "Not now") { dismiss() }
                        .font(.subheadline).foregroundStyle(Theme.softInk)
                }
                .padding(.horizontal, 24)
                .padding(.top, 18)
                .padding(.bottom, 14)
                .background(LinearGradient(colors: [Theme.midnight, Theme.midnight.opacity(0)], startPoint: .center, endPoint: .bottom))
            }
        }
        .task { if store.products.isEmpty { await store.loadProducts() } }
    }

    private var product: Product? { selected == .yearly ? store.yearly : store.monthly }

    private var headline: String {
        switch reason {
        case .dailyLimit: "You've used today's free song"
        case .onboarding: "Try UnderSong Pro free for 3 days"
        case .upgrade: "UnderSong Pro"
        }
    }

    private var subhead: String {
        switch reason {
        case .dailyLimit: "Songs in your library stay free. Go Pro to translate every song you hear."
        default: "Every song, every language, floating over every app."
        }
    }

    private var ctaTitle: String {
        store.isEligibleForTrial ? "Start 3-day free trial" : "Continue"
    }

    private var smallPrint: String {
        let price = product?.displayPrice ?? (selected == .yearly ? "$34.99" : "$4.99")
        let period = selected == .yearly ? "year" : "month"
        let lead = store.isEligibleForTrial ? "Free for 3 days, then \(price) a \(period)." : "\(price) a \(period)."
        return lead + " Renews automatically. Cancel anytime in Settings › Apple ID › Subscriptions at least 24 hours before renewal. We'll remind you a day before your trial ends."
    }

    private func planCard(_ plan: ProPlan, product: Product?) -> some View {
        let on = selected == plan
        return Button { selected = plan } label: {
            HStack {
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .contentTransition(.symbolEffect(.replace))
                    .foregroundStyle(on ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.softInk))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(plan == .yearly ? "Yearly" : "Monthly").font(.headline).foregroundStyle(Theme.ink)
                        if plan == .yearly {
                            Text("SAVE 42%").font(.caption2.weight(.heavy))
                                .padding(.horizontal, 7).padding(.vertical, 3)
                                .background(Theme.accent, in: Capsule()).foregroundStyle(Theme.midnight)
                                .fixedSize()
                        }
                    }
                    Text(plan == .yearly ? perMonth(product) : "Billed monthly").font(.caption).foregroundStyle(Theme.softInk)
                        .lineLimit(1).minimumScaleFactor(0.85)
                }
                Spacer(minLength: 8)
                Text(product?.displayPrice ?? (plan == .yearly ? "$34.99" : "$4.99"))
                    .font(.headline).foregroundStyle(Theme.ink)
                    .fixedSize()
            }
            .padding(16)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(on ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.white.opacity(0.08)), lineWidth: on ? 2 : 1))
            // The chosen plan glows a little and sits forward.
            .shadow(color: Theme.rose.opacity(on ? 0.3 : 0), radius: 14, y: 4)
            .scaleEffect(on || reduceMotion ? 1 : 0.98)
            .animation(Motion.snappy, value: on)
        }
        .buttonStyle(PressableStyle(scale: 0.97))
        .sensoryFeedback(.selection, trigger: on)
    }

    private func perMonth(_ product: Product?) -> String {
        guard let product else { return "About $2.92 a month" }
        let monthly = product.price / 12
        return "About " + monthly.formatted(product.priceFormatStyle) + " a month"
    }

    private func feature(_ icon: String, _ text: String, _ index: Int) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).foregroundStyle(Theme.saffron).frame(width: 24)
            Text(text).foregroundStyle(Theme.ink)
        }
        .riseIn(delay: 0.16 + Double(index) * 0.04)
    }

    private func buy() async {
        guard let product else { return }
        purchasing = true
        defer { purchasing = false }
        if await store.purchase(product) { dismiss() }
    }
}
