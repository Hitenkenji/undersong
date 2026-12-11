import SwiftUI
import UndersongCore

/// While the listening engine is set up on first launch: the home screen's orb, dimmed, in
/// the same place, so the screen fades in around it instead of the orb jumping up.
struct CapicheGettingReady: View {
    var body: some View {
        NavigationStack {
            ZStack {
                GlowBackground()
                ScrollView {
                    VStack(spacing: 26) {
                        Spacer(minLength: 30)
                        VStack(spacing: 10) {
                            ListenOrb(level: 0, isListening: false) {}
                                .disabled(true)
                                .opacity(0.6)
                            ProgressView().tint(Theme.softInk)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(20)
                }
                .scrollDisabled(true)
            }
            .navigationTitle("Capiche Live")
            .toolbarTitleDisplayMode(.inline)
        }
    }
}

/// Capiche's Listen tab: tap to listen, then what's said shows line by line with its
/// translation, here and in the floating window over any app.
struct CapicheHome: View {
    @Environment(LyricsSession.self) private var session
    @Environment(UserSettings.self) private var settings
    @Environment(LyricsPiPController.self) private var pip
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.modelContext) private var modelContext
    @State private var showTranscript = false
    @State private var showSettings = false
    /// Whether this tab is the one showing (it hosts the floating window's preview then).
    var isShown = true

    var body: some View {
        NavigationStack {
            ZStack {
                GlowBackground()
                ScrollView {
                    VStack(spacing: 22) {
                        if session.isActive || session.lyrics != nil {
                            LyricsCardView().transition(.card(reduceMotion: reduceMotion))
                            controls.transition(.card(reduceMotion: reduceMotion))
                            // A video on this iPhone: its own sound, even with headphones in.
                            ScreenReadingCard().transition(.card(reduceMotion: reduceMotion))
                            floatingPreview.transition(.card(reduceMotion: reduceMotion))
                        } else {
                            idle.transition(.card(reduceMotion: reduceMotion))
                        }
                        if case .failed(let message) = session.phase {
                            Text(message).font(.footnote).foregroundStyle(Theme.saffron).multilineTextAlignment(.center)
                        }
                    }
                    .padding(20)
                    .readableWidth()
                    // Listening starting or stopping: the card and the orb move into place.
                    .animation(Motion.respecting(reduceMotion, Motion.line), value: session.isActive || session.lyrics != nil)
                }
            }
            .navigationTitle("Capiche Live")
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSettings = true } label: { Image(systemName: "slider.horizontal.3") }
                        .accessibilityLabel("Settings")
                }
            }
            .sheet(isPresented: $showSettings) { CapicheSettingsView() }
            .fullScreenCover(isPresented: $showTranscript) { KaraokeFullView() }
        }
        .onAppear { session.attach(modelContext: modelContext) }
    }

    private var idle: some View {
        @Bindable var settings = settings
        return VStack(spacing: 26) {
            Spacer(minLength: 30)
            VStack(spacing: 10) {
                ListenOrb(level: session.level, isListening: false) {
                    Task { await session.start(captions: true) }
                }
                Text("Tap to listen").font(.footnote.weight(.semibold)).foregroundStyle(Theme.softInk)
            }
            .riseIn()
            VStack(spacing: 8) {
                Text("Understand anything you hear").font(.title2.weight(.semibold)).foregroundStyle(Theme.ink)
                    .multilineTextAlignment(.center)
                Text("Talks, lectures, recitations and videos, written out as they're said and translated. Float it over any app.")
                    .font(.subheadline).foregroundStyle(Theme.softInk).multilineTextAlignment(.center)
            }
            .riseIn(delay: 0.08)
            Button { showSettings = true } label: {
                HStack(spacing: 6) {
                    Text(settings.listeningLanguages.first?.displayName ?? "Any language")
                    Image(systemName: "arrow.right")
                    Text(settings.targetLanguage.displayName)
                }
                .font(.footnote.weight(.semibold))
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(.ultraThinMaterial, in: Capsule())
            }
            .buttonStyle(PressableStyle())
            .foregroundStyle(Theme.ink)
            .riseIn(delay: 0.14)
            Toggle(isOn: $settings.recogniseSingingOnline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sharper captions").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink)
                    Text("Short clips go to our server and its speech services to be written out. We don't keep them.")
                        .font(.caption).foregroundStyle(Theme.softInk)
                }
            }
            .padding(14)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .riseIn(delay: 0.2)
            ScreenReadingCard().riseIn(delay: 0.26)
        }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Button {
                if session.isActive { session.stop() } else { Task { await session.start(captions: true) } }
            } label: {
                Label(session.isActive ? "Stop" : "Listen", systemImage: session.isActive ? "stop.fill" : "waveform")
            }
            .buttonStyle(SecondaryButtonStyle())

            Button { showTranscript = true } label: { Label("Transcript", systemImage: "text.alignleft") }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(session.lyrics?.lines.isEmpty ?? true)

            Button { pip.start() } label: {
                Label(pip.isActive ? "Docked" : "Float", systemImage: "pip.enter")
            }
            .buttonStyle(SecondaryButtonStyle())
        }
    }

    /// The floating window has to be on screen to start; it doubles as its preview.
    private var floatingPreview: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Floating window").font(.caption.weight(.semibold)).foregroundStyle(Theme.softInk)
            if isShown {
                PiPLayerView(controller: pip)
                    .aspectRatio(pip.frameSize.width / pip.frameSize.height, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.08)))
            }
            Text("Tap Float, then switch to YouTube, Instagram or any app. Drag the window anywhere, pinch to resize, or swipe it to the edge to hide it.")
                .font(.caption2).foregroundStyle(Theme.softInk.opacity(0.8))
            if let problem = pip.problem {
                Text(problem).font(.caption).foregroundStyle(Theme.saffron)
            }
        }
    }
}

