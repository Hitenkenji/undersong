import SwiftUI
import UndersongCore

/// Timing a video by hand, in the app's own player, made to feel like a rhythm game: a
/// count-in starts the video from the top, the next line sits big in a card, a ring closes
/// on the Now button as the line comes due (from the song's own spacing), and every tap
/// lands with a burst, a haptic and a combo. A remix sings the lines in its own order, so
/// any line can be picked as the next one, and "No singing" marks the remix's own beat.
/// Slips are cheap to fix: Undo, or Back 5 s, which also takes back the taps since then.
struct TimingView: View {
    @Environment(LyricsSession.self) private var session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let player: YouTubePlayer
    /// Called with where the timed part starts, to play it back from there.
    var onFinished: (TimeInterval?) -> Void = { _ in }

    @State private var countIn: Int?
    @State private var bursts: [TapBurst.Model] = []
    @State private var taps = 0
    @State private var bigTap = false
    @State private var combo = 0
    @State private var lastTapAt: Date?
    @State private var pressed = false
    @State private var pickingLine = false
    @State private var showingGuide = false
    @State private var askingResume = false
    /// The guide opens by itself the first time; the "?" button opens it again.
    @AppStorage("timingGuideSeen") private var guideSeen = false

    var body: some View {
        VStack(spacing: 12) {
            header
            TimelineView(.animation(minimumInterval: 1 / 30, paused: countIn != nil)) { _ in
                let cue = session.timingCue
                VStack(spacing: 14) {
                    cueCard(cue)
                    Spacer(minLength: 0)
                    nowButton(cue)
                }
            }
            controls
            footer
        }
        .padding(.top, 10)
        .overlay { if let countIn { CountInView(number: countIn) } }
        .sheet(isPresented: $pickingLine) { linePicker }
        .sheet(isPresented: $showingGuide, onDismiss: {
            // First time: the video starts once the guide is closed.
            if !guideSeen { guideSeen = true; Task { await begin() } }
        }) { TimingGuide { showingGuide = false } }
        .sensoryFeedback(trigger: taps) { _, _ in bigTap ? .success : .impact(weight: .heavy, intensity: 0.85) }
        .task {
            if guideSeen { await begin() } else { player.pause(); showingGuide = true }
        }
        .confirmationDialog("You timed part of this video before", isPresented: $askingResume, titleVisibility: .visible) {
            if let at = session.timingResumeAt {
                Button("Continue from \(Self.clock(at))") {
                    session.resumeTiming()
                    Task { await startAfterCountIn(from: max(0, at - 4)) }
                }
            }
            Button("Start over") { Task { await startAfterCountIn(from: 0) } }
        }
    }

    // MARK: Parts

    private var sungLines: [(index: Int, line: LyricLine)] {
        (session.lyrics?.lines ?? []).enumerated()
            .filter { !$0.element.text.trimmingCharacters(in: .whitespaces).isEmpty }
            .map { ($0.offset, $0.element) }
    }

    private func text(_ index: Int?) -> String? {
        guard let index, let line = session.lyrics?.lines[safe: index] else { return nil }
        return line.transliteration ?? line.text
    }

