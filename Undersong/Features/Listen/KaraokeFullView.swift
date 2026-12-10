import SwiftUI
import UndersongCore

/// The whole song: every line with its transliteration and translation, the current one
/// big and glowing, scrolling along with the song. Scroll freely to read ahead or back;
/// it follows the song again a few seconds later, or at once with "Now".
struct KaraokeFullView: View {
    @Environment(LyricsSession.self) private var session
    @Environment(UserSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// When the listener last scrolled by hand: following pauses for a while after.
    @State private var scrolledAt: Date = .distantPast
    @State private var now = Date()
    @State private var copied = false
    /// Shown under the app's own video player, not as a page of its own: no close button,
    /// and the header sits close to the video.
    var embedded = false

    init(embedded: Bool = false) { self.embedded = embedded }

    /// Every line with its transliteration and translation, for the clipboard.
    private var wholeSong: String {
        let lines = (session.lyrics?.lines ?? []).map(session.display).filter { !$0.text.isEmpty }.map { line in
            [line.text, settings.showKaraoke ? line.transliteration.flatMap { $0 == line.text ? nil : $0 } : nil, line.translation]
                .compactMap { $0 }.joined(separator: "\n")
        }
        let head = [session.shownTitle, session.song?.artist].compactMap { $0 }.joined(separator: " · ")
        return ([head] + lines).joined(separator: "\n\n")
    }

    private var following: Bool { now.timeIntervalSince(scrolledAt) > 6 }
    private var currentIndex: Int? {
        session.position?.isBreak == true ? session.position?.upcomingLineIndex : session.position?.lineIndex
    }

    var body: some View {
        // Read here, for the rows' scroll effect (which runs apart from the view).
        let still = reduceMotion
        ZStack(alignment: .top) {
            GlowBackground()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 26) {
                        header.padding(.top, embedded ? 12 : 70)
                        ForEach(session.lyrics?.lines ?? []) { line in
                            row(session.display(line)).id(line.id)
                                .contentShape(Rectangle())
                                // Lines ease out of view at the edges instead of being cut off.
                                .scrollTransition(.interactive, axis: .vertical) { content, phase in
                                    content
                                        .opacity(phase.isIdentity ? 1 : 0.35)
                                        .scaleEffect(phase.isIdentity || still ? 1 : 0.97)
                                        .blur(radius: phase.isIdentity || still ? 0 : 1.2)
                                }
                                // Out of sync? Tap the line being sung to jump there.
                                .onTapGesture(count: 2) {
                                    session.placeAt(line: line.id)
                                    scrolledAt = .distantPast
                                }
                        }
                        // Captions: the words being said right now, faint, until the clearer
                        // line arrives and takes their place.
                        // Its translation under it, made on the phone as the words come.
                        if session.isCaptions || session.phase == .transcribing, let preview = session.livePreview {
                            VStack(spacing: 6) {
                                Text(preview)
                                    .font(.system(size: 24 * settings.textScale, weight: .regular, design: .rounded))
                                    .foregroundStyle(Theme.softInk.opacity(0.7))
                                if settings.showTranslation, let meaning = session.livePreviewTranslation {
                                    Text(meaning)
                                        .font(.system(size: 17 * settings.textScale, design: .rounded))
                                        .foregroundStyle(Theme.ink.opacity(0.6))
                                }
                            }
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                            .id(Self.liveID)
                            .transition(.reveal(reduceMotion: reduceMotion))
                        }
                        if let credit = session.lyricsCredit {
                            Text(credit).font(.caption).foregroundStyle(Theme.softInk.opacity(0.7)).padding(.top, 12)
                        }
                        // The song, its artist and the video's channel, credited.
                        if let song = session.song {
                            Text("\(song.title) · \(song.artist)").font(.caption).foregroundStyle(Theme.softInk.opacity(0.7))
                        }
                        if let video = session.videoCredit {
                            Text(video).font(.caption).foregroundStyle(Theme.softInk.opacity(0.7))
                        }
                        Color.clear.frame(height: 300)
                    }
                    .padding(.horizontal, 24)
                    .readableWidth(760)
                    // A new line (captions arrive one after another) eases in and the lines
                    // above make room, rather than the whole block jumping at once.
                    .animation(Motion.respecting(reduceMotion, Motion.line), value: session.lyrics?.lines.count)
                }
                .scrollIndicators(.hidden)
                .onScrollPhaseChange { _, phase in
                    if phase == .interacting || phase == .decelerating { scrolledAt = Date(); now = Date() }
                }
                .onChange(of: currentIndex) { _, index in
                    now = Date()
                    guard let index, following else { return }
                    withAnimation(.spring(duration: 0.6)) { proxy.scrollTo(index, anchor: .center) }
                }
                // The words being said keep in view as they come.
                .onChange(of: session.livePreview != nil) { _, live in
                    guard live, following, session.isCaptions || session.phase == .transcribing else { return }
                    withAnimation(.spring(duration: 0.6)) { proxy.scrollTo(Self.liveID, anchor: .center) }
                }
                .onAppear {
                    if let index = currentIndex { proxy.scrollTo(index, anchor: .center) }
                }
                .overlay(alignment: .bottom) {
                    if !following, let index = currentIndex {
                        Button {
                            scrolledAt = .distantPast
                            now = Date()
                            withAnimation(.spring(duration: 0.6)) { proxy.scrollTo(index, anchor: .center) }
                        } label: {
                            Label("Now", systemImage: "arrow.down.to.line")
                        }
                        .buttonStyle(SecondaryButtonStyle())
                        .padding(.bottom, 30)
                        .transition(.card(reduceMotion: reduceMotion))
                    }
                }
                .animation(Motion.respecting(reduceMotion, Motion.line), value: following)
                .animation(Motion.respecting(reduceMotion, Motion.line), value: session.livePreview == nil)
            }
            if !embedded { closeBar }
        }
        // Reading along: keep the screen on while this is open.
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        // Re-check "following" now and then, so it picks the song up again by itself.
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                now = Date()
            }
        }
    }

    private var closeBar: some View {
            HStack {
                Button {
                    UIPasteboard.general.string = wholeSong
                    copied = true
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.headline)
                        .contentTransition(.symbolEffect(.replace))
                        .foregroundStyle(.tint)
                        .padding(12).background(.ultraThinMaterial, in: Circle())
                }
                .buttonStyle(PressableStyle(scale: 0.9))
                .sensoryFeedback(.success, trigger: copied) { _, now in now }
                // The tick stays a moment, then it's ready to copy again.
                .task(id: copied) {
                    guard copied else { return }
                    try? await Task.sleep(for: .seconds(1.6))
                    withAnimation(Motion.snappy) { copied = false }
                }
                .animation(Motion.snappy, value: copied)
                .accessibilityLabel(copied ? "Copied" : "Copy the lyrics with their translation")
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.headline).foregroundStyle(.tint).padding(12).background(.ultraThinMaterial, in: Circle())
                }
                .buttonStyle(PressableStyle(scale: 0.9))
                .accessibilityLabel("Close")
            }
            .padding()
            // Lines scrolling up fade out under the buttons instead of running into them.
            .background(alignment: .top) {
                LinearGradient(colors: [Theme.midnight, Theme.midnight.opacity(0.85), Theme.midnight.opacity(0)],
                               startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea(edges: .top)
                    .allowsHitTesting(false)
            }
    }

    private var header: some View {
        VStack(spacing: 4) {
            Text(session.shownTitle ?? (session.isCaptions ? "Transcript" : "Lyrics")).font(.title3.weight(.semibold)).foregroundStyle(Theme.ink)
            if let artist = session.song?.artist, !artist.isEmpty {
                Text(artist).font(.subheadline).foregroundStyle(Theme.softInk)
            }
            // The language translated into, changed while it plays.
            TranslationLanguageMenu().padding(.top, 6)
            // Captions (and a recitation followed in them) find their own place: no lines to tap.
            if session.isCaptions {
                EmptyView()
            } else if session.lyrics?.isSynced == true {
                Text("Out of time? Double-tap the line being sung.")
                    .font(.caption).foregroundStyle(Theme.softInk.opacity(0.7)).padding(.top, 6)
            } else if session.lyrics != nil {
                Text("These lyrics have no timing. Double-tap the line being sung and UnderSong follows on from it.")
                    .font(.caption).foregroundStyle(Theme.softInk.opacity(0.7)).padding(.top, 6)
            }
        }
        .multilineTextAlignment(.center)
        .padding(.bottom, 20)
    }

    /// The live words' row in the scroll view.
    private static let liveID = "live"

    @ViewBuilder private func row(_ line: LyricLine) -> some View {
        let isBreak = session.position?.isBreak == true
        let current = !isBreak && line.id == session.position?.lineIndex
        let past = line.id < (session.position?.lineIndex ?? -1) || (isBreak && line.id == session.position?.lineIndex)
        VStack(spacing: 8) {
            if settings.showOriginal {
                KaraokeText(line: line,
                            wordIndex: current ? (session.position?.wordIndex ?? -1) : (past ? .max : -1),
                            script: session.script,
                            size: (current ? 30 : 22) * settings.textScale,
                            baseColor: Theme.softInk.opacity(current ? 0.7 : 0.45),
                            litColor: current ? Theme.ink : Theme.softInk)
            }
            if settings.showKaraoke, let t = line.transliteration, t != line.text {
                Text(t).font(.system(size: (current ? 19 : 15) * settings.textScale, weight: .medium, design: .rounded))
                    .foregroundStyle(current ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.softInk.opacity(0.5)))
            }
            if settings.showTranslation, let tr = line.translation {
                Text(tr).font(.system(size: (current ? 18 : 14) * settings.textScale, design: .rounded))
                    .foregroundStyle(Theme.ink.opacity(current ? 0.9 : 0.4))
                    .contentTransition(.opacity)
            }
            // An ayah a talk quoted: where it is in the Quran.
            if let note = line.note, note.hasPrefix("Quran ") {
                Label(note, systemImage: "book")
                    .font(.system(size: 12 * settings.textScale, weight: .medium, design: .rounded))
                    .foregroundStyle(Theme.softInk.opacity(current ? 0.8 : 0.5))
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .scaleEffect(current || reduceMotion ? 1 : 0.96)
        .animation(Motion.respecting(reduceMotion, Motion.line), value: current)
        // A caption line growing or being rewritten in place, and its meaning arriving or
        // catching up: the words blend over rather than snapping.
        .animation(Motion.fade, value: line.text)
        .animation(Motion.fade, value: line.translation)
    }
}
