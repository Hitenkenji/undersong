import AVFoundation
import AVKit
import Observation
import SwiftUI
import UIKit
import UndersongCore

/// The floating lyrics window on iPhone.
///
/// iOS doesn't let apps draw over other apps, but it does allow Picture in Picture. We
/// render the lyrics card into video frames and feed them to an
/// `AVSampleBufferDisplayLayer`, so the card floats over Safari, Instagram, YouTube and
/// everything else, and the user can drag, resize and park it like any PiP video.
/// Apple controls the window's chrome and it can't be see-through, so instead the user picks
/// a compact strip shape, text size and how strong the background is (down to plain black).
@MainActor
@Observable
final class LyricsPiPController: NSObject {
    private(set) var isActive = false
    private(set) var isPossible = false

    let displayLayer = AVSampleBufferDisplayLayer()
    private var controller: AVPictureInPictureController?
    private var possibleObservation: NSKeyValueObservation?
    private var lastFrameKey: String?
    private var lastRender: TimeInterval = 0
    /// Frame size in points; PiP follows this aspect ratio, so the strip layout gives a
    /// thin, wide window.
    private(set) var frameSize = PiPLayout.card.frameSize
    /// The window's play/pause button: true to start listening, false to stop.
    var onPlayPause: ((Bool) -> Void)?
    /// The window's skip buttons: forward switches karaoke (the lyrics in English letters)
    /// on or off, back switches the translation.
    var onSkip: ((_ forward: Bool) -> Void)?
    /// Read by PiP off the main thread, so it shows ⏸ while listening and ▶ when stopped.
    nonisolated(unsafe) private var listening = false

    func setListening(_ on: Bool) {
        guard on != listening else { return }
        listening = on
        controller?.invalidatePlaybackState()
    }

