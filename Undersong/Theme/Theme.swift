import SwiftUI
import UndersongCore

/// "Warm night": midnight indigo, frosted glass, one saffron-to-rose glow.
enum Theme {
    static let midnight = Color(red: 0.07, green: 0.06, blue: 0.16)
    static let indigo = Color(red: 0.14, green: 0.12, blue: 0.32)
    static let dusk = Color(red: 0.24, green: 0.16, blue: 0.40)
    static let saffron = Color(red: 1.00, green: 0.66, blue: 0.24)
    static let rose = Color(red: 0.95, green: 0.36, blue: 0.52)
    static let ink = Color(red: 0.97, green: 0.95, blue: 0.92)          // off-white text
    static let softInk = Color(red: 0.97, green: 0.95, blue: 0.92).opacity(0.72)  // readable over the rose glow
    static let cream = Color(red: 0.99, green: 0.96, blue: 0.90)         // daylight theme
    static let paperInk = Color(red: 0.16, green: 0.13, blue: 0.20)

    static let accent = LinearGradient(colors: [saffron, rose], startPoint: .leading, endPoint: .trailing)
    static let background = LinearGradient(colors: [midnight, indigo, dusk], startPoint: .top, endPoint: .bottom)

    static let cardCorner: CGFloat = 24

    /// While a recited surah is shown: the Quran font chosen for its Arabic (set and read
    /// on the main thread only).
    nonisolated(unsafe) static var quranFont: QuranFont?

    /// Font for lyric text in a given script, falling back to the system font.
    static func lyricFont(_ script: Script, size: CGFloat, weight: Font.Weight = .regular) -> Font {
        if script.isRightToLeft, let quran = quranFont {
            // Each Quran font at the size that reads like a printed mushaf.
            return .custom(quran.fontName, size: size * quran.sizeScale, relativeTo: .title2)
        }
        if let name = script.preferredFontName {
            return .custom(name, size: size, relativeTo: .title2).weight(weight)
        }
        return .system(size: size, weight: weight, design: .rounded)
    }

    static func lineSpacing(_ script: Script, size: CGFloat) -> CGFloat {
        // The marks above and below the letters need room.
        if script.isRightToLeft, let quran = quranFont { return size * quran.sizeScale * quran.lineGap }
        return size * (script.lineHeightMultiplier - 1)
    }
}

/// Card appearance. PiP can't be see-through, so it offers these three looks instead.
enum CardStyle: String, CaseIterable, Identifiable, Codable {
    case glass, dark, light
    var id: String { rawValue }
    var title: String {
        switch self {
        case .glass: "Glass"
        case .dark: "Night"
        case .light: "Daylight"
        }
    }
    var textColor: Color { self == .light ? Theme.paperInk : Theme.ink }
    var secondaryColor: Color { self == .light ? Theme.paperInk.opacity(0.6) : Theme.softInk }
}

