import SwiftUI
import UndersongCore

/// Six screens: languages, a live demo, turning on captions, microphone permission, hearing
/// the words online (the listener's choice), then the trial offer.
struct OnboardingView: View {
    @Environment(UserSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var page = 0
    @State private var showPaywall = false

    var body: some View {
        ZStack {
            GlowBackground()
            TabView(selection: $page) {
                welcome.tag(0)
                LanguagesStep(onNext: { page = 2 }).tag(1)
                DemoStep(onNext: { page = 3 }).tag(2)
                CaptionsStep(onNext: { page = 4 }).tag(3)
                MicrophoneStep(onNext: { page = 5 }).tag(4)
                OnlineHearingStep(onNext: { showPaywall = true }).tag(5)
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .animation(Motion.respecting(reduceMotion, .smooth(duration: 0.45)), value: page)
            .sensoryFeedback(.selection, trigger: page)
        }
        .sheet(isPresented: $showPaywall, onDismiss: { settings.hasOnboarded = true }) {
            PaywallView(reason: .onboarding)
        }
    }

    private var welcome: some View {
        VStack(spacing: 24) {
            Spacer()
            Image(systemName: "waveform.circle.fill")
                .font(.system(size: 96))
                .foregroundStyle(Theme.accent)
                .symbolEffect(.breathe, isActive: !reduceMotion)
                .shadow(color: Theme.rose.opacity(0.6), radius: 30)
                .riseIn()
            Text("UnderSong").font(.system(size: 44, weight: .bold, design: .rounded)).foregroundStyle(Theme.ink)
                .riseIn(delay: 0.1)
            Group {
                Text("Understand every word you sing.")
                    .font(.title3).foregroundStyle(Theme.ink.opacity(0.85)).multilineTextAlignment(.center)
                Text("Translations and karaoke for songs in Urdu, Hindi, Spanish, Arabic, Farsi and more, floating over the apps you already use.")
                    .font(.body).foregroundStyle(Theme.ink.opacity(0.8)).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .riseIn(delay: 0.2)
            Spacer()
            Button("Get started") { page = 1 }.buttonStyle(PrimaryButtonStyle())
                .riseIn(delay: 0.32)
            Spacer().frame(height: 60)
        }
        // The same margins as the screens after it.
        .padding(.horizontal, 28)
        .readableWidth(560)
    }
}

private struct LanguagesStep: View {
    @Environment(UserSettings.self) private var settings
    let onNext: () -> Void

    var body: some View {
        @Bindable var settings = settings
        // Every language doesn't fit on one screen: the chips scroll between the heading and
        // Continue, which stays put (laid out like the captions page, whose Continue works:
        // a page that is itself a scroll view didn't turn when Continue was tapped).
        VStack(alignment: .leading, spacing: 16) {
            Group {
                Text("What do you listen to?").font(.title.bold()).foregroundStyle(Theme.ink)
                    .padding(.top, 24)
                Text("Pick the languages of your music. UnderSong listens for these first.")
                    .foregroundStyle(Theme.softInk)
            }
            .riseIn()
            HStack {
                Text("Translate into").font(.headline).foregroundStyle(Theme.ink)
                Spacer()
                Picker("Translate into", selection: $settings.targetLanguage) {
                    ForEach(SongLanguage.allCases) { lang in
                        Text(lang.nativeName == lang.displayName ? lang.displayName : "\(lang.displayName) · \(lang.nativeName)").tag(lang)
                    }
                }
                .pickerStyle(.menu)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(.ultraThinMaterial, in: Capsule())
            }
            ScrollView {
                FlowChips(all: SongLanguage.allCases.filter { $0 != settings.targetLanguage },
                          selected: settings.listeningLanguages) { lang in
                    if let i = settings.listeningLanguages.firstIndex(of: lang) {
                        settings.listeningLanguages.remove(at: i)
                    } else {
                        settings.listeningLanguages.append(lang)
                    }
                }
                .padding(.bottom, 20)
            }
            .scrollIndicators(.hidden)
            // The list fades out above Continue rather than running under it.
            .mask {
                LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.92),
                                       .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom)
            }
            Button("Continue", action: onNext).buttonStyle(PrimaryButtonStyle())
                .disabled(settings.listeningLanguages.isEmpty)
            Spacer().frame(height: 60)
        }
        .padding(.horizontal, 28)
        .readableWidth(560)
    }
}

struct FlowChips: View {
    let all: [SongLanguage]
    let selected: [SongLanguage]
    let toggle: (SongLanguage) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 10)], spacing: 10) {
            ForEach(all) { lang in
                let on = selected.contains(lang)
                Button { toggle(lang) } label: {
                    VStack(spacing: 2) {
                        Text(lang.nativeName).font(.headline)
                        Text(lang.displayName).font(.caption)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 12)
                    .foregroundStyle(on ? Theme.midnight : Theme.ink)
                    .background {
                        if on {
                            Capsule().fill(Theme.accent).transition(.scale(scale: 0.85).combined(with: .opacity))
                        } else {
                            Capsule().fill(.ultraThinMaterial)
                        }
                    }
                    .animation(Motion.snappy, value: on)
                }
                .buttonStyle(PressableStyle(scale: 0.94))
                .sensoryFeedback(.selection, trigger: on)
            }
        }
    }
}