    override init() {
        super.init()
        displayLayer.videoGravity = .resizeAspect
        guard AVPictureInPictureController.isPictureInPictureSupported() else { return }
        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: displayLayer, playbackDelegate: self)
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        // iOS lets no app put its own buttons in the floating window. Its skip buttons are
        // the only ones besides play/pause, so they switch karaoke and the translation.
        controller.requiresLinearPlayback = false
        self.controller = controller
        possibleObservation = controller.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] c, _ in
            Task { @MainActor in self?.isPossible = c.isPictureInPicturePossible }
        }
    }

    /// Must be called from a user tap while the app is in the foreground.
    func start() {
        guard let controller else { return }
        if controller.isPictureInPictureActive { controller.stopPictureInPicture() } else { controller.startPictureInPicture() }
    }

    func stop() {
        controller?.stopPictureInPicture()
    }

    /// Renders a new frame when the visible content changed (line, word or style).
    /// Called from the session's 10 Hz loop; cheap when nothing changed.
    func render(session: LyricsSession, settings: UserSettings) {
        let now = SessionClock.now
        let current = session.currentLine
        // Built in pieces: one long literal is too much for the type checker.
        let moving = session.isMusicBreak || (session.phase == .following && current == nil)
        var parts: [String] = []
        parts.append("\(session.position?.lineIndex ?? -1)")
        parts.append("\(session.position?.wordIndex ?? -1)")
        parts.append(current?.text ?? "")
        parts.append(current?.translation ?? "")
        parts.append(settings.cardStyle.rawValue)
        parts.append(settings.pipColor.rawValue)
        parts.append("\(session.phase)")
        parts.append(settings.pipLayout.rawValue)
        parts.append("\(settings.pipBackground)")
        parts.append("\(settings.pipTextScale)")
        parts.append(String(describing: session.shownPause))
        parts.append("\(session.mashupPart?.index ?? 0)")
        parts.append(session.song?.title ?? "")
        parts.append("\(settings.showOriginal)\(settings.showKaraoke)\(settings.showTranslation)")
        parts.append("\(session.isMusicBreak)")
        parts.append(session.sourceChip ?? "")
        parts.append(session.lyricsCredit ?? "")
        parts.append("\(Int(session.breakCountdown ?? -1))")
        parts.append(session.nextLine?.text ?? "")
        parts.append(session.statusLine ?? "")
        parts.append(session.shownTime ?? "")
        parts.append(session.lyricsCheck?.rawValue ?? "")
        // The break dots and the "finding your place" wave move: redraw them ~6 times a second.
        parts.append(moving ? "\(Int(now * 6))" : "")
        let key = parts.joined(separator: "|")
        // Repaint at least every second so the layer never starves (PiP shows a spinner).
        guard key != lastFrameKey || now - lastRender > 1 else { return }
        lastFrameKey = key
        lastRender = now

        let size = settings.pipLayout.frameSize
        if size != frameSize { frameSize = size }
        let card = PiPCardView(title: session.song?.title ?? (session.phase == .listening ? session.waitingTitle : "Undersong"),
                               current: current,
                               next: session.nextLine,
                               position: session.position,
                               script: session.script,
                               phase: session.phase,
                               micPause: session.shownPause,
                               isBreak: session.isMusicBreak,
                               sourceChip: session.sourceChip,
                               breakCountdown: session.breakCountdown,
                               breakLength: session.breakLength,
                               status: session.statusLine,
                               mashupPart: session.mashupPart,
                               time: session.shownTime,
                               check: session.lyricsCheck,
                               credit: session.lyricsCredit,
                               settings: settings)
            .frame(width: size.width, height: size.height)

        let renderer = ImageRenderer(content: card)
        renderer.scale = 3
        guard let image = renderer.cgImage, let buffer = Self.sampleBuffer(from: image) else { return }
        if displayLayer.sampleBufferRenderer.status == .failed { displayLayer.sampleBufferRenderer.flush() }
        displayLayer.sampleBufferRenderer.enqueue(buffer)
    }

    private static func sampleBuffer(from image: CGImage) -> CMSampleBuffer? {
        let width = image.width, height = image.height
        var pixelBuffer: CVPixelBuffer?
        let attrs = [kCVPixelBufferCGImageCompatibilityKey: true,
                     kCVPixelBufferCGBitmapContextCompatibilityKey: true,
                     kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attrs, &pixelBuffer) == kCVReturnSuccess,
              let pixelBuffer else { return nil }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(pixelBuffer),
                                      width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer, formatDescriptionOut: &format)
        guard let format else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid,
                                        presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer,
                                                 formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample)
        if let sample, let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sample
    }
}

extension LyricsPiPController: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor in self.isActive = true }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor in self.isActive = false }
    }
}

extension LyricsPiPController: AVPictureInPictureSampleBufferPlaybackDelegate {
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {
        Task { @MainActor in self.onPlayPause?(playing) }
    }

    /// A live, unbounded stream: PiP hides the scrubber.
    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool { !listening }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, skipByInterval skipInterval: CMTime) async {
        let forward = CMTimeGetSeconds(skipInterval) >= 0
        await MainActor.run { self.onSkip?(forward) }
    }
}

/// Hosts the display layer in the app's UI. PiP can only start from a layer that's on screen,
/// so this doubles as the inline preview of the floating card.
struct PiPLayerView: UIViewRepresentable {
    let controller: LyricsPiPController

    func makeUIView(context: Context) -> LayerHostView {
        let view = LayerHostView()
        view.hostedLayer = controller.displayLayer
        return view
    }

    func updateUIView(_ uiView: LayerHostView, context: Context) {}

    final class LayerHostView: UIView {
        var hostedLayer: CALayer? {
            didSet {
                oldValue?.removeFromSuperlayer()
                if let hostedLayer { layer.addSublayer(hostedLayer) }
            }
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            hostedLayer?.frame = bounds
        }
    }
}

extension PiPLayout {
    var frameSize: CGSize {
        switch self {
        case .card: CGSize(width: 360, height: 200)
        case .strip: CGSize(width: 480, height: 96)
        }
    }
}
