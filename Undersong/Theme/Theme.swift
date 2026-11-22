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
    static let softInk = Color(red: 0.97, green: 0.95, blue: 0.92).opacity(0.62)
    static let cream = Color(red: 0.99, green: 0.96, blue: 0.90)         // daylight theme
    static let paperInk = Color(red: 0.16, green: 0.13, blue: 0.20)

    static let accent = LinearGradient(colors: [saffron, rose], startPoint: .leading, endPoint: .trailing)
    static let background = LinearGradient(colors: [midnight, indigo, dusk], startPoint: .top, endPoint: .bottom)

    static let cardCorner: CGFloat = 24

    /// Font for lyric text in a given script, falling back to the system font.
    static func lyricFont(_ script: Script, size: CGFloat, weight: Font.Weight = .regular) -> Font {
        if let name = script.preferredFontName {
            return .custom(name, size: size, relativeTo: .title2).weight(weight)
        }
        return .system(size: size, weight: weight, design: .rounded)
    }

    static func lineSpacing(_ script: Script, size: CGFloat) -> CGFloat {
        size * (script.lineHeightMultiplier - 1)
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

struct GlowBackground: View {
    var body: some View {
        ZStack {
            Theme.background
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
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Theme.ink)
            .padding(.vertical, 12)
            .padding(.horizontal, 18)
            .background(.ultraThinMaterial, in: Capsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}
