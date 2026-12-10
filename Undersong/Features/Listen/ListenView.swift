import SwiftUI
import UndersongCore

/// Home screen: one big glowing button, then the lyrics card once a song is found.
struct ListenView: View {
    @Environment(LyricsSession.self) private var session
    @Environment(UserSettings.self) private var settings
    @Environment(SubscriptionStore.self) private var subscriptions
    @Environment(UsageStore.self) private var usage
    @Environment(LyricsPiPController.self) private var pip
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showPaste = false

    @State private var showKaraoke = false

    var body: some View {
        NavigationStack {
            ZStack {
                GlowBackground()
                ScrollView {
                    VStack(spacing: 22) {
                        // After a song: how were its lyrics?
                        if let rated = session.songToRate {
                            SongFeedbackCard(song: rated).id(rated.id)
                                .transition(.move(edge: .top).combined(with: .opacity))
                        }
                        if session.isActive || session.lyrics != nil {
                            // Screen reading is optional: offered when the mic is unsure or can't be used
                            // (a call), since it hears the phone's own sound.
                            if !session.isScreenReading, session.needsHelpIdentifying || session.micPause != nil || session.screenReadingStopped {
                                ScreenReadingCard(prompt: true).transition(.card(reduceMotion: reduceMotion))
                            }
                            LyricsCardView().transition(.card(reduceMotion: reduceMotion))
                            controls.transition(.card(reduceMotion: reduceMotion))
                            // Always within reach: it also hears the phone's own sound (calls, headphones).
                            if session.isScreenReading || !(session.needsHelpIdentifying || session.micPause != nil || session.screenReadingStopped) {
                                ScreenReadingCard().transition(.card(reduceMotion: reduceMotion))
                            }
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
                    .animation(Motion.respecting(reduceMotion, Motion.line), value: session.songToRate?.id)
                }
            }
            .navigationTitle("UnderSong")
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showPaste = true } label: { Image(systemName: "text.badge.plus") }
                        .accessibilityLabel("Paste lyrics")
                }
                if !subscriptions.entitlement.isPro {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { session.showPaywall = true } label: {
                            Text("Pro").font(.caption.weight(.bold)).padding(.horizontal, 10).padding(.vertical, 4)
                                .background(Theme.accent, in: Capsule()).foregroundStyle(Theme.midnight)
                        }
                    }
                }
            }
            .sheet(isPresented: $showPaste) { PasteLyricsView() }

            .fullScreenCover(isPresented: $showKaraoke) { KaraokeFullView() }
        }
    }

    private var idle: some View {
        VStack(spacing: 28) {
            Spacer(minLength: 40)
            ListenOrb(level: session.level, isListening: false) {
                Task { await startListening() }
            }
            .riseIn()
            VStack(spacing: 8) {
                Text("Understand every word you sing").font(.title2.weight(.semibold)).foregroundStyle(Theme.ink)
                Text("Play a song out loud, then tap to listen. Watching on this \(Device.name), even with headphones? Listen can read the screen and hear the video's own sound.")
                    .font(.subheadline).foregroundStyle(Theme.softInk).multilineTextAlignment(.center)
            }
            .riseIn(delay: 0.08)
            if !subscriptions.entitlement.isPro {
                let left = usage.freeSongsLeft()
                Text(left > 1 ? "\(left) free songs today, with your rewards" : left == 1 ? "1 free song today" : "Today's free songs are used. Songs in your library are always free.")
                    .font(.footnote).foregroundStyle(Theme.softInk)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    .contentTransition(.numericText(countsDown: true))
                    .animation(Motion.snappy, value: left)
                    .riseIn(delay: 0.16)
            }
        }
    }

    /// Listen also offers screen reading (the title, captions and the phone's own sound),
    /// which is what names a YouTube song most reliably: iOS's sheet opens with Undersong
    /// picked, one tap on Start Broadcast.
    private func startListening() async {
        await session.start()
        if session.isActive, !session.isScreenReading, settings.startScreenReadingWithListen { BroadcastLauncher.open() }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Button {
                if session.isActive { session.stop() } else { Task { await startListening() } }
            } label: {
                Label(session.isActive ? "Stop" : "Listen", systemImage: session.isActive ? "stop.fill" : "waveform")
            }
            .buttonStyle(SecondaryButtonStyle())

            Button { showKaraoke = true } label: { Label("Full lyrics", systemImage: "text.alignleft") }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(session.lyrics?.lines.isEmpty ?? true)

            Button {
                guard subscriptions.entitlement.isPro else { session.showPaywall = true; return }
                pip.start()
            } label: {
                Label(pip.isActive ? "Docked" : "Float", systemImage: "pip.enter")
            }
            .buttonStyle(SecondaryButtonStyle())
        }
    }

    /// The PiP layer must be on screen to start; it doubles as a preview of the floating card.
    private var floatingPreview: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Floating window").font(.caption.weight(.semibold)).foregroundStyle(Theme.softInk)
            PiPLayerView(controller: pip)
                .aspectRatio(pip.frameSize.width / pip.frameSize.height, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.08)))
            Text("Tap Float, then switch to Safari, Instagram or YouTube. Drag the window anywhere, pinch to resize, or swipe it to the edge to hide it.")
                .font(.caption2).foregroundStyle(Theme.softInk.opacity(0.8))
            if let problem = pip.problem {
                Text(problem).font(.caption).foregroundStyle(Theme.saffron)
            }
        }
    }
}

/// The glowing listen button: it breathes, sends soft rings out like sound, gives under
/// the finger, and answers a tap with a tap. Still (no rings, no breathing) with Reduce
/// Motion on.
struct ListenOrb: View {
    let level: Float
    let isListening: Bool
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @State private var breathe = false
    @State private var taps = 0

    var body: some View {
        Button {
            taps += 1
            action()
        } label: {
            ZStack {
                if !reduceMotion && isEnabled { ripples }
                Circle().fill(Theme.accent).frame(width: 180, height: 180)
                    .blur(radius: 40).opacity(breathe ? 0.75 : 0.4)
                    .scaleEffect(1 + CGFloat(level) * 0.4)
                    .animation(.easeOut(duration: 0.15), value: level)
                Circle().fill(Theme.accent).frame(width: 150, height: 150)
                    .shadow(color: Theme.rose.opacity(0.6), radius: 24)
                    .scaleEffect(breathe ? 1.02 : 0.99)
                Image(systemName: "waveform").font(.system(size: 54, weight: .semibold))
                    .foregroundStyle(Theme.midnight)
                    .symbolEffect(.variableColor.iterative, isActive: isListening)
                    .symbolEffect(.bounce, value: taps)
            }
            .frame(width: 220, height: 220)
            .contentShape(Circle())
        }
        .buttonStyle(OrbPressStyle())
        .accessibilityLabel("Listen")
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 2.2).repeatForever(autoreverses: true)) { breathe = true }
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: isListening)
        .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.8), trigger: taps)
    }

    /// Three rings that leave the orb one after another and fade as they widen.
    private var ripples: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            ZStack {
                ForEach(0..<3, id: \.self) { i in
                    let phase = (t / 3.6 + Double(i) / 3).truncatingRemainder(dividingBy: 1)
                    Circle()
                        .strokeBorder(Theme.accent, lineWidth: 1.5)
                        .frame(width: 150, height: 150)
                        .scaleEffect(1 + phase * 0.42)
                        .opacity(0.45 * (1 - phase))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The orb sinks under the finger and springs back up.
private struct OrbPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.93 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.55), value: configuration.isPressed)
    }
}