/// A short original demo verse (written for Undersong, so it's free to bundle) that
/// plays through the card to show what the app does before asking for anything.
private struct DemoStep: View {
    let onNext: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var index = 0
    private let demo: [(String, String, String)] = [
        ("چاندنی رات میں تیری یاد آئی", "chaandni raat mein teri yaad aayi", "In the moonlit night, I thought of you"),
        ("دل نے کہا اب لوٹ آ", "dil ne kaha ab laut aa", "My heart said: come back now"),
        ("ہوا میں تیری خوشبو ہے", "hawa mein teri khushboo hai", "Your fragrance is in the air"),
    ]
    private let timer = Timer.publish(every: 2.6, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 24) {
            Spacer()
            Text("See it in action").font(.title.bold()).foregroundStyle(Theme.ink)
                .riseIn()
            VStack(spacing: 12) {
                let line = demo[index]
                Text(line.0).font(Theme.lyricFont(.nastaliq, size: 28, weight: .semibold))
                    .lineSpacing(Theme.lineSpacing(.nastaliq, size: 28))
                    .foregroundStyle(Theme.ink)
                Text(line.1).font(.system(.title3, design: .rounded).weight(.medium)).foregroundStyle(Theme.accent)
                Text(line.2).font(.system(.body, design: .rounded)).foregroundStyle(Theme.ink.opacity(0.85))
            }
            .id(index)
            // As the card shows a song's lines: each rises out of a soft blur.
            .transition(.line(rising: true, reduceMotion: reduceMotion))
            .multilineTextAlignment(.center)
            .padding(24)
            .frame(maxWidth: .infinity)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Theme.cardCorner))
            .riseIn(delay: 0.1)
            Text("Original · Karaoke · Translation. Turn any layer on or off.")
                .font(.footnote).foregroundStyle(Theme.softInk)
            Spacer()
            Button("Continue", action: onNext).buttonStyle(PrimaryButtonStyle())
            Spacer().frame(height: 60)
        }
        .padding(.horizontal, 28)
        .readableWidth(560)
        .onReceive(timer) { _ in withAnimation(Motion.respecting(reduceMotion, Motion.line)) { index = (index + 1) % demo.count } }
    }
}

/// A video's own captions are the most accurate lyrics: show how to turn them on.
private struct CaptionsStep: View {
    let onNext: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Spacer(minLength: 20)
            Image(systemName: "captions.bubble.fill").font(.system(size: 64)).foregroundStyle(Theme.accent)
                .riseIn()
            Group {
                Text("Turn on captions").font(.title.bold()).foregroundStyle(Theme.ink)
                Text("When a YouTube video has closed captions, UnderSong reads them off the screen and translates them. They're the exact words as sung, so the lyrics are as accurate as they get.")
                    .font(.subheadline).foregroundStyle(Theme.softInk).multilineTextAlignment(.center)
            }
            .riseIn(delay: 0.08)
            ScrollView {
                CaptionsHowToView(compact: true)
                    .padding(18)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Theme.cardCorner))
            }
            Button("Continue", action: onNext).buttonStyle(PrimaryButtonStyle())
            Spacer().frame(height: 60)
        }
        .padding(.horizontal, 28)
        .readableWidth(560)
    }
}