    private var header: some View {
        let lines = sungLines
        let position = (lines.firstIndex { $0.index == session.timingNextLine } ?? 0) + 1
        return HStack(spacing: 10) {
            Text("Line \(position) of \(lines.count)")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(Theme.softInk)
            if combo >= 2 {
                Label {
                    Text("×\(combo)").contentTransition(.numericText(value: Double(combo)))
                } icon: {
                    Image(systemName: "flame.fill")
                }
                .font(.caption.weight(.heavy))
                .foregroundStyle(Theme.accent)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Theme.saffron.opacity(0.15), in: Capsule())
                .transition(.scale.combined(with: .opacity))
            }
            Spacer()
            Button { player.pause(); showingGuide = true } label: { Image(systemName: "questionmark") }
                .font(.caption.weight(.semibold))
                .accessibilityLabel("How timing works")
            // Slower makes the moment a line starts easier to catch (the taps keep the video's own time).
            Menu {
                ForEach([1.0, 0.75, 0.5], id: \.self) { rate in
                    Button { setSpeed(rate) } label: {
                        if speed == rate { Label(Self.speedName(rate), systemImage: "checkmark") } else { Text(Self.speedName(rate)) }
                    }
                }
            } label: {
                Label(Self.speedName(speed), systemImage: "tortoise.fill")
            }
            .font(.caption.weight(.semibold))
            .accessibilityLabel("Speed \(Self.speedName(speed))")
            Button { player.state == .playing ? player.pause() : player.play() } label: {
                Image(systemName: player.state == .playing ? "pause.fill" : "play.fill")
            }
            .font(.caption.weight(.semibold))
            .accessibilityLabel(player.state == .playing ? "Pause" : "Play")
        }
        .buttonStyle(.bordered)
        .tint(Theme.softInk)
        .padding(.horizontal)
        .animation(.spring(duration: 0.3), value: combo)
    }

    /// What to do now, in words: the card's label.
    private func prompt(_ cue: (progress: Double, secondsLeft: TimeInterval)?) -> (text: String, hot: Bool) {
        if countIn != nil { return ("GET READY", false) }
        guard let cue else { return (session.timingTaps?.isEmpty ?? true ? "TAP NOW WHEN THIS LINE STARTS" : "TAP WHEN YOU HEAR IT", false) }
        switch cue.progress {
        case ..<0.7: return ("NEXT LINE", false)
        case ..<0.95: return ("GET READY…", true)
        case ..<1.5: return ("NOW!", true)
        default: return (cue.secondsLeft < -4 ? "A BREAK? TAP NO SINGING" : "LISTEN FOR IT", false)
        }
    }

    private func cueCard(_ cue: (progress: Double, secondsLeft: TimeInterval)?) -> some View {
        let label = prompt(cue)
        let next = session.timingNextLine
        let original = next.flatMap { session.lyrics?.lines[safe: $0] }
        return VStack(alignment: .leading, spacing: 8) {
            if let previous = text(session.timingPreviousLine) {
                Label(previous, systemImage: "checkmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(Theme.softInk.opacity(0.7))
                    .lineLimit(1)
            }
            HStack {
                Text(label.text)
                    .font(.caption.weight(.heavy))
                    .tracking(1.2)
                    .foregroundStyle(label.hot ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.softInk))
                Spacer()
                // A long intro: jump to just before the singing.
                if session.timingTaps?.isEmpty ?? true, let intro = session.timingIntroEnd, player.time < intro - 5 {
                    Button("Skip intro") { player.seek(to: intro - 3) }
                        .font(.caption.weight(.semibold))
                        .tint(Theme.saffron)
                }
                Button("Different line") { pickingLine = true }
                    .font(.caption)
                    .tint(Theme.saffron)
            }
            Text(text(next) ?? "")
                .font(.system(size: 26, weight: .bold, design: .rounded))
                .foregroundStyle(Theme.ink)
                .lineLimit(3)
                .minimumScaleFactor(0.6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .id(next)
                .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity))
            if let original, let roman = original.transliteration, roman != original.text {
                Text(original.text).font(.subheadline).foregroundStyle(Theme.softInk).lineLimit(1)
            }
            ApproachBar(progress: cue?.progress)
            if let after = text(lineAfter(next)) {
                Text("then: \(after)").font(.caption).foregroundStyle(Theme.softInk.opacity(0.7)).lineLimit(1)
            }
        }
        .padding(18)
        // The whole card is a NOW button too: a bigger target, right where the eyes are.
        .contentShape(RoundedRectangle(cornerRadius: Theme.cardCorner))
        .onTapGesture { if countIn == nil { pressed = true; tap(); Task { try? await Task.sleep(for: .milliseconds(120)); pressed = false } } }
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Theme.cardCorner))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.cardCorner)
                .strokeBorder(Theme.accent, lineWidth: label.hot ? 2 : 0)
                .opacity(label.hot ? 1 : 0)
        )
        .shadow(color: Theme.saffron.opacity(label.hot ? 0.35 : 0), radius: 18)
        .padding(.horizontal)
        .animation(.spring(duration: 0.35), value: next)
    }

    private func lineAfter(_ index: Int?) -> Int? {
        guard let index else { return nil }
        return sungLines.first { $0.index > index }?.index
    }

    private func nowButton(_ cue: (progress: Double, secondsLeft: TimeInterval)?) -> some View {
        let progress = cue?.progress ?? 0
        let due = cue != nil && progress >= 0.95 && progress < 1.5
        return ZStack {
            // The approach ring: closes on the button as the line comes due.
            if let cue, cue.progress < 1.5 {
                Circle()
                    .strokeBorder(Theme.accent, lineWidth: 4)
                    .frame(width: 112, height: 112)
                    .scaleEffect(1 + 0.8 * max(0, 1 - cue.progress))
                    .opacity(min(1, 0.25 + cue.progress))
            }
            Circle()
                .fill(RadialGradient(colors: [Theme.saffron, Theme.rose], center: .topLeading, startRadius: 10, endRadius: 140))
                .frame(width: 112, height: 112)
                .shadow(color: Theme.saffron.opacity(due ? 0.8 : 0.35), radius: due ? 26 : 12)
            Text("NOW")
                .font(.system(size: 30, weight: .black, design: .rounded))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
            ForEach(bursts) { burst in TapBurst(model: burst, reduceMotion: reduceMotion) }
        }
        .frame(width: 180, height: 150)
        .scaleEffect(pressed ? 0.88 : due && !reduceMotion ? 1.06 : 1)
        .animation(.spring(response: 0.18, dampingFraction: 0.5), value: pressed)
        .animation(.easeInOut(duration: 0.25), value: due)
        .contentShape(Circle())
        // Counts on touch-down, not release: a tap is timed the moment the finger lands.
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in if !pressed { pressed = true; tap() } }
                .onEnded { _ in pressed = false }
        )
        .accessibilityElement()
        .accessibilityLabel("Now")
        .accessibilityHint("Tap as the line starts")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { tap() }
        .disabled(countIn != nil)
    }

    private var controls: some View {
        HStack(spacing: 10) {
            // Missed a line: back 5 s, and the taps since then are taken back too.
            Button { back5() } label: { Label("Back 5 s", systemImage: "gobackward.5") }
                .accessibilityLabel("Back 5 seconds")
            Button { session.undoTap() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                .disabled(session.timingTaps?.isEmpty ?? true)
            Button { session.tapBeat() } label: { Label("No singing", systemImage: "music.note") }
        }
        .buttonStyle(.bordered)
        .tint(Theme.softInk)
        .font(.subheadline)
    }

    private var footer: some View {
        let lineTaps = session.timingTaps?.filter { !$0.isBeat }.count ?? 0
        return HStack {
            Button("Cancel", role: .cancel) { setSpeed(1); session.cancelTiming(); player.play() }
            Spacer()
            Text(lineTaps == 1 ? "1 line timed" : "\(lineTaps) lines timed")
                .font(.caption.monospacedDigit())
                .foregroundStyle(Theme.softInk)
                .contentTransition(.numericText(value: Double(lineTaps)))
                .animation(.default, value: lineTaps)
            Spacer()
            Button("Done") { setSpeed(1); Task { onFinished(await session.finishTiming()) } }
                .fontWeight(.semibold)
                .disabled(lineTaps < 3)
        }
        .tint(Theme.saffron)
        .padding(.horizontal)
        .padding(.bottom, 8)
    }

    private var linePicker: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List(sungLines, id: \.index) { item in
                    Button {
                        session.setNextTimingLine(item.index)
                        pickingLine = false
                    } label: {
                        HStack {
                            Text(item.line.transliteration ?? item.line.text)
                                .foregroundStyle(item.index == session.timingNextLine ? Theme.saffron : Theme.ink)
                            Spacer()
                            if session.timingTaps?.contains(where: { $0.lyricTime == item.line.start }) == true {
                                Image(systemName: "checkmark").foregroundStyle(Theme.softInk)
                            }
                        }
                    }
                    .id(item.index)
                }
                .onAppear { if let next = session.timingNextLine { proxy.scrollTo(next, anchor: .center) } }
            }
            .navigationTitle("Which line is next?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { pickingLine = false } } }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: Actions

    /// A saved timing of this video: ask whether to pick it up. Otherwise from the top.
    private func begin() async {
        if session.timingResumeAt != nil { player.pause(); askingResume = true } else { await startAfterCountIn(from: 0) }
    }

    static func clock(_ t: TimeInterval) -> String { String(format: "%d:%02d", Int(t) / 60, Int(t) % 60) }

    /// From `start`, after a 3-2-1, so the first line is never missed.
    private func startAfterCountIn(from start: TimeInterval) async {
        player.pause()
        player.seek(to: start)
        for n in [3, 2, 1] {
            withAnimation(.spring(duration: 0.3)) { countIn = n }
            try? await Task.sleep(for: .milliseconds(700))
        }
        withAnimation { countIn = nil }
        player.play()
    }

    @State private var speed: Double = 1

    static func speedName(_ rate: Double) -> String { rate == 1 ? "1×" : rate == 0.75 ? "0.75×" : "0.5×" }

    private func setSpeed(_ rate: Double) {
        speed = rate
        player.setRate(rate)
        session.embeddedPlaybackRate = rate
    }

    private func back5() {
        let to = max(0, player.time - 5)
        player.seek(to: to)
        session.rewindTiming(to: to)
        combo = 0
    }

    private func tap() {
        let cue = session.timingCue
        let before = session.timingTaps?.count ?? 0
        session.tapLine()
        guard (session.timingTaps?.count ?? 0) > before else { return }
        let now = Date()
        combo = lastTapAt.map { now.timeIntervalSince($0) < 15 } == true ? combo + 1 : 1
        lastTapAt = now
        let label: String
        let big: Bool
        if let cue, abs(cue.secondsLeft) <= 0.35 { label = "Perfect!"; big = true }
        else if combo > 0, combo.isMultiple(of: 10) { label = "×\(combo) combo!"; big = true }
        else if let cue, abs(cue.secondsLeft) <= 0.8 { label = "Great!"; big = false }
        else { label = combo >= 3 ? "×\(combo)" : "+1"; big = false }
        bigTap = big
        taps += 1
        let burst = TapBurst.Model(label: label, big: big, seed: taps)
        bursts.append(burst)
        Task {
            try? await Task.sleep(for: .milliseconds(950))
            bursts.removeAll { $0.id == burst.id }
        }
    }
}

