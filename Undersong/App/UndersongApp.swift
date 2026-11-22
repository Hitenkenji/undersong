import SwiftData
import SwiftUI
import UndersongCore

@main
struct UndersongApp: App {
    @State private var settings = UserSettings()
    @State private var subscriptions = SubscriptionStore()
    @State private var usage = UsageStore()
    @State private var translator = TranslationCoordinator()
    @State private var pip = LyricsPiPController()
    @State private var session: LyricsSession?
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            Group {
                if let session {
                    RootView()
                        .environment(session)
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
            // Share to Undersong opens undersong://lyrics after leaving a title in the App Group.
            .onOpenURL { _ in session?.checkTitleHint() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { session?.checkTitleHint() }
            }
            .task {
                if session == nil {
                    session = LyricsSession(settings: settings, subscriptions: subscriptions, usage: usage,
                                            translator: translator, pip: pip)
                }
                await subscriptions.start()
            }
        }
        .modelContainer(for: SavedSong.self)
    }
}

struct RootView: View {
    @Environment(UserSettings.self) private var settings
    @Environment(LyricsSession.self) private var session
    @Environment(\.modelContext) private var modelContext

    var body: some View {
        Group {
            if settings.hasOnboarded {
                MainTabs()
            } else {
                OnboardingView()
            }
        }
        .onAppear { session.attach(modelContext: modelContext) }
    }
}

struct MainTabs: View {
    @Environment(LyricsSession.self) private var session

    var body: some View {
        @Bindable var session = session
        TabView {
            Tab("Listen", systemImage: "waveform") { ListenView() }
            Tab("Library", systemImage: "music.note.list") { LibraryView() }
            Tab("Settings", systemImage: "slider.horizontal.3") { SettingsView() }
        }
        .sheet(isPresented: $session.showPaywall) { PaywallView(reason: session.paywallReason) }
    }
}
