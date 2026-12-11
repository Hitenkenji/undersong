import SwiftUI

/// How things move, in both apps: one family of springs, so a line arriving, a card
/// opening and a button pressed all feel alike. With Reduce Motion on, things fade
/// instead of moving, and nothing loops.
enum Motion {
    /// A line or a card arriving, leaving or changing size.
    static var line: Animation { .spring(response: 0.5, dampingFraction: 0.84) }
    /// Small, quick things: buttons, badges, an icon swapping.
    static var snappy: Animation { .snappy(duration: 0.26) }
    /// A soft cross-fade, for words that change in place.
    static var fade: Animation { .easeInOut(duration: 0.3) }
    /// The karaoke highlight moving from word to word.
    static var word: Animation { .easeOut(duration: 0.22) }

    /// `animation`, or a short fade with Reduce Motion on.
    static func respecting(_ reduceMotion: Bool, _ animation: Animation) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : animation
    }
}

/// A line's own look while it comes and goes: a little lower (or higher), soft, faint.
private struct LineMotion: ViewModifier {
    var y: CGFloat = 0
    var blur: CGFloat = 0
    var opacity: Double = 1
    var scale: CGFloat = 1

    func body(content: Content) -> some View {
        content
            .scaleEffect(scale)
            .offset(y: y)
            .blur(radius: blur)
            .opacity(opacity)
    }
}

extension AnyTransition {
    /// A lyric or caption line: rises in out of a soft blur, and drifts up and away when
    /// the next one comes. `rising` off (captions, which run long and would pass over the
    /// card's header), it only sharpens into place.
    static func line(rising: Bool, reduceMotion: Bool = false) -> AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(
            insertion: .modifier(active: LineMotion(y: rising ? 26 : 0, blur: 10, opacity: 0, scale: 0.97), identity: LineMotion()),
            removal: .modifier(active: LineMotion(y: rising ? -22 : 0, blur: 8, opacity: 0, scale: 1.01), identity: LineMotion()))
    }

    /// Words that arrive under a line (its translation): they come into focus.
    static func reveal(reduceMotion: Bool = false) -> AnyTransition {
        if reduceMotion { return .opacity }
        return .modifier(active: LineMotion(y: 6, blur: 6, opacity: 0), identity: LineMotion())
    }

    /// A card or panel appearing: up from a little below, settling as it fades in.
    static func card(reduceMotion: Bool = false) -> AnyTransition {
        if reduceMotion { return .opacity }
        return .modifier(active: LineMotion(y: 18, blur: 4, opacity: 0, scale: 0.98), identity: LineMotion())
    }
}

/// Fades and rises into place the first time it's shown, `delay` seconds after the
/// screen appears, so a screen's parts arrive one after another instead of all at once.
/// Not for rows of a lazy list: they appear again as they scroll back into view.
private struct RiseIn: ViewModifier {
    var delay: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 16)
            .blur(radius: shown || reduceMotion ? 0 : 5)
            .onAppear {
                guard !shown else { return }
                withAnimation(Motion.respecting(reduceMotion, Motion.line).delay(reduceMotion ? 0 : delay)) { shown = true }
            }
    }
}

extension View {
    /// See `RiseIn`.
    func riseIn(delay: Double = 0) -> some View { modifier(RiseIn(delay: delay)) }
}

/// A tile or card that gives under the finger: it sinks a little and springs back.
struct PressableStyle: ButtonStyle {
    var scale: CGFloat = 0.96

    func makeBody(configuration: Configuration) -> some View {
        Pressed(configuration: configuration, scale: scale)
    }

    private struct Pressed: View {
        let configuration: ButtonStyleConfiguration
        let scale: CGFloat
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .scaleEffect(configuration.isPressed && !reduceMotion ? scale : 1)
                .brightness(configuration.isPressed ? 0.06 : 0)
                .opacity(isEnabled ? 1 : 0.5)
                .animation(Motion.snappy, value: configuration.isPressed)
        }
    }
}