// MARK: - Pieces

/// The bar under the next line: fills as the line comes due, glows when it's time.
private struct ApproachBar: View {
    let progress: Double?

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.ink.opacity(0.12))
                if let progress {
                    Capsule()
                        .fill(Theme.accent)
                        .frame(width: geo.size.width * min(1, max(0.04, progress)))
                        .shadow(color: Theme.saffron.opacity(progress >= 0.95 ? 0.9 : 0), radius: 6)
                }
            }
        }
        .frame(height: 6)
        .opacity(progress == nil ? 0.4 : 1)
    }
}

/// One tap's reward: a ripple, sparks flying out, and a word floating up.
struct TapBurst: View {
    struct Model: Identifiable {
        let id = UUID()
        var label: String
        var big: Bool
        var seed: Int
    }

    let model: Model
    var reduceMotion = false
    @State private var t: CGFloat = 0

    var body: some View {
        let sparks = model.big ? 16 : 10
        let reach: CGFloat = model.big ? 95 : 70
        ZStack {
            Circle()
                .strokeBorder(Theme.saffron, lineWidth: 5 * (1 - t) + 1)
                .frame(width: 112, height: 112)
                .scaleEffect(1 + (model.big ? 1.1 : 0.7) * t)
                .opacity(Double(1 - t))
            if model.big {
                Circle()
                    .strokeBorder(Theme.rose, lineWidth: 3)
                    .frame(width: 112, height: 112)
                    .scaleEffect(1 + 0.45 * t)
                    .opacity(Double(1 - t))
            }
            if !reduceMotion {
                ForEach(0..<sparks, id: \.self) { i in
                    let angle = Double(i) / Double(sparks) * 2 * .pi + Double(model.seed % 5) * 0.31
                    let distance = reach + CGFloat((i * 37 + model.seed * 11) % 28)
                    Image(systemName: i.isMultiple(of: 3) ? "sparkle" : "circle.fill")
                        .font(.system(size: i.isMultiple(of: 3) ? (model.big ? 16 : 12) : 6))
                        .foregroundStyle(i.isMultiple(of: 2) ? Theme.saffron : Theme.rose)
                        .offset(x: CGFloat(cos(angle)) * distance * t, y: CGFloat(sin(angle)) * distance * t)
                        .scaleEffect(1 - 0.5 * t)
                        .opacity(Double(1 - t))
                }
            }
            Text(model.label)
                .font(.system(size: model.big ? 26 : 20, weight: .black, design: .rounded))
                .foregroundStyle(Theme.accent)
                .shadow(color: Theme.saffron.opacity(0.6), radius: 6)
                .offset(y: -78 - 36 * t)
                .scaleEffect(0.7 + 0.5 * t)
                .opacity(Double(1 - t * t))
        }
        .allowsHitTesting(false)
        .onAppear { withAnimation(.easeOut(duration: 0.9)) { t = 1 } }
    }
}

