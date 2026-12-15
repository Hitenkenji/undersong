import SwiftUI

/// The first text field and paste button an app shows take a moment to make: iOS sets up text
/// input and its paste service then. On a first switch to Watch (its search field and paste
/// button), the tab before stayed on screen for about 0.6 s. So both are made once here, out
/// of sight and untouchable, a moment after the tabs appear while nothing else is going on,
/// and the Watch and Apps tabs open at once.
struct InputPrewarm: ViewModifier {
    @State private var warming = false
    @State private var text = ""

    func body(content: Content) -> some View {
        content
            .background(alignment: .topLeading) {
                if warming {
                    HStack(spacing: 0) {
                        TextField("", text: $text)
                        PasteButton(payloadType: String.self) { _ in }
                    }
                    .frame(width: 1, height: 1)
                    .opacity(0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .task {
                guard !LaunchClock.testNoPrewarm else { return }
                // After the first screen has drawn and settled.
                try? await Task.sleep(for: .seconds(1.2))
                warming = true
                try? await Task.sleep(for: .seconds(0.5))
                warming = false
            }
    }
}

extension View {
    /// See `InputPrewarm`.
    func prewarmsTextInput() -> some View { modifier(InputPrewarm()) }
}
