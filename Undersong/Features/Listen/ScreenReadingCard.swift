import ReplayKit
import SwiftUI

/// Starts screen reading (the broadcast extension) right from the app, and explains how
/// it helps with the YouTube app.
struct ScreenReadingCard: View {
    @Environment(LyricsSession.self) private var session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Shown because the mic couldn't tell which song this is.
    var prompt = false

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(session.isScreenReading ? AnyShapeStyle(Color.red.opacity(0.85)) : AnyShapeStyle(Theme.accent.opacity(0.25)))
                    .frame(width: 40, height: 40)
                Image(systemName: "text.viewfinder").foregroundStyle(Theme.ink)
                    // Reading the screen: the viewfinder pulses softly, like a recording light.
                    .symbolEffect(.pulse, isActive: session.isScreenReading && !reduceMotion)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink)
                Text(detail).font(.caption).foregroundStyle(Theme.softInk)
            }
            .contentTransition(.opacity)
            Spacer(minLength: 0)
        }
        .animation(Motion.fade, value: session.isScreenReading)
        .animation(Motion.fade, value: session.screenReadingStopped)
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        // The system picker is the only way to start a broadcast: it covers the whole
        // card, invisible, so a tap anywhere opens it.
        .overlay { BroadcastPicker().opacity(0.02) }
    }

    private var title: String {
        if session.isScreenReading { return "Reading the screen" }
        if session.screenReadingStopped { return "Screen reading stopped" }
        #if CAPICHE
        return "Watching on this \(Device.name)?"
        #else
        return prompt ? "Can't tell which song?" : "Using the YouTube app?"
        #endif
    }

    private var detail: String {
        let app = AppBrand.name
        if session.isScreenReading {
            #if CAPICHE
            return "\(app) hears your \(Device.name)'s own sound and reads the video's captions. Stop it from the red indicator."
            #else
            return "\(app) hears your \(Device.name)'s sound and reads the title and captions. Stop it from the red indicator."
            #endif
        }
        if session.screenReadingStopped {
            return "iOS ended it (it does when \(app) updates). Tap here, then Start Broadcast."
        }
        #if CAPICHE
        return "Tap here, then Start Broadcast. \(app) hears the video's own sound, even with headphones in, and reads its captions when they're on."
        #else
        return "Tap here, then Start Broadcast. \(app) hears your \(Device.name)'s own sound (even during calls or with headphones) and reads the title on screen."
        #endif
    }
}

/// Opens iOS's "Screen Broadcast" sheet with Undersong already picked, so Listen can start
/// screen reading too: iOS still asks for one tap on Start Broadcast (an app can't skip it),
/// but there's no Control Center trip.
@MainActor
enum BroadcastLauncher {
    /// Kept alive while its sheet is up.
    private static var picker: RPSystemBroadcastPickerView?

    static func open() {
        let picker = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
        picker.preferredExtension = AppBrand.broadcastExtension
        picker.showsMicrophoneButton = false
        picker.alpha = 0.01
        // The picker's button only presents its sheet from a view that's on screen.
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
        self.picker?.removeFromSuperview()
        window?.addSubview(picker)
        self.picker = picker
        print("[Undersong] broadcast sheet: opening (window \(window == nil ? "missing" : "found"))")
        for case let button as UIButton in picker.subviews { button.sendActions(for: .touchUpInside) }
    }
}

private struct BroadcastPicker: UIViewRepresentable {
    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let picker = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 300, height: 80))
        picker.preferredExtension = AppBrand.broadcastExtension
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

/// How to turn on a video's closed captions: Undersong reads them off the screen (with
/// screen reading on), and they're the exact words as sung, in time.
struct CaptionsHowToView: View {
    /// Shown inside onboarding, which has its own title and button.
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if !compact {
                Text("When a video has closed captions, UnderSong reads them off the screen and translates them. They're the exact words as sung, in time, so they're the most accurate lyrics there are. Captions are read while screen reading is on.")
                    .font(.subheadline).foregroundStyle(Theme.softInk)
            }
            group("For the video you're watching", icon: "captions.bubble", steps: [
                "Tap the video once to show the player's buttons.",
                "Tap CC at the top of the player. It turns white when captions are on.",
                "No CC button? Tap the gear, then Captions, and pick a language.",
            ])
            group("On for every video", icon: "checkmark.circle", steps: [
                "In the YouTube app, tap You (your picture), then the gear for Settings.",
                "Tap Captions and turn captions on.",
                "Or for most video apps: \(Device.name) Settings › Accessibility › Subtitles & Captioning › Closed Captions + SDH.",
            ])
            Label("Pick the song's own language (Hindi, Urdu, Punjabi…) when you can. UnderSong does the translating.",
                  systemImage: "character.bubble")
                .font(.footnote).foregroundStyle(Theme.softInk)
        }
    }

    private func group(_ title: String, icon: String, steps: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon).font(.headline).foregroundStyle(Theme.ink)
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .top, spacing: 10) {
                    Text("\(index + 1)")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .frame(width: 20, height: 20)
                        .background(Theme.saffron.opacity(0.25), in: Circle())
                        .foregroundStyle(Theme.ink)
                    Text(step).font(.subheadline).foregroundStyle(Theme.softInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// The how-to as its own screen, from Settings or the lyrics card's tip.
struct CaptionsHowToScreen: View {
    @Environment(\.dismiss) private var dismiss
    var showsDone = false

    var body: some View {
        ScrollView {
            CaptionsHowToView().padding(20)
        }
        .background(GlowBackground())
        .navigationTitle("Turn on captions")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showsDone { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
