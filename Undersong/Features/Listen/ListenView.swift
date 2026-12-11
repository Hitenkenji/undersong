import SwiftUI
import UIKit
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
                Text(left == 0 ? "Today's free songs are used. Songs in your library are always free."
                     : "\(left) free song\(left == 1 ? "" : "s") left today\(usage.bonusSongs > 0 ? ", with your rewards" : "")")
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
        RippleRings(colors: [UIColor(Theme.saffron), UIColor(Theme.rose)], diameter: 150, spread: 1.42, period: 3.6)
            .frame(width: 220, height: 220)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The orb's rings, drawn and moved by Core Animation, which runs them outside the app:
/// redrawn by SwiftUI thirty times a second they kept an idle screen at 40% CPU; this way
/// they cost next to nothing.
private struct RippleRings: UIViewRepresentable {
    let colors: [UIColor]
    let diameter: CGFloat
    let spread: CGFloat
    let period: CFTimeInterval

    func makeUIView(context: Context) -> RippleView {
        RippleView(colors: colors, diameter: diameter, spread: spread, period: period)
    }

    func updateUIView(_ view: RippleView, context: Context) {}

    final class RippleView: UIView {
        private let gradient = CAGradientLayer()
        private let replicator = CAReplicatorLayer()
        private let ring = CAShapeLayer()
        private let spread: CGFloat
        private let period: CFTimeInterval

        init(colors: [UIColor], diameter: CGFloat, spread: CGFloat, period: CFTimeInterval) {
            self.spread = spread
            self.period = period
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            backgroundColor = .clear
            // One ring, copied three times a third of a period apart, shows the gradient
            // through it (the orb's own saffron to rose).
            ring.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
            ring.path = UIBezierPath(ovalIn: ring.bounds.insetBy(dx: 0.75, dy: 0.75)).cgPath
            ring.fillColor = nil
            ring.strokeColor = UIColor.white.cgColor
            ring.lineWidth = 1.5
            ring.opacity = 0
            replicator.instanceCount = 3
            replicator.instanceDelay = period / 3
            replicator.addSublayer(ring)
            gradient.colors = colors.map(\.cgColor)
            gradient.startPoint = CGPoint(x: 0, y: 0.5)
            gradient.endPoint = CGPoint(x: 1, y: 0.5)
            gradient.mask = replicator
            layer.addSublayer(gradient)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            gradient.frame = bounds
            replicator.frame = bounds
            ring.position = CGPoint(x: bounds.midX, y: bounds.midY)
            CATransaction.commit()
        }

        /// Started when on screen, taken off when not.
        override func didMoveToWindow() {
            super.didMoveToWindow()
            ring.removeAnimation(forKey: "ripple")
            guard window != nil else { return }
            let widen = CABasicAnimation(keyPath: "transform.scale")
            widen.fromValue = 1
            widen.toValue = spread
            widen.timingFunction = CAMediaTimingFunction(name: .easeOut)
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.45
            fade.toValue = 0
            let ripple = CAAnimationGroup()
            ripple.animations = [widen, fade]
            ripple.duration = period
            ripple.repeatCount = .infinity
            ripple.isRemovedOnCompletion = false
            ring.add(ripple, forKey: "ripple")
        }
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