/// 3, 2, 1 over the timing screen before the video starts.
private struct CountInView: View {
    let number: Int

    var body: some View {
        Text("\(number)")
            .font(.system(size: 96, weight: .black, design: .rounded))
            .foregroundStyle(Theme.accent)
            .shadow(color: Theme.saffron.opacity(0.6), radius: 20)
            .id(number)
            .transition(.scale(scale: 1.8).combined(with: .opacity))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.midnight.opacity(0.55))
            .allowsHitTesting(false)
    }
}

/// After Done: what the timing earned, with a burst of confetti.
struct TimingRewardCard: View {
    let reward: TimingReward
    let isPro: Bool
    var onClose: () -> Void

    @State private var shown = false

    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                if shown {
                    TapBurst(model: .init(label: "", big: true, seed: 3))
                    TapBurst(model: .init(label: "", big: true, seed: 8))
                }
                Image(systemName: reward.offBeat ? "metronome" : "sparkles")
                    .font(.system(size: 30, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 64, height: 64)
                    .background(Circle().fill(Theme.accent))
                    .scaleEffect(shown ? 1 : 0.3)
            }
            .frame(height: 70)
            Text(title)
                .font(.title3.weight(.heavy))
                .foregroundStyle(Theme.ink)
            Text(message)
                .font(.footnote)
                .foregroundStyle(Theme.softInk)
                .multilineTextAlignment(.center)
            if reward.agreedEarned > 0 {
                Label("Matched another listener! It plays for everyone now. +\(reward.agreedEarned) more", systemImage: "person.2.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.saffron)
                    .transition(.scale.combined(with: .opacity))
            }
            if let rank = reward.rank {
                rankRow(rank)
            }
            Button("Nice!", action: onClose)
                .buttonStyle(.borderedProminent)
                .tint(Theme.saffron)
        }
        .padding(18)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Theme.cardCorner))
        .padding(.horizontal)
        .padding(.top, 10)
        .animation(.spring(duration: 0.4), value: reward.agreedEarned)
        .onAppear { withAnimation(.spring(response: 0.45, dampingFraction: 0.55)) { shown = true } }
        .sensoryFeedback(.success, trigger: shown)
    }

    private var title: String {
        if reward.offBeat { return "Almost!" }
        if reward.earned > 0, !isPro { return reward.earned == 1 ? "+1 free song!" : "+\(reward.earned) free songs!" }
        return "Thank you!"
    }

    private var message: String {
        if reward.offBeat {
            return "Those taps didn't follow the song's rhythm, so this timing stays on your phone. Try again, tapping right as each line starts."
        }
        if reward.tooShort {
            return "Saved for you. Time at least 8 lines over a minute to share it and earn free songs."
        }
        let shared = "Your timing is shared. When another listener's matches, it plays right for everyone."
        if reward.capped { return shared + " Rewards: once per video, up to 3 videos a day." }
        if isPro { return shared }
        return shared + " You have \(reward.bonusSongs) reward song\(reward.bonusSongs == 1 ? "" : "s") (up to 2 a day, after your free one)."
    }

    private func rankRow(_ rank: String) -> some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "medal.fill").foregroundStyle(Theme.accent)
                Text(rank).font(.subheadline.weight(.bold)).foregroundStyle(Theme.ink)
                if reward.newRank != nil {
                    Text("NEW").font(.caption2.weight(.heavy)).foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Theme.rose, in: Capsule())
                }
            }
            if let next = reward.nextRankAt, let title = ContributorRewards.ranks.first(where: { $0.count == next })?.title {
                let previous = ContributorRewards.ranks.last { $0.count <= reward.videosTimed }?.count ?? 0
                ProgressView(value: Double(reward.videosTimed - previous), total: Double(max(1, next - previous)))
                    .tint(Theme.saffron)
                    .frame(maxWidth: 220)
                Text("\(next - reward.videosTimed) more video\(next - reward.videosTimed == 1 ? "" : "s") to \(title)")
                    .font(.caption)
                    .foregroundStyle(Theme.softInk)
            }
        }
    }
}