/// What Capiche hears and what it shows.
struct CapicheSettingsView: View {
    @Environment(UserSettings.self) private var settings
    @Environment(LyricsSession.self) private var session
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var settings = settings
        NavigationStack {
            Form {
                Section {
                    Picker("Spoken in", selection: Binding(
                        get: { settings.listeningLanguages.first ?? .english },
                        set: { first in settings.listeningLanguages = [first] + settings.listeningLanguages.filter { $0 != first } }
                    )) {
                        ForEach(SongLanguage.allCases) { Text($0.displayName).tag($0) }
                    }
                    Picker("Translate into", selection: $settings.targetLanguage) {
                        ForEach(SongLanguage.allCases) { Text($0.displayName).tag($0) }
                    }
                } footer: {
                    Text("Pick the language being spoken for the most accurate captions.")
                }
                Section {
                    Toggle("Sharper captions", isOn: $settings.recogniseSingingOnline)
                } footer: {
                    Text("Writes out what's said more accurately. \(OnlineHearing.disclosure)")
                }
                Section("Show") {
                    Toggle("Original words", isOn: $settings.showOriginal)
                    Toggle("Translation", isOn: $settings.showTranslation)
                    Toggle("In English letters", isOn: $settings.showKaraoke)
                }
                Section {
                    // The font's name in the row, its look just under it: the full list, with
                    // each one drawn, is a tap away.
                    NavigationLink {
                        QuranFontList()
                    } label: {
                        LabeledContent("Quran script", value: settings.quranFont.title)
                    }
                    QuranAyahText(text: settings.quranFont.sample, font: settings.quranFont, size: 20)
                        .foregroundStyle(Theme.ink)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.vertical, 4)
                } header: {
                    Text("Quran")
                } footer: {
                    Text("When the Quran is recited, Capiche Live shows the surah ayah by ayah in the mushaf's script, with a trusted translation (Mufti Taqi Usmani's in English and Urdu).")
                }
                Section {
                    VStack(alignment: .leading) {
                        Text("Background")
                        Slider(value: $settings.pipBackground, in: 0...1) {
                            Text("Background")
                        } minimumValueLabel: {
                            Text("Subtle").font(.caption)
                        } maximumValueLabel: {
                            Text("Bold").font(.caption)
                        }
                    }
                    VStack(alignment: .leading) {
                        Text("Text size")
                        Slider(value: $settings.pipTextScale, in: 0.8...1.6, step: 0.1) {
                            Text("Text size")
                        } minimumValueLabel: {
                            Image(systemName: "textformat.size.smaller")
                        } maximumValueLabel: {
                            Image(systemName: "textformat.size.larger")
                        }
                    }
                } header: {
                    Text("Floating window")
                }
                Section {
                    Link(destination: AppLinks.support) { Label("Help and support", systemImage: "questionmark.circle") }
                    Link(destination: AppLinks.privacy) { Label("Privacy policy", systemImage: "lock.shield") }
                    Link(destination: AppLinks.terms) { Label("Terms of use", systemImage: "doc.text") }
                } footer: {
                    Text("Translations are made by AI and can be wrong. Don't rely on them where a mistake matters, such as medical, legal or safety information.")
                }
                Section {
                    LabeledContent("Version", value: Self.version)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    /// "1.0 (3)": with the build, which testers report bugs against.
    private static var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let short = info["CFBundleShortVersionString"] as? String ?? ""
        guard let build = info["CFBundleVersion"] as? String, !build.isEmpty else { return short }
        return "\(short) (\(build))"
    }
}

/// Every Quran font, each drawing the first ayah of Al-Fatiha: tap one to use it.
private struct QuranFontList: View {
    @Environment(UserSettings.self) private var settings
    @Environment(LyricsSession.self) private var session

    var body: some View {
        List(QuranFont.allCases) { font in
            Button {
                settings.quranFont = font
                session.quranFontChanged()
            } label: {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(font.title).foregroundStyle(Theme.ink)
                        Spacer()
                        if settings.quranFont == font { Image(systemName: "checkmark").foregroundStyle(Theme.saffron) }
                    }
                    QuranAyahText(text: font.sample, font: font, size: 22)
                        .foregroundStyle(Theme.ink)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .padding(.vertical, 6)
            }
        }
        .navigationTitle("Quran script")
        .navigationBarTitleDisplayMode(.inline)
    }
}
