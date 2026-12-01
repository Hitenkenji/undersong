import SwiftData
import SwiftUI
import UndersongCore

/// Capiche: live captions and translation for anything that's said, in any app.
/// It shares UnderSong's listening engine, always in captions mode (no songs, no lyrics).
@main
struct CapicheApp: App {
    @State private var settings = UserSettings()
    @State private var subscriptions = SubscriptionStore()
    @State private var usage = UsageStore()
    @State private var translator = TranslationCoordinator()
    @State private var pip = LyricsPiPController()
    @State private var session: LyricsSession?

    init() {
        #if DEBUG
        TestLog.shared.start()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if let session {
                    CapicheHome().environment(session)
                } else {
                    GlowBackground()
                }
            }
            .environment(settings)
            .environment(subscriptions)
            .environment(usage)
            .environment(translator)
            .environment(pip)
            .preferredColorScheme(.dark)
            .tint(Theme.saffron)
            .background(TranslationHost(coordinator: translator))
            .task {
                // Capiche only captions: the floating window's play button starts captions too.
                settings.listenMode = .captions
                settings.hasOnboarded = true
                // No widget extension here to show a Live Activity.
                settings.liveActivityEnabled = false
                #if DEBUG
                if SimulatedPlay.isOn {
                    settings.recogniseSingingOnline = SimulatedPlay.environment["UNDERSONG_SIM_ONLINE"] != "0"
                }
                #endif
                if session == nil {
                    session = LyricsSession(settings: settings, subscriptions: subscriptions, usage: usage,
                                            translator: translator, pip: pip)
                }
                #if DEBUG
                if SimulatedPlay.isOn, let session {
                    SimulatedPlay.onDone = { session.stop() }
                    SimulatedPlay.start()
                    await session.start(captions: true)
                }
                #endif
                await subscriptions.start()
            }
        }
        .modelContainer(for: SavedSong.self)
    }
}