private struct MicrophoneStep: View {
    let onNext: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var asked = false

    var body: some View {
        VStack(spacing: 22) {
            Spacer()
            Image(systemName: "mic.circle.fill").font(.system(size: 80)).foregroundStyle(Theme.accent)
                .symbolEffect(.breathe, isActive: !reduceMotion)
                .riseIn()
            Text("UnderSong listens to the music").font(.title.bold()).foregroundStyle(Theme.ink).multilineTextAlignment(.center)
                .riseIn(delay: 0.08)
            VStack(alignment: .leading, spacing: 14) {
                point("waveform", "It hears the song through the microphone to find it and keep the words in time.").riseIn(delay: 0.14)
                point("lock.shield", "UnderSong doesn't record or keep what it hears. To name a song, Shazam gets a fingerprint of the sound, not the sound itself.").riseIn(delay: 0.19)
                point("stop.circle", "It only listens while you ask it to, and stops when the music stops.").riseIn(delay: 0.24)
                point("headphones", "With headphones the mic can't hear the song. Use Apple Music or paste the lyrics instead.").riseIn(delay: 0.29)
            }
            Spacer()
            Button(asked ? "Continue" : "Allow microphone") {
                if asked { onNext(); return }
                // Just the microphone here. Speech recognition is asked the first time UnderSong
                // listens, and Apple Music only when a song plays through headphones.
                Task {
                    _ = await AudioListener.requestPermission()
                    asked = true
                    onNext()
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            Spacer().frame(height: 60)
        }
        .padding(.horizontal, 28)
        .readableWidth(560)
    }

    private func point(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).foregroundStyle(Theme.saffron).frame(width: 24)
            Text(text).foregroundStyle(Theme.softInk)
        }
    }
}

/// Hearing the sung words online: far clearer than the phone alone, and it sends clips of
/// the music to UnderSong's server and Google, so it's the listener's choice, asked here
/// with what it sends (and changeable in Settings).
private struct OnlineHearingStep: View {
    @Environment(UserSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let onNext: () -> Void

    var body: some View {
        VStack(spacing: 22) {
            Spacer()
            Image(systemName: "waveform.badge.magnifyingglass").font(.system(size: 72)).foregroundStyle(Theme.accent)
                .symbolEffect(.breathe, isActive: !reduceMotion)
                .riseIn()
            Text("Hear every word").font(.title.bold()).foregroundStyle(Theme.ink).multilineTextAlignment(.center)
                .riseIn(delay: 0.08)
            VStack(alignment: .leading, spacing: 14) {
                point("text.quote", "When a video has no captions, UnderSong writes out the words as they're sung. Online, it hears them through the music far more clearly, remixes and mashups too.")
                    .riseIn(delay: 0.14)
                point("network", OnlineHearing.disclosure).riseIn(delay: 0.19)
                point("switch.2", "You can turn this off any time in Settings.").riseIn(delay: 0.24)
            }
            Spacer()
            VStack(spacing: 12) {
                Button("Hear the words online") {
                    settings.recogniseSingingOnline = true
                    onNext()
                }
                .buttonStyle(PrimaryButtonStyle())
                Button("Only on this \(Device.name)") {
                    settings.recogniseSingingOnline = false
                    onNext()
                }
                .buttonStyle(SecondaryButtonStyle())
            }
            Spacer().frame(height: 60)
        }
        .padding(.horizontal, 28)
        .readableWidth(560)
    }

    private func point(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).foregroundStyle(Theme.saffron).frame(width: 24)
            Text(text).foregroundStyle(Theme.softInk).fixedSize(horizontal: false, vertical: true)
        }
    }
}
