import SwiftUI
import UndersongCore

/// What the floating PiP window shows. Two shapes:
/// - Card: current line large, translation and karaoke under it, next line faded.
/// - Strip: a thin bar with just the current line and its translation, for watching
///   YouTube or anything else with the least covered.
struct PiPCardView: View {
    let title: String
    let current: LyricLine?
    let next: LyricLine?
    let position: LyricsTracker.Position?
    let script: Script
    let phase: LyricsSession.Phase
    let micPause: LyricsSession.MicPause?
    let isBreak: Bool
    /// Tiny "which source" label, e.g. "Synced · Apple".
    let sourceChip: String?
    let breakCountdown: TimeInterval?
    var breakLength: TimeInterval?
    /// What Undersong is doing right now, in a few words (see `LyricsSession.statusLine`).
    var status: String?
    let mashupPart: (index: Int, count: Int)?
    /// Where Undersong thinks the video is ("2:04 / 5:33"), to compare with the player.
    var time: String?
    /// Whether the lyrics are confirmed as this recording's.
    var check: LyricsSession.LyricsCheck?
    /// "Lyrics from LRCLIB" / "Transcribed by Undersong", small at the bottom of the card.
    var credit: String?
    /// Captions: the words just said, before their clearer line arrives.
    var preview: String?
    /// Captions (Capiche): what's said is written out, not a song translated.
    var captions = false
    let settings: UserSettings

    private var scale: CGFloat { settings.pipTextScale }

    var body: some View {
        ZStack {
            background
            switch settings.pipLayout {
            case .card: card
            case .strip: strip
            }
        }
        .environment(\.layoutDirection, .leftToRight)
    }

    // MARK: Card