/// How timing works, in five short pages with a moving picture each: shown before the first
/// timing, and from the "?" button any time.
struct TimingGuide: View {
    var onDone: () -> Void
    @State private var page = 0

    private struct Page { var symbol: String; var title: String; var text: String }
    private let pages: [Page] = [
        Page(symbol: "music.note.list", title: "Fix the lyrics for this video",
             text: "Remixes and edited uploads move the words around. Tap along once and the lyrics play in time here, and for everyone after you."),
        Page(symbol: "hand.tap.fill", title: "Tap NOW as each line starts",
             text: "The next line is in the big card. The moment the singer starts it, tap NOW, or the card itself. A ring closes on the button when the line is about due."),
        Page(symbol: "arrow.uturn.backward", title: "Slipped? No problem",
             text: "Missed a line? Back 5 s rewinds the video and takes back the taps since then. Undo takes back just the last tap. The tortoise slows the song to 0.75× or 0.5× so it's easier to catch."),
        Page(symbol: "shuffle", title: "When the remix jumps",
             text: "If the singer jumps to another line, tap Different line and pick it. When there's only beat, tap No singing."),
        Page(symbol: "gift.fill", title: "Earn free songs",
             text: "Time 8 lines or more over a minute: +1 free song. When another listener's timing matches yours, +1 more. Climb from First beat to Maestro."),
    ]

