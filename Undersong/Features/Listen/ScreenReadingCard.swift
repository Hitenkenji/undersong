import ReplayKit
import SwiftUI

/// Starts screen reading (the broadcast extension) right from the app, and explains how
/// it helps with the YouTube app.
struct ScreenReadingCard: View {
    @Environment(LyricsSession.self) private var session

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(session.isScreenReading ? AnyShapeStyle(Color.red.opacity(0.85)) : AnyShapeStyle(Theme.accent.opacity(0.25)))
                    .frame(width: 40, height: 40)
                Image(systemName: "text.viewfinder").foregroundStyle(Theme.ink)
                // The system picker is the only way to start a broadcast; it sits on top, invisible.
                BroadcastPicker().frame(width: 40, height: 40).opacity(0.02)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(session.isScreenReading ? "Reading the screen" : "Using the YouTube app?")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink)
                Text(session.isScreenReading
                     ? "Undersong reads the title and captions. Stop it from the red indicator."
                     : "Tap the icon, then Start Broadcast. Turn on CC (or Auto-translate › English) for exact timing.")
                    .font(.caption).foregroundStyle(Theme.softInk)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

private struct BroadcastPicker: UIViewRepresentable {
    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let picker = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 40, height: 40))
        picker.preferredExtension = "com.undersong.app.broadcast"
        picker.showsMicrophoneButton = false
        return picker
    }
    func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {}
}
