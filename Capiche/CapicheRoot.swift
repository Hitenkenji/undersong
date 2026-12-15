import SwiftUI
import UIKit
import UndersongCore

/// Capiche's tabs: Listen (what's said around you), Watch (a YouTube video played here),
/// Apps (another app, with the captions floating over it) and Transcripts.
enum CapicheTab: Hashable { case listen, watch, apps, transcripts }

struct CapicheRoot: View {
    @Environment(LyricsSession.self) private var session
    @Environment(\.modelContext) private var modelContext
    @State private var tab = CapicheRoot.firstTab
    /// A YouTube link pasted in Apps, for Watch to play.
    @State private var watchLink: String?
    /// The Watch tab's video, which plays on (smaller) on the other tabs.
    @State private var dock = PlayerDock()

    var body: some View {
        // The floating window's layer can sit in one place at a time: only the tab that's
        // showing hosts it (`isShown`), so it's always on screen when Float is tapped.
        TabView(selection: $tab) {
            Tab("Listen", systemImage: "waveform", value: CapicheTab.listen) {
                CapicheHome(isShown: tab == .listen).roomForPlayer(dock)
            }
            Tab("Watch", systemImage: "play.rectangle", value: CapicheTab.watch) {
                CapicheWatchView(isShown: tab == .watch, link: $watchLink).roomForPlayer(dock)
            }
            Tab("Apps", systemImage: "square.grid.2x2", value: CapicheTab.apps) {
                CapicheAppsView(isShown: tab == .apps) { link in
                    watchLink = link
                    tab = .watch
                }
                .roomForPlayer(dock)
            }
            Tab("Transcripts", systemImage: "text.alignleft", value: CapicheTab.transcripts) {
                CapicheTranscriptsView().roomForPlayer(dock)
            }
        }
        .hostsPlayer(dock) {
            tab = .watch
        } close: {
            session.stop()
            dock.video = nil
        }
        .environment(dock)
        .sensoryFeedback(.selection, trigger: tab)
        // So the first switch to Watch (a search field and a paste button) doesn't stall.
        .prewarmsTextInput()
        .onChange(of: tab) { _, new in LaunchClock.switched(to: "\(new)") }
        .onAppear {
            LaunchClock.mark("home shown")
            let after = LaunchClock.testOpenWatchAfter
            if after > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + after) { tab = .watch } }
            session.attach(modelContext: modelContext)
            // YouTube's own captions in the Watch tab's player: the captions, as they appear.
            dock.player.onCaption = { text, time in session.playerCaption(text, videoTime: time) }
            dock.player.onCaptionTracks = { session.playerCaptionTracks($0) }
        }
    }

    /// Listen; test builds open another with UNDERSONG_CAPICHE_TAB=watch, apps or transcripts
    /// (for screenshots on the Mac's Simulator).
    nonisolated private static var firstTab: CapicheTab {
        #if DEBUG
        switch ProcessInfo.processInfo.environment["UNDERSONG_CAPICHE_TAB"] {
        case "watch": return .watch
        case "apps": return .apps
        case "transcripts": return .transcripts
        default: return .listen
        }
        #else
        return .listen
        #endif
    }
}

/// The settings button each tab has at the top.
struct CapicheSettingsButton: View {
    @State private var shown = false

    var body: some View {
        Button { shown = true } label: { Image(systemName: "slider.horizontal.3") }
            .accessibilityLabel("Settings")
            .sheet(isPresented: $shown) { CapicheSettingsView() }
    }
}

/// Opens another app (or a link in it) with the captions floating over it.
@MainActor
enum CapicheLauncher {
    /// Starts captions when they aren't on, opens the floating window, then opens `url`
    /// (`fallback` when that app isn't on this iPhone). Returns what went wrong, if anything.
    static func caption(andOpen url: URL, fallback: URL? = nil, title: String?,
                        session: LyricsSession, pip: LyricsPiPController) async -> String? {
        if !session.isActive {
            await session.start(captions: true, title: title)
            guard session.isActive else {
                if case .failed(let message) = session.phase { return message }
                return "Capiche Live couldn't start listening. Try again in a moment."
            }
        }
        // The window opens while Capiche is still on screen (iOS asks for that), then it
        // stays over the app being opened.
        if !pip.isActive {
            pip.start()
            for _ in 0..<50 where !pip.isActive && pip.problem == nil {
                try? await Task.sleep(for: .milliseconds(100))
            }
            print("[Undersong] apps: floating window \(pip.isActive ? "open" : "not open (\(pip.problem ?? "no word from iOS"))")")
        }
        var opened = await UIApplication.shared.open(url)
        if !opened, let fallback {
            print("[Undersong] apps: \(url.scheme ?? "") didn't open: trying \(fallback.host ?? "the web")")
            opened = await UIApplication.shared.open(fallback)
        }
        return opened ? nil : "Couldn't open that on this \(Device.name)."
    }
}