    var body: some View {
        VStack(spacing: 20) {
            TabView(selection: $page) {
                ForEach(pages.indices, id: \.self) { i in
                    VStack(spacing: 18) {
                        GuidePicture(page: i, symbol: pages[i].symbol)
                        Text(pages[i].title)
                            .font(.title2.weight(.bold))
                            .foregroundStyle(Theme.ink)
                            .multilineTextAlignment(.center)
                        Text(pages[i].text)
                            .font(.body)
                            .foregroundStyle(Theme.softInk)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.horizontal, 28)
                    .tag(i)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            Button {
                if page < pages.count - 1 { withAnimation { page += 1 } } else { onDone() }
            } label: {
                Text(page < pages.count - 1 ? "Next" : "Let's go").font(.headline).frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.saffron)
            .padding(.horizontal, 28)
            Button("Skip", action: onDone)
                .font(.footnote)
                .tint(Theme.softInk)
                .opacity(page < pages.count - 1 ? 1 : 0)
        }
        .padding(.vertical, 24)
        .background(Theme.background.ignoresSafeArea())
        .presentationDetents([.large])
        .sensoryFeedback(.selection, trigger: page)
    }
}

/// The guide's moving pictures. Page 2 shows the real thing: the ring closing on NOW and
/// the burst when it's tapped.
private struct GuidePicture: View {
    let page: Int
    let symbol: String
    @State private var demo = 0

    var body: some View {
        ZStack {
            Circle().fill(Theme.saffron.opacity(0.12)).frame(width: 170, height: 170)
            if page == 1 {
                TimelineView(.animation) { context in
                    // A 2-second loop: the ring closes, then the tap lands.
                    let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2) / 2
                    ZStack {
                        Circle()
                            .strokeBorder(Theme.accent, lineWidth: 4)
                            .frame(width: 92, height: 92)
                            .scaleEffect(1 + 0.8 * max(0, 1 - phase / 0.8))
                            .opacity(phase < 0.85 ? 1 : 0)
                        Circle()
                            .fill(RadialGradient(colors: [Theme.saffron, Theme.rose], center: .topLeading, startRadius: 8, endRadius: 110))
                            .frame(width: 92, height: 92)
                            .scaleEffect(phase > 0.8 && phase < 0.9 ? 0.88 : 1)
                        Text("NOW").font(.system(size: 24, weight: .black, design: .rounded)).foregroundStyle(.white)
                    }
                    .onChange(of: phase > 0.8) { _, tapped in if tapped { demo += 1 } }
                }
                ForEach([demo], id: \.self) { n in
                    if n > 0 { TapBurst(model: .init(label: "Perfect!", big: true, seed: n)).scaleEffect(0.8) }
                }
            } else {
                Image(systemName: symbol)
                    .font(.system(size: 64, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .symbolEffect(.bounce, value: page)
            }
        }
        .frame(height: 200)
    }
}
