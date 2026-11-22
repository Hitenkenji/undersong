import SwiftUI
import UndersongCore

/// Home screen: one big glowing button, then the lyrics card once a song is found.
struct ListenView: View {
    @Environment(LyricsSession.self) private var session
    @Environment(UserSettings.self) private var settings
    @Environment(SubscriptionStore.self) private var subscriptions
    @Environment(UsageStore.self) private var usage
    @Environment(LyricsPiPController.self) private var pip
    @State private var showPaste = false
    @State private var showMashupSongs = false
    @State private var showKaraoke = false

    var body: some View {
        NavigationStack {
            ZStack {
                GlowBackground()
                ScrollView {
                    VStack(spacing: 22) {
                        if session.isActive || session.lyrics != nil {
                            // Screen reading is optional: offered only when the mic is unsure.
                            if !session.isScreenReading, session.needsHelpIdentifying { ScreenReadingCard(prompt: true) }
                            LyricsCardView()
                            controls
                            if session.isScreenReading { ScreenReadingCard() }
                            floatingPreview
                        } else {
                            idle
                        }
                        if case .failed(let message) = session.phase {
                            Text(message).font(.footnote).foregroundStyle(Theme.saffron).multilineTextAlignment(.center)
                        }
                    }
                    .padding(20)
                }
            }
            .navigationTitle("Undersong")
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showPaste = true } label: { Image(systemName: "text.badge.plus") }
                        .accessibilityLabel("Paste lyrics")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showMashupSongs = true } label: { Image(systemName: "music.note.list") }
                        .accessibilityLabel("Songs in this mashup")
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
            .sheet(isPresented: $showMashupSongs) { MashupSongsView() }
            .fullScreenCover(isPresented: $showKaraoke) { KaraokeFullView() }
        }
    }

    private var idle: some View {
        VStack(spacing: 28) {
            Spacer(minLength: 40)
            ListenOrb(level: session.level, isListening: false) {
                Task { await session.start() }
            }
            VStack(spacing: 8) {
                Text("Understand every word you sing").font(.title2.weight(.semibold)).foregroundStyle(Theme.ink)
                Text("Play a song out loud, then tap to listen.\nWith headphones, use Apple Music or paste the lyrics.")
                    .font(.subheadline).foregroundStyle(Theme.softInk).multilineTextAlignment(.center)
            }
            if !subscriptions.entitlement.isPro {
                let left = usage.freeSongsLeft()
                Text(left > 0 ? "1 free song today" : "Today's free song is used. Songs in your library are always free.")
                    .font(.footnote).foregroundStyle(Theme.softInk)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Button {
                if session.isActive { session.stop() } else { Task { await session.start() } }
            } label: {
                Label(session.isActive ? "Stop" : "Listen", systemImage: session.isActive ? "stop.fill" : "waveform")
            }
            .buttonStyle(SecondaryButtonStyle())

            Button { showKaraoke = true } label: { Label("Karaoke", systemImage: "music.mic") }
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
        }
    }
}

/// The glowing listen button. Pulses with the input level.
struct ListenOrb: View {
    let level: Float
    let isListening: Bool
    let action: () -> Void
    @State private var breathe = false

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().fill(Theme.accent).frame(width: 180, height: 180)
                    .blur(radius: 40).opacity(breathe ? 0.75 : 0.4)
                    .scaleEffect(1 + CGFloat(level) * 0.4)
                Circle().fill(Theme.accent).frame(width: 150, height: 150)
                    .shadow(color: Theme.rose.opacity(0.6), radius: 24)
                Image(systemName: "waveform").font(.system(size: 54, weight: .semibold))
                    .foregroundStyle(Theme.midnight)
                    .symbolEffect(.variableColor.iterative, isActive: isListening)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Listen")
        .onAppear {
            withAnimation(.easeInOut(duration: 2.2).repeatForever(autoreverses: true)) { breathe = true }
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: isListening)
    }
}
