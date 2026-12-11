import SwiftUI
import UndersongCore

/// The in-app lyrics card: current line large, translation and karaoke under it, next
/// line smaller. Tap a line for actions; long-press to share it as an image.
struct LyricsCardView: View {
    @Environment(UserSettings.self) private var settings
    @Environment(LyricsSession.self) private var session
    @State private var shareLine: LyricLine?
    @State private var showSources = false
    @State private var showCaptionsHowTo = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 14) {
            header
            if let part = session.mashupPart {
                Label("Mashup · song \(part.index) of \(part.count)", systemImage: "music.note.list")
                    .font(.caption.weight(.semibold))
                    .contentTransition(.numericText(value: Double(part.index)))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Theme.saffron.opacity(0.18), in: Capsule())
                    .foregroundStyle(Theme.ink)
                    .help(session.mashupTitles.joined(separator: " · "))
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
                    .animation(Motion.snappy, value: part.index)
            }
            if session.captionsTip { captionsTip }
            if let status = cardStatus, session.currentLine != nil || session.isMusicBreak {
                Text(status)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Theme.softInk)
                    .multilineTextAlignment(.center)
                    .transition(.opacity)
                    .animation(.easeInOut(duration: 0.4), value: status)
            }
            if let pause = session.shownPause {
                Label(pause == .onCall ? "Paused for your call. Listening starts again when it ends, or start screen reading to keep going with your \(Device.name)'s sound."
                                       : "Another app is using the microphone. \(AppBrand.name) will start listening when it's free.",
                      systemImage: pause == .onCall ? "phone.fill" : "mic.slash")
                    .font(.caption)
                    .foregroundStyle(Theme.softInk)
                    .multilineTextAlignment(.center)
                    .transition(.opacity)
            }
            if let line = session.currentLine {
                VStack(spacing: 10) {
                    if settings.showOriginal {
                        KaraokeText(line: line, wordIndex: session.position?.wordIndex ?? -1, script: session.script,
                                    size: 28 * settings.textScale)
                    }
                    if settings.showKaraoke, let t = line.transliteration, t != line.text {
                        Text(t)
                            .font(.system(size: 18 * settings.textScale, weight: .medium, design: .rounded))
                            .foregroundStyle(Theme.accent)
                            .transition(.reveal(reduceMotion: reduceMotion))
                    }
                    if settings.showTranslation {
                        if let tr = line.translation {
                            // The meaning comes into focus under the words when it arrives, and a
                            // better one cross-fades over the first.
                            Text(tr)
                                .font(.system(size: 19 * settings.textScale, weight: .regular, design: .rounded))
                                .foregroundStyle(Theme.ink.opacity(0.88))
                                .transition(.reveal(reduceMotion: reduceMotion))
                        } else if session.isTranslating {
                            TranslatingDots().transition(.opacity)
                        }
                        // The idiom or poetic image behind the line, when there is one (or, for
                        // an ayah a talk quoted, where it is in the Quran).
                        if let note = line.note {
                            Label(note, systemImage: note.hasPrefix("Quran ") ? "book" : "lightbulb")
                                .font(.system(size: 14 * settings.textScale, design: .rounded))
                                .foregroundStyle(Theme.softInk)
                                .labelStyle(NoteLabelStyle())
                                .transition(.reveal(reduceMotion: reduceMotion))
                        }
                    }
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .contentTransition(.opacity)
                .animation(Motion.respecting(reduceMotion, Motion.line), value: line.translation)
                .animation(Motion.fade, value: line.text)
                .id(line.id)
                // Captions and ayahs run long: a line sliding up would pass over the header,
                // so they only come into focus where they are.
                .transition(.line(rising: !session.isCaptions, reduceMotion: reduceMotion))
                .contextMenu {
                    Button("Share this line", systemImage: "square.and.arrow.up") { shareLine = line }
                    Button("Copy", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = [line.text, line.transliteration, line.translation].compactMap { $0 }.joined(separator: "\n")
                    }
                }
                if let next = session.nextLine, !next.text.isEmpty {
                    Text(next.text)
                        .font(Theme.lyricFont(session.script, size: 17 * settings.textScale))
                        .foregroundStyle(Theme.softInk.opacity(0.7))
                        .lineLimit(1)
                        .environment(\.layoutDirection, session.script.isRightToLeft ? .rightToLeft : .leftToRight)
                        .id(next.id)
                        .transition(.line(rising: true, reduceMotion: reduceMotion))
                }
            } else if session.isMusicBreak {
                MusicBreakView(countdown: session.breakCountdown, length: session.breakLength, next: session.nextLine,
                               script: session.script, size: 17 * settings.textScale)
                    .transition(.opacity)
            } else {
                placeholder.transition(.opacity)
            }
            // Captions: the words just said, faint, until the clearer line arrives.
            if let preview = session.livePreview {
                Text(preview)
                    .font(.system(size: 16 * settings.textScale, weight: .regular, design: .rounded))
                    .foregroundStyle(Theme.softInk.opacity(0.65))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .transition(.opacity)
                    .animation(.easeOut(duration: 0.2), value: preview)
                // Its translation, made on the phone as the words come.
                if settings.showTranslation, let meaning = session.livePreviewTranslation {
                    Text(meaning)
                        .font(.system(size: 14 * settings.textScale, design: .rounded))
                        .foregroundStyle(Theme.ink.opacity(0.6))
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .transition(.opacity)
                }
            }
            if session.phase == .following, !session.isCaptions { syncNudger }
            if let source = session.lyricsSource {
                Button { showSources = true } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.seal").imageScale(.small)
                        Text("\(session.isCaptions ? "Captions" : "Lyrics") · \(source.kind.short)"
                             + (session.translationEngine.map { "  ·  \(settings.targetLanguage.displayName) · \($0.label)" } ?? ""))
                    }
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(Theme.softInk.opacity(0.8))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Lyrics and translation sources")
                .popover(isPresented: $showSources) { SourceLadderView().presentationCompactAdaptation(.sheet) }
            }
            // One note at a time: the status line above says more.
            if let note = session.syncNote, cardStatus == nil {
                Label(note, systemImage: "scissors")
                    .font(.caption)
                    .foregroundStyle(Theme.softInk)
                    .transition(.opacity)
                    .animation(Motion.fade, value: note)
            }
            if let error = session.translationError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(Theme.saffron)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Theme.cardCorner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardCorner, style: .continuous).strokeBorder(.white.opacity(0.08)))
        // The card grows and shrinks smoothly as lines, translations and notes come and go.
        .animation(Motion.respecting(reduceMotion, Motion.line), value: session.position?.lineIndex)
        .animation(Motion.respecting(reduceMotion, Motion.line), value: session.isMusicBreak)
        .animation(Motion.fade, value: session.livePreview == nil)
        .animation(Motion.fade, value: session.captionsTip)
        .animation(Motion.fade, value: session.shownPause)
        .sheet(item: $shareLine) { line in ShareCardSheet(line: line, song: session.song, script: session.script) }
        .sheet(isPresented: $showCaptionsHowTo) {
            NavigationStack { CaptionsHowToScreen(showsDone: true) }.presentationDetents([.medium, .large])
        }
    }

    /// The status line, less the captions tip (which has its own box here).
    private var cardStatus: String? {
        session.statusLine == LyricsSession.captionsTipText ? nil : session.statusLine
    }

    /// The video has captions that aren't on: they'd give the exact words.
    private var captionsTip: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("This video has closed captions. Turn them on (CC in the player) and UnderSong uses the exact words as sung.",
                  systemImage: "captions.bubble.fill")
                .font(.footnote.weight(.medium))
                .foregroundStyle(Theme.ink)
            HStack(spacing: 16) {
                Button("Show me how") { showCaptionsHowTo = true }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.saffron)
                Button("Don't remind me") { session.turnOffCaptionsTip() }
                    .font(.footnote)
                    .foregroundStyle(Theme.softInk)
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.saffron.opacity(0.14), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .transition(.card(reduceMotion: reduceMotion))
    }

    /// The song's name gets the width: the choices about it are in one menu, and where the
    /// words come from goes on a line of its own.
    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                // The cover fades in over its placeholder when it arrives.
                AsyncImage(url: session.artworkURL, transaction: Transaction(animation: Motion.fade)) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill().transition(.opacity.combined(with: .scale(scale: 1.1)))
                    } else {
                        RoundedRectangle(cornerRadius: 8).fill(Theme.accent.opacity(0.4))
                            .overlay(Image(systemName: session.isCaptions ? "captions.bubble" : "music.note").foregroundStyle(Theme.ink))
                    }
                }
                .frame(width: 40, height: 40)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.shownTitle ?? session.waitingTitle).font(.headline).foregroundStyle(Theme.ink).lineLimit(2)
                        .contentTransition(.opacity)
                        .animation(Motion.fade, value: session.shownTitle ?? session.waitingTitle)
                    Text(session.captionsLanguages ?? session.song?.artist ?? "Play a song nearby").font(.subheadline).foregroundStyle(Theme.softInk).lineLimit(1)
                        .contentTransition(.opacity)
                        .animation(Motion.fade, value: session.captionsLanguages ?? session.song?.artist)
                    if let video = session.videoCredit {
                        Text(video).font(.caption2).foregroundStyle(Theme.softInk.opacity(0.8)).lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                // The language translated into, at the top where it's always in reach (the
                // small video player can cover the card's foot).
                TranslationLanguageMenu(compact: true)
                if hasSongMenu { songMenu }
            }
            if let credit = session.lyricsCredit { SourceBadge(label: credit) }
        }
    }

    private var offersOtherSongs: Bool { session.song != nil && !session.isCaptions }
    // Nothing in the menu changes with each line: an open menu rebuilt under the finger
    // loses the tap.
    private var hasSongMenu: Bool { offersOtherSongs || session.scriptOptions.count > 1 || hasLines }
    private var hasLines: Bool { !(session.lyrics?.lines.isEmpty ?? true) }

    /// The line on the card, or in a break the last one sung.
    private var lineToShare: LyricLine? {
        session.currentLine ?? session.position.flatMap { session.lyrics?.lines[safe: $0.lineIndex] }.map(session.display)
    }

    /// Share the line as a picture; "Wrong song?" (pick another song it could be, or
    /// translate what's sung instead); and the script to show the lyrics in: Hindi in Urdu
    /// letters, and so on, remembered per song language.
    private var songMenu: some View {
        Menu {
            if hasLines {
                Button("Share this line", systemImage: "square.and.arrow.up") { shareLine = lineToShare }
            }
            if offersOtherSongs {
                Section("Wrong song?") {
                    ForEach(session.alternativeSongs, id: \.stableKey) { option in
                        Button { Task { await session.choose(option) } } label: {
                            Text(option.artist.isEmpty ? option.title : "\(option.title) · \(option.artist)")
                        }
                    }
                    Button { session.translateWhatsSung() } label: {
                        Label("Translate what's sung instead", systemImage: "waveform.and.mic")
                    }
                }
            }
            if session.scriptOptions.count > 1 {
                Section("Show lyrics in") {
                    Picker("Show lyrics in", selection: Binding(get: { session.displayScript },
                                                                set: { session.setDisplayScript($0) })) {
                        ForEach(session.scriptOptions) { option in
                            Text(option == .original ? "Original script" : option.label).tag(option)
                        }
                    }
                    .pickerStyle(.inline)
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.subheadline.weight(.bold))
                .frame(width: 34, height: 34)
                .background(.white.opacity(0.1), in: Circle())
                .foregroundStyle(Theme.softInk)
                .contentShape(Circle())
        }
        .accessibilityLabel("More: share, wrong song, lyrics script")
    }

    /// "Words early / late?" fine-tuning, remembered per song.
    private var syncNudger: some View {
        HStack(spacing: 12) {
            Button { session.nudgeSync(by: -0.25) } label: {
                Label("Later", systemImage: "backward.fill").labelStyle(.iconOnly)
            }
            .accessibilityLabel("Show lyrics later")
            Text(session.syncNudge == 0 ? "Timing" : String(format: "%+.2fs", session.syncNudge))
                .font(.caption.monospacedDigit())
                .foregroundStyle(Theme.softInk)
                // The digits roll to the new timing.
                .contentTransition(.numericText(value: session.syncNudge))
                .animation(Motion.snappy, value: session.syncNudge)
                .onTapGesture(count: 2) { session.nudgeSync(by: -session.syncNudge) }
            Button { session.nudgeSync(by: 0.25) } label: {
                Label("Earlier", systemImage: "forward.fill").labelStyle(.iconOnly)
            }
            .accessibilityLabel("Show lyrics earlier")
        }
        .font(.caption)
        .buttonStyle(.borderless)
        .tint(Theme.softInk)
        .padding(.horizontal, 12).padding(.vertical, 5)
        .background(.white.opacity(0.06), in: Capsule())
    }

    private var placeholder: some View {
        VStack(spacing: 8) {
            if session.phase == .following, cardStatus == nil {
                FindingPlaceView(size: 17 * settings.textScale)
            } else {
                Text(placeholderText).font(.title3.weight(.medium)).foregroundStyle(Theme.softInk)
            }
            if session.phase == .transcribing, !session.isCaptions {
                if !SharedStore.communityLyricsAllowed {
                    HeardLyricsTip()
                } else if settings.useCommunityLyrics {
                    Text("No lyrics found, so UnderSong is translating what it hears.")
                        .font(.footnote).foregroundStyle(Theme.softInk.opacity(0.8)).multilineTextAlignment(.center)
                } else if session.song != nil {
                    Text("UnderSong is translating what it hears. For the real lyrics, look them up on LRCLIB, a free community database. Your phone fetches them, and nothing is stored on our servers.")
                        .font(.footnote).foregroundStyle(Theme.softInk.opacity(0.8)).multilineTextAlignment(.center)
                    Button {
                        Task { await session.lookUpCommunityLyrics() }
                    } label: {
                        if session.isLookingUp { ProgressView() } else { Label("Look up lyrics", systemImage: "text.magnifyingglass") }
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(session.isLookingUp)
                }
            }
        }
        .frame(minHeight: 120)
    }

    private var placeholderText: String {
        if let status = cardStatus { return status }
        if session.shownPause != nil, session.phase == .listening {
            return "Paused for now"
        }
        return switch session.phase {
        case .listening: "Listening for the song…"
        case .loadingLyrics: "Finding the words…"
        case .transcribing: session.isCaptions ? "Listening… words show here as they're said" : "Waiting for the singing…"
        case .following: "Finding your place in the song…"
        case .idle where session.isCaptions: "Stopped before anything was said. Tap Listen to start again."
        default: "♪"
        }
    }
}

struct SourceBadge: View {
    /// Where the words come from: "Lyrics from LRCLIB", "Transcribed by Undersong".
    let label: String
    var body: some View {
        Text(label)
            .font(.caption2.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(.white.opacity(0.1), in: Capsule())
            .foregroundStyle(Theme.softInk)
    }
}

/// The full "most accurate first" ladder, with the step in use ticked and why better
/// steps were skipped.
struct SourceLadderView: View {
    @Environment(LyricsSession.self) private var session

    var body: some View {
        NavigationStack {
            List {
                Section("Lyrics, most accurate first") {
                    ForEach(LyricsSourceKind.allCases, id: \.self) { kind in
                        row(kind.label, used: session.lyricsSource?.kind == kind,
                            detail: session.lyricsSource?.kind == kind ? session.lyricsSource?.name : nil,
                            skipped: (session.lyricsSource?.kind).map { kind < $0 } ?? false)
                    }
                }
                Section("Translation, best first") {
                    ForEach(TranslationEngine.allCases, id: \.self) { engine in
                        row(engine.label, used: session.translationEngine == engine,
                            detail: session.skippedEngines[engine],
                            skipped: (session.translationEngine).map { engine < $0 } ?? false)
                    }
                }
                Section {
                    Text("UnderSong always takes the most accurate source it can find. Even with published lyrics it keeps listening, so shortened or cut versions skip along with the song.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Sources")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
    }

    private func row(_ title: String, used: Bool, detail: String?, skipped: Bool) -> some View {
        HStack {
            Image(systemName: used ? "checkmark.circle.fill" : skipped ? "xmark.circle" : "circle")
                .foregroundStyle(used ? AnyShapeStyle(Theme.saffron) : AnyShapeStyle(.secondary))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(used ? .semibold : .regular)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }
}

/// A note under a lyric: the bulb sits on the first line of the text, not centred on it.
struct NoteLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            configuration.icon.foregroundStyle(Theme.saffron)
            configuration.title
        }
    }
}

/// A translation on its way: three soft dots that rise and fall in turn (still with
/// Reduce Motion on). Plain repeating animations, so nothing is redrawn frame by frame.
struct TranslatingDots: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var up = false

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<3, id: \.self) { i in
                Circle()
                    .fill(Theme.saffron)
                    .frame(width: 7, height: 7)
                    .opacity(reduceMotion ? 0.6 : up ? 0.85 : 0.35)
                    .offset(y: up ? -3 : 0)
                    .animation(.easeInOut(duration: 0.42).repeatForever(autoreverses: true).delay(Double(i) * 0.14), value: up)
            }
        }
        .frame(height: 22)
        .onAppear { if !reduceMotion { up = true } }
        .accessibilityElement()
        .accessibilityLabel("Translating")
    }
}

