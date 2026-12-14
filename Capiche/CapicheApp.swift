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
    @Environment(\.scenePhase) private var scenePhase

    init() {
        #if DEBUG
        TestLog.shared.start()
        #endif
        LaunchClock.mark("app code starts")
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if let session {
                    #if DEBUG
                    if ProcessInfo.processInfo.environment["UNDERSONG_QURAN_FONTS"] == "1" {
                        QuranFontPreview()
                    } else {
                        CapicheRoot().environment(session).transition(.opacity)
                    }
                    #else
                    CapicheRoot().environment(session).transition(.opacity)
                    #endif
                } else {
                    // Getting ready (the listening engine is set up on first launch): the orb
                    // already there, so the screen isn't blank.
                    CapicheGettingReady().transition(.opacity)
                        .onAppear { LaunchClock.mark("waiting screen shown") }
                }
            }
            // Ready: home fades in over the waiting orb, which sits in the same place.
            .animation(.easeInOut(duration: 0.35), value: session == nil)
            .environment(settings)
            .environment(subscriptions)
            .environment(usage)
            .environment(translator)
            .environment(pip)
            .preferredColorScheme(.dark)
            .tint(Theme.saffron)
            .background(TranslationHost(coordinator: translator))
            .onChange(of: scenePhase) { _, phase in
                if phase == .active, settings.recogniseSingingOnline { CloudSinging.prewarm() }
            }
            .task {
                LaunchClock.mark("setup starts")
                // Capiche only captions: the floating window's play button starts captions too.
                settings.listenMode = .captions
                settings.hasOnboarded = true
                // No widget extension here to show a Live Activity.
                settings.liveActivityEnabled = false
                // Sharper captions are what Capiche is for (a recitation is followed from them):
                // on from the start, said on the home screen and in the microphone prompt, and
                // the listener's choice once they've made one.
                if SharedStore.defaults.object(forKey: "recogniseSingingOnline") == nil {
                    settings.recogniseSingingOnline = true
                }
                #if DEBUG
                if SimulatedPlay.isOn {
                    settings.recogniseSingingOnline = SimulatedPlay.environment["UNDERSONG_SIM_ONLINE"] != "0"
                }
                // Test plays in each language: what Settings says is spoken (UNDERSONG_SIM_SPOKEN=tr
                // or ur,hi; Urdu and Hindi when unset, as on a new phone) and translated into.
                if let spoken = ProcessInfo.processInfo.environment["UNDERSONG_SIM_SPOKEN"] {
                    let languages = spoken.split(separator: ",").compactMap { SongLanguage(rawValue: String($0)) }
                    if !languages.isEmpty { settings.listeningLanguages = languages }
                }
                if let target = ProcessInfo.processInfo.environment["UNDERSONG_SIM_TARGET"].flatMap(SongLanguage.init(rawValue:)) {
                    settings.targetLanguage = target
                }
                // Test plays in each Quran font: UNDERSONG_QURAN_FONT=pdmsSaleem and so on.
                if let font = ProcessInfo.processInfo.environment["UNDERSONG_QURAN_FONT"].flatMap(QuranFont.init(rawValue:)) {
                    settings.quranFont = font
                }
                #endif
                // The server's listener woken now, not when Start is tapped (see `prewarm`).
                if settings.recogniseSingingOnline { CloudSinging.prewarm() }
                if session == nil {
                    session = LyricsSession(settings: settings, subscriptions: subscriptions, usage: usage,
                                            translator: translator, pip: pip)
                    LaunchClock.mark("listening engine ready")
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

#if DEBUG
/// Every Quran font with the text made for it (UNDERSONG_QURAN_FONTS=1), to check on a
/// screenshot that the marks, the ayah signs and the numbers all draw.
struct QuranFontPreview: View {
    @State private var samples: [(QuranFont, [String])] = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ForEach(samples, id: \.0) { font, ayahs in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(font.title).font(.caption.weight(.semibold)).foregroundStyle(Theme.softInk)
                        ForEach(ayahs, id: \.self) { ayah in
                            QuranAyahText(text: ayah, font: font)
                                .foregroundStyle(Theme.ink)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .environment(\.layoutDirection, .rightToLeft)
                        }
                    }
                }
            }
            .padding(16)
        }
        .background(Theme.midnight)
        .task {
            let library = QuranLibrary()
            var all: [(QuranFont, [String])] = []
            for font in QuranFont.allCases {
                // Al-Fatiha's opening, and an ayah with a sajda and pause marks (Al-Alaq 19).
                let fatiha = await library.ayahs(surah: 1, font: font)?.prefix(2) ?? []
                let alaq = await library.ayahs(surah: 96, font: font)?.suffix(1) ?? []
                all.append((font, Array(fatiha) + Array(alaq)))
            }
            samples = all
        }
    }
}
#endif
