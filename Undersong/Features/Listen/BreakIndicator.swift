import SwiftUI
import UndersongCore

/// Intros and instrumental breaks: three dots that fill one by one as the next line nears,
/// breathing softly, with that line faintly underneath.
struct MusicBreakView: View {
    static let label = "(music playing)"
    let countdown: TimeInterval?
    /// How long the whole break is, so the dots fill across it.
    var length: TimeInterval?
    let next: LyricLine?
    let script: Script
    var size: CGFloat = 17
    var color: Color = Theme.softInk
    /// For still frames (the floating window): the moment to draw. nil animates live.
    var at: Date?

    var body: some View {
        if let at {
            content(at)
        } else {
            TimelineView(.animation) { content($0.date) }
        }
    }

    private func content(_ date: Date) -> some View {
        let t = date.timeIntervalSinceReferenceDate
        let progress = fill
        return VStack(spacing: size * 0.7) {
            HStack(spacing: size * 0.55) {
                ForEach(0..<3, id: \.self) { i in
                    dot(fill: min(1, max(0, progress * 3 - Double(i))), breathe: 1 + 0.14 * sin((t / 1.4 + Double(i) * 0.22) * 2 * .pi))
                }
            }
            // Say it in words too: dots alone read as "loading" (Shan's test).
            Text(MusicBreakView.label)
                .font(.system(size: size * 0.8, weight: .medium, design: .rounded))
                .italic()
                .foregroundStyle(color.opacity(0.75))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            if let next, !next.text.isEmpty, (countdown ?? 0) < 10 {
                Text(next.text)
                    .font(Theme.lyricFont(script, size: size))
                    .foregroundStyle(color.opacity(0.4))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
        }
        .frame(minHeight: size * 4)
        .accessibilityLabel("Instrumental, no singing right now")
    }

    private func dot(fill: Double, breathe: Double) -> some View {
        Circle()
            .fill(Theme.saffron.opacity(0.22 + 0.78 * fill))
            .frame(width: size * 0.62, height: size * 0.62)
            .scaleEffect(fill >= 1 ? 1.08 : breathe)
    }

    private var fill: Double {
        guard let countdown else { return 0 }
        let total = max(1, length ?? max(countdown, 6))
        return min(1, max(0, 1 - countdown / total))
    }
}

/// Lyrics found but not yet placed in the song: a gentle wave, clearly not a music break.
struct FindingPlaceView: View {
    var size: CGFloat = 17
    var color: Color = Theme.softInk
    var at: Date?

    var body: some View {
        if let at {
            content(at)
        } else {
            TimelineView(.animation) { content($0.date) }
        }
    }

    private func content(_ date: Date) -> some View {
        let phase = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.8) / 1.8
        return VStack(spacing: size * 0.6) {
            HStack(alignment: .center, spacing: size * 0.28) {
                ForEach(0..<5, id: \.self) { i in
                    Capsule()
                        .fill(color.opacity(0.55))
                        .frame(width: size * 0.22, height: size * (0.35 + 0.85 * Self.wave(phase, i)))
                }
            }
            .frame(height: size * 1.3)
            Text("Finding your place in the song…")
                .font(.system(size: size * 0.9, weight: .medium, design: .rounded))
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .accessibilityLabel("Finding your place in the song")
    }

    static func wave(_ phase: Double, _ i: Int) -> Double {
        (sin((phase - Double(i) * 0.12) * 2 * .pi) + 1) / 2
    }
}