    private var card: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: micPause == .onCall ? "phone.fill" : "waveform").font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Theme.accent)
                Text(title).font(.system(size: 11, weight: .semibold, design: .rounded)).lineLimit(1)
                    .foregroundStyle(secondary)
                Spacer()
                if let mashupPart {
                    chip("Mashup \(mashupPart.index)/\(mashupPart.count)")
                }
                if let time {
                    Text(time).font(.system(size: 10, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(secondary)
                }
                if let check { checkChip(check) } else if let sourceChip { chip(sourceChip) }
            }
            Spacer(minLength: 0)
            if let current {
                if settings.showOriginal {
                    KaraokeText(line: current, wordIndex: position?.wordIndex ?? -1, script: script,
                                size: 20 * scale, baseColor: textColor.opacity(0.55), litColor: textColor)
                        .lineLimit(2)
                        .minimumScaleFactor(0.5)
                }
                if settings.showKaraoke, let t = current.transliteration, t != current.text {
                    Text(t).font(.system(size: 13 * scale, weight: .medium, design: .rounded))
                        .foregroundStyle(Theme.saffron.opacity(0.95)).lineLimit(1).minimumScaleFactor(0.6)
                }
                if settings.showTranslation, let tr = current.translation {
                    Text(tr).font(.system(size: 14 * scale, weight: .regular, design: .rounded))
                        .foregroundStyle(textColor.opacity(0.9))
                        .lineLimit(2).minimumScaleFactor(0.6)
                }
            } else if isBreak {
                MusicBreakView(countdown: breakCountdown, length: breakLength, next: next, script: script, size: 15 * scale,
                               color: textColor.opacity(0.8), at: Date())
            } else if phase == .following, status == nil {
                FindingPlaceView(size: 14 * scale, color: secondary, at: Date())
            } else {
                Text(placeholder).font(.system(size: 16, weight: .medium, design: .rounded))
                    .foregroundStyle(secondary)
            }
            Spacer(minLength: 0)
            if !isBreak, let next, !next.text.isEmpty, scale < 1.3 {
                Text(next.text).font(Theme.lyricFont(script, size: 11))
                    .foregroundStyle(secondary.opacity(0.7)).lineLimit(1)
            } else if let preview {
                Text(preview).font(.system(size: 11 * scale, weight: .regular, design: .rounded))
                    .foregroundStyle(secondary.opacity(0.7)).lineLimit(1).truncationMode(.head)
            }
            if let credit, current != nil || isBreak {
                Text(credit).font(.system(size: 8, weight: .medium, design: .rounded))
                    .foregroundStyle(secondary.opacity(0.55)).lineLimit(1)
            }
        }
        .multilineTextAlignment(.center)
        .padding(14)
    }

    // MARK: Strip

    private var strip: some View {
        VStack(spacing: 2) {
            if let current {
                if settings.showOriginal {
                    KaraokeText(line: current, wordIndex: position?.wordIndex ?? -1, script: script,
                                size: 17 * scale, baseColor: textColor.opacity(0.55), litColor: textColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.45)
                } else if settings.showKaraoke, let t = current.transliteration {
                    Text(t).font(.system(size: 16 * scale, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.saffron).lineLimit(1).minimumScaleFactor(0.45)
                }
                if settings.showTranslation, let tr = current.translation {
                    Text(tr).font(.system(size: 13 * scale, weight: .regular, design: .rounded))
                        .foregroundStyle(textColor.opacity(0.9))
                        .lineLimit(1).minimumScaleFactor(0.45)
                } else if settings.showOriginal, settings.showKaraoke, let t = current.transliteration, t != current.text {
                    Text(t).font(.system(size: 12 * scale, weight: .medium, design: .rounded))
                        .foregroundStyle(Theme.saffron.opacity(0.95)).lineLimit(1).minimumScaleFactor(0.45)
                }
            } else if isBreak {
                HStack(spacing: 10) {
                    BreakDots(fill: breakFill, size: 10 * scale)
                    if let next, !next.text.isEmpty, (breakCountdown ?? 0) < 8 {
                        Text(next.text).font(Theme.lyricFont(script, size: 13 * scale)).lineLimit(1).minimumScaleFactor(0.5)
                            .opacity(0.45)
                    } else {
                        Text(MusicBreakView.label).font(.system(size: 12 * scale, weight: .medium, design: .rounded)).italic()
                            .lineLimit(1).minimumScaleFactor(0.5)
                    }
                }
                .foregroundStyle(textColor.opacity(0.8))
            } else {
                Text(placeholder).font(.system(size: 14, weight: .medium, design: .rounded))
                    .foregroundStyle(secondary).lineLimit(1)
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topTrailing) {
            if time != nil || check != nil {
                HStack(spacing: 4) {
                    if let time { Text(time) }
                    if let check { Image(systemName: check.symbol).foregroundStyle(check.color) }
                }
                .font(.system(size: 8, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(secondary)
                .padding(.top, 3).padding(.trailing, 6)
            }
        }
    }

    // MARK: Pieces

    private func chip(_ text: String) -> some View {
        Text(text).font(.system(size: 9, weight: .semibold))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(.white.opacity(0.12), in: Capsule())
            .foregroundStyle(secondary)
    }

    private func checkChip(_ check: LyricsSession.LyricsCheck) -> some View {
        HStack(spacing: 3) {
            Image(systemName: check.symbol).foregroundStyle(check.color)
            Text(check.label)
        }
        .font(.system(size: 9, weight: .semibold))
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(.white.opacity(0.12), in: Capsule())
        .foregroundStyle(secondary)
    }

    private var breakFill: Double {
        guard let breakCountdown else { return 0 }
        let total = max(1, breakLength ?? max(breakCountdown, 6))
        return min(1, max(0, 1 - breakCountdown / total))
    }

    private var placeholder: String {
        if let status { return status }
        if micPause == .onCall { return "Paused for your call" }
        if micPause == .busy { return "Waiting for the microphone…" }
        return switch phase {
        case .listening: title.hasSuffix("?") ? "Checking the song…" : title.contains("finding") ? "Finding the song…" : "Listening…"
        case .loadingLyrics: "Finding the words…"
        case .transcribing: captions ? "Listening… words show here as they're said" : "Translating what it hears…"
        case .idle: "Tap ▶ to listen"
        case .following: "Finding your place in the song…"
        default: "♪"
        }
    }

    /// With the background turned right down the card is plain black (Picture in Picture
    /// can't be see-through), so light styles switch to light text to stay readable.
    private var isLightColor: Bool { settings.pipColor == .look ? settings.cardStyle == .light : settings.pipColor.isLight }
    private var isDarkBackground: Bool { !isLightColor || settings.pipBackground < 0.5 }
    private var textColor: Color { isDarkBackground ? .white : Theme.paperInk }
    private var secondary: Color { isDarkBackground ? .white.opacity(0.65) : Theme.paperInk.opacity(0.6) }

    private var background: some View {
        ZStack {
            Color.black
            styleBackground.opacity(settings.pipBackground)
        }
    }

    @ViewBuilder private var styleBackground: some View {
        if settings.pipColor != .look {
            settings.pipColor.fill
        } else {
            lookBackground
        }
    }

    @ViewBuilder private var lookBackground: some View {
        switch settings.cardStyle {
        case .glass:
            LinearGradient(colors: [Theme.indigo, Theme.dusk, Theme.rose.opacity(0.55)], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .dark:
            Theme.midnight
        case .light:
            Theme.cream
        }
    }
}

extension LyricsSession.LyricsCheck {
    var label: String {
        switch self {
        case .matched: "Lyrics matched"
        case .checking: "Checking…"
        case .unconfirmed: "Not confirmed"
        }
    }
    var symbol: String {
        switch self {
        case .matched: "checkmark.circle.fill"
        case .checking: "ellipsis.circle"
        case .unconfirmed: "questionmark.circle"
        }
    }
    var color: Color {
        switch self {
        case .matched: .green
        case .checking: Theme.saffron
        case .unconfirmed: Theme.rose
        }
    }
}

/// The break dots for the floating window's thin strip.
struct BreakDots: View {
    let fill: Double
    var size: CGFloat = 10

    var body: some View {
        let t = Date().timeIntervalSinceReferenceDate
        HStack(spacing: size * 0.6) {
            ForEach(0..<3, id: \.self) { i in
                let f = min(1, max(0, fill * 3 - Double(i)))
                Circle()
                    .fill(Theme.saffron.opacity(0.22 + 0.78 * f))
                    .frame(width: size, height: size)
                    .scaleEffect(f >= 1 ? 1.08 : 1 + 0.14 * sin((t / 1.4 + Double(i) * 0.22) * 2 * .pi))
            }
        }
    }
}