/// The words are being written out as they're sung (this build has no lyrics library): how
/// to get the best of it. Online hearing hears singing through music far better than the
/// phone's own recogniser, so it's offered here, with what it sends, for the listener to
/// choose.
private struct HeardLyricsTip: View {
    @Environment(UserSettings.self) private var settings

    var body: some View {
        VStack(spacing: 10) {
            if settings.recogniseSingingOnline {
                Text("UnderSong writes out the words as they're sung and translates them. For the exact words, turn on the video's captions (CC).")
                    .font(.footnote).foregroundStyle(Theme.softInk.opacity(0.8)).multilineTextAlignment(.center)
            } else {
                Text("Your \(Device.name) hears singing over music poorly on its own. Hear the words online for much clearer lyrics, or turn on the video's captions (CC).")
                    .font(.footnote).foregroundStyle(Theme.softInk.opacity(0.8)).multilineTextAlignment(.center)
                Button {
                    settings.recogniseSingingOnline = true
                } label: {
                    Label("Hear the words online", systemImage: "waveform.badge.plus")
                }
                .buttonStyle(SecondaryButtonStyle())
                Text(OnlineHearing.disclosure)
                    .font(.caption2).foregroundStyle(Theme.softInk.opacity(0.7)).multilineTextAlignment(.center)
            }
        }
    }
}
