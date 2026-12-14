import AppIntents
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

    init() {
        #if DEBUG
        // Before anything prints, so every line reaches the test log (see TestLog).
        TestLog.shared.start()
        #endif
        LaunchClock.mark("app code starts")
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if let session {
                    RootView()
                        .environment(session)
                        .transition(.opacity)
                } else {
                    // Getting ready (the listening engine is set up): the launch screen's mark,
                    // in the same place, so the launch runs on into it without a change.
                    LaunchMarkScreen().transition(.opacity)
                        .onAppear { LaunchClock.mark("waiting screen shown") }
                }
            }
            // Ready: the first screen fades in over the mark.
            .animation(.easeInOut(duration: 0.35), value: session == nil)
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
                guard phase == .active else { return }
                // The server's listener woken now, not when Start is tapped (see `prewarm`).
                if settings.recogniseSingingOnline { CloudSinging.prewarm() }
                guard let session else { return }
                session.checkTitleHint()
                // "Start Undersong" from Control Center, Shortcuts or Back Tap.
                let asked = SharedStore.defaults.double(forKey: SharedStore.Key.startListeningAt)
                if asked > 0, Date().timeIntervalSince1970 - asked < 30 {
                    SharedStore.defaults.removeObject(forKey: SharedStore.Key.startListeningAt)
                    if settings.hasOnboarded, !session.isActive { Task { await session.start(captions: settings.listenMode == .captions) } }
                }
            }
            .task {
                LaunchClock.mark("setup starts")
                #if DEBUG
                if SimulatedPlay.watchID != nil { settings.hasOnboarded = true }
                if SimulatedPlay.isOn {
                    settings.hasOnboarded = true
                    // A fresh Simulator has the phone's settings at their defaults: hear the
                    // singing online as a tester's phone does (UNDERSONG_SIM_ONLINE=0 to test without).
                    settings.recogniseSingingOnline = SimulatedPlay.environment["UNDERSONG_SIM_ONLINE"] != "0"
                }
                // Test plays: what Settings says is spoken and translated into, as in Capiche
                // (UNDERSONG_SIM_SPOKEN=ur,hi, UNDERSONG_SIM_TARGET=en).
                if let spoken = ProcessInfo.processInfo.environment["UNDERSONG_SIM_SPOKEN"] {
                    let languages = spoken.split(separator: ",").compactMap { SongLanguage(rawValue: String($0)) }
                    if !languages.isEmpty { settings.listeningLanguages = languages }
                }
                if let target = ProcessInfo.processInfo.environment["UNDERSONG_SIM_TARGET"].flatMap(SongLanguage.init(rawValue:)) {
                    settings.targetLanguage = target
                }
                #endif
                if settings.recogniseSingingOnline { CloudSinging.prewarm() }
                if session == nil {
                    session = LyricsSession(settings: settings, subscriptions: subscriptions, usage: usage,
                                            translator: translator, pip: pip)
                    LaunchClock.mark("listening engine ready")
                }
                #if DEBUG
                // On the Mac's Simulator: play a test video into the app (see SimulatedPlay).
                if SimulatedPlay.isOn, let session {
                    SimulatedPlay.onDone = { session.stop() }
                    SimulatedPlay.start()
                    await session.start()
                }
                #endif
                await subscriptions.start()
            }
        }
        .modelContainer(for: SavedSong.self)
    }
}

/// Makes "Start Undersong" show up in Shortcuts and Siri (and so in Back Tap) without setup.
struct UndersongShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartListeningIntent(),
                    phrases: ["Start \(.applicationName)", "What's this song in \(.applicationName)"],
                    shortTitle: "Start listening", systemImageName: "waveform")
    }
}

struct RootView: View {
    @Environment(UserSettings.self) private var settings
    @Environment(LyricsSession.self) private var session
    @Environment(\.modelContext) private var modelContext

    var body: some View {
        Group {
            if settings.hasOnboarded {
                MainTabs().transition(.opacity)
            } else {
                OnboardingView().transition(.opacity)
            }
        }
        // Onboarding done: the app fades in behind the closing trial sheet.
        .animation(.easeInOut(duration: 0.45), value: settings.hasOnboarded)
        .onAppear {
            LaunchClock.mark(settings.hasOnboarded ? "home shown" : "onboarding shown")
            session.attach(modelContext: modelContext)
        }
    }
}

struct MainTabs: View {
    @Environment(LyricsSession.self) private var session
    @Environment(UserSettings.self) private var settings
    enum Page: Hashable { case listen, watch, library, settings }
    // A scripted Watch test (see SimulatedPlay) opens on Watch.
    @State private var page: Page = SimulatedPlay.watchID == nil ? .listen : .watch
    /// The Watch tab's video, which plays on (smaller) on the other tabs.
    @State private var dock = PlayerDock()

    var body: some View {
        @Bindable var session = session
        TabView(selection: $page) {
            Tab("Listen", systemImage: "waveform", value: Page.listen) { ListenView().roomForPlayer(dock) }
            Tab("Watch", systemImage: "play.rectangle", value: Page.watch) { WatchView().roomForPlayer(dock) }
            Tab("Library", systemImage: "music.note.list", value: Page.library) { LibraryView().roomForPlayer(dock) }
            Tab("Settings", systemImage: "slider.horizontal.3", value: Page.settings) { SettingsView().roomForPlayer(dock) }
        }
        .hostsPlayer(dock) {
            page = .watch
        } close: {
            session.stopWatching()
            dock.video = nil
        }
        .environment(dock)
        .sensoryFeedback(.selection, trigger: page)
        // So the first switch to Watch (its search field) doesn't stall.
        .prewarmsTextInput()
        .sheet(isPresented: $session.showPaywall) { PaywallView(reason: session.paywallReason) }
        #if DEBUG
        .task { await runTestSwitches() }
        #endif
    }

    #if DEBUG
    /// Test builds: leave the Watch tab partway (the video should play on, small), and change
    /// the language translated into partway (see SimulatedPlay).
    private func runTestSwitches() async {
        let leaveAt = SimulatedPlay.watchLeaveAt, change = SimulatedPlay.switchTarget
        guard leaveAt != nil || change != nil else { return }
        var leftAt: Double?, changed = false, lastLog = Date.distantPast
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(500))
            let t = dock.video != nil ? dock.player.time : SimulatedPlay.elapsed
            if leftAt == nil, let at = leaveAt, dock.video != nil, dock.player.time >= at {
                leftAt = dock.player.time
                page = .listen
                print("[Undersong] watch: left the Watch tab at \(String(format: "%.1f", t)) s of video")
            }
            if leftAt != nil, Date().timeIntervalSince(lastLog) >= 10 {
                lastLog = Date()
                print("[Undersong] watch: on another tab, the video at \(String(format: "%.1f", dock.player.time)) s, \(dock.player.state), small player \(dock.isMini ? "showing" : "not showing")")
            }
            if !changed, let change, t >= change.at {
                changed = true
                settings.targetLanguage = change.language
                print("[Undersong] test: translating into \(change.language.rawValue) from \(String(format: "%.1f", t)) s")
            }
            if (leaveAt == nil || leftAt != nil) && (change == nil || changed) && leaveAt == nil { return }
        }
    }
    #endif
}