/// Background colours for the floating window. `look` keeps the card look's own colours.
enum PiPColor: String, CaseIterable, Identifiable, Codable {
    case look
    // To sit with the video app's own dark and light themes.
    case playerDark, playerGrey, playerLight, playerRed, redGlow
    case black, charcoal, navy, royal, teal, emerald, purple, plum, wine, rose
    // Pinks
    case babyPink, blush, millennialPink, dustyRose, roseGold, hotPink, fuchsia, pinkDream, cottonCandy
    case sunset, ocean, aurora, cream, white
    var id: String { rawValue }
    var title: String {
        switch self {
        case .look: "Match the look"
        case .playerDark: "Video dark"
        case .playerGrey: "Video grey"
        case .playerLight: "Video light"
        case .playerRed: "Video red"
        case .redGlow: "Red glow"
        case .black: "Black"
        case .charcoal: "Charcoal"
        case .navy: "Navy"
        case .royal: "Royal blue"
        case .teal: "Teal"
        case .emerald: "Emerald"
        case .purple: "Purple"
        case .plum: "Plum"
        case .wine: "Wine"
        case .rose: "Rose"
        case .babyPink: "Baby pink"
        case .blush: "Blush"
        case .millennialPink: "Millennial pink"
        case .dustyRose: "Dusty rose"
        case .roseGold: "Rose gold"
        case .hotPink: "Hot pink"
        case .fuchsia: "Fuchsia"
        case .pinkDream: "Pink dream"
        case .cottonCandy: "Cotton candy"
        case .sunset: "Sunset"
        case .ocean: "Ocean"
        case .aurora: "Aurora"
        case .cream: "Cream"
        case .white: "White"
        }
    }
    /// Light colours need dark text.
    var isLight: Bool { [.cream, .white, .playerLight, .babyPink, .blush, .millennialPink, .cottonCandy].contains(self) }
    var colors: [Color] {
        switch self {
        case .look: [Theme.indigo, Theme.dusk, Theme.rose.opacity(0.55)]
        case .playerDark: [Color(red: 0.06, green: 0.06, blue: 0.06)]
        case .playerGrey: [Color(red: 0.15, green: 0.15, blue: 0.15)]
        case .playerLight: [Color(red: 0.95, green: 0.95, blue: 0.95)]
        case .playerRed: [Color(red: 0.90, green: 0.0, blue: 0.0)]
        case .redGlow: [Color(red: 0.06, green: 0.06, blue: 0.06), Color(red: 0.55, green: 0.02, blue: 0.04)]
        case .black: [.black]
        case .charcoal: [Color(red: 0.17, green: 0.18, blue: 0.20)]
        case .navy: [Color(red: 0.06, green: 0.11, blue: 0.27)]
        case .royal: [Color(red: 0.13, green: 0.27, blue: 0.70)]
        case .teal: [Color(red: 0.03, green: 0.38, blue: 0.40)]
        case .emerald: [Color(red: 0.03, green: 0.42, blue: 0.27)]
        case .purple: [Color(red: 0.33, green: 0.16, blue: 0.62)]
        case .plum: [Color(red: 0.36, green: 0.11, blue: 0.33)]
        case .wine: [Color(red: 0.42, green: 0.07, blue: 0.15)]
        case .rose: [Color(red: 0.78, green: 0.25, blue: 0.43)]
        case .babyPink: [Color(red: 0.98, green: 0.80, blue: 0.86)]
        case .blush: [Color(red: 0.96, green: 0.74, blue: 0.76)]
        case .millennialPink: [Color(red: 0.95, green: 0.78, blue: 0.75)]
        case .dustyRose: [Color(red: 0.71, green: 0.47, blue: 0.53)]
        case .roseGold: [Color(red: 0.72, green: 0.48, blue: 0.45), Color(red: 0.86, green: 0.65, blue: 0.58)]
        case .hotPink: [Color(red: 0.96, green: 0.25, blue: 0.58)]
        case .fuchsia: [Color(red: 0.79, green: 0.10, blue: 0.56)]
        case .pinkDream: [Color(red: 0.98, green: 0.45, blue: 0.68), Color(red: 0.62, green: 0.30, blue: 0.86)]
        case .cottonCandy: [Color(red: 1.00, green: 0.78, blue: 0.88), Color(red: 0.76, green: 0.84, blue: 1.00)]
        case .sunset: [Color(red: 0.98, green: 0.45, blue: 0.22), Color(red: 0.84, green: 0.18, blue: 0.47)]
        case .ocean: [Color(red: 0.05, green: 0.25, blue: 0.62), Color(red: 0.02, green: 0.60, blue: 0.62)]
        case .aurora: [Color(red: 0.07, green: 0.55, blue: 0.45), Color(red: 0.36, green: 0.18, blue: 0.66)]
        case .cream: [Theme.cream]
        case .white: [.white]
        }
    }
    var fill: LinearGradient {
        LinearGradient(colors: colors.count == 1 ? colors + colors : colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

struct GlowBackground: View {
    var body: some View {
        // The glows are drawn over the gradient, not beside it: wider than a small iPhone,
        // they'd otherwise make the screen they're behind wider than the phone.
        Theme.background
            .overlay {
                ZStack {
                    Circle()
                        .fill(Theme.rose.opacity(0.35))
                        .frame(width: 420)
                        .blur(radius: 120)
                        .offset(x: 140, y: -260)
                    Circle()
                        .fill(Theme.saffron.opacity(0.25))
                        .frame(width: 360)
                        .blur(radius: 110)
                        .offset(x: -160, y: 320)
                }
            }
            .ignoresSafeArea()
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(Theme.midnight)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .background(Theme.accent, in: Capsule())
            .shadow(color: Theme.rose.opacity(0.45), radius: configuration.isPressed ? 6 : 16, y: 6)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(duration: 0.25), value: configuration.isPressed)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Styled(configuration: configuration)
    }

    /// Dimmed when it can't be used yet (Transcript before anything's said), so a tap on it
    /// doesn't feel dead.
    private struct Styled: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            // One line, shrinking a little rather than wrapping ("Tran-script"), so a row of
            // these stays even.
            configuration.label
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .foregroundStyle(Theme.ink)
                // Stop ↔ Listen, Float ↔ Docked: the icon morphs into the other.
                .contentTransition(.symbolEffect(.replace))
                .padding(.vertical, 12)
                .padding(.horizontal, 18)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().fill(.white.opacity(configuration.isPressed ? 0.08 : 0)))
                // Gives under the finger and springs back.
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.95 : 1)
                .opacity(!isEnabled ? 0.4 : 1)
                .animation(Motion.snappy, value: configuration.isPressed)
                .animation(Motion.fade, value: isEnabled)
        }
    }
}
