import ReplayKit
import SwiftUI

/// Starts screen reading (the broadcast extension) right from the app, and explains how
/// it helps with the YouTube app.
struct ScreenReadingCard: View {
    @Environment(LyricsSession.self) private var session
    /// Shown because the mic couldn't tell which song this is.
    var prompt = false

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(session.isScreenReading ? AnyShapeStyle(Color.red.opacity(0.85)) : AnyShapeStyle(Theme.accent.opacity(0.25)))
                    .frame(width: 40, height: 40)
                Image(systemName: "text.viewfinder").foregroundStyle(Theme.ink)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(session.isScreenReading ? "Reading the screen" : prompt ? "Can't tell which song?" : "Using the YouTube app?")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink)
                Text(session.isScreenReading
                     ? "Undersong hears your iPhone's sound and reads the title and captions. Stop it from the red indicator."
                     : "Tap here, then Start Broadcast. Undersong hears your iPhone's own sound (even during calls or with headphones) and reads the title on screen.")
                    .font(.caption).foregroundStyle(Theme.softInk)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        // The system picker is the only way to start a broadcast: it covers the whole
        // card, invisible, so a tap anywhere opens it.
        .overlay { BroadcastPicker().opacity(0.02) }
    }
}

private struct BroadcastPicker: UIViewRepresentable {
    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let picker = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 300, height: 80))
        picker.preferredExtension = "com.undersong.app.broadcast"
        picker.showsMicrophoneButton = false
        return picker
    }
    func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {
        // Stretch the picker's own button over the whole card.
        for case let button as UIButton in uiView.subviews {
            button.frame = uiView.bounds
            button.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        }
    }
}
