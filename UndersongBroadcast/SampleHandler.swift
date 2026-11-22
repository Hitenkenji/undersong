import CoreMedia
import ReplayKit
import Vision

/// Screen reading: while the user has started "Undersong" in Screen Recording, read the
/// text on screen about once a second with Apple's on-device text recognition and hand
/// it to the app (video title, captions, transcript lines). Frames are never stored or
/// sent anywhere; only the recognised text goes to the app through the App Group.
///
/// Broadcast extensions get about 50 MB of memory, so this processes one frame at a time,
/// skips frames while busy, and keeps nothing between frames but the text.
final class SampleHandler: RPBroadcastSampleHandler {
    private let queue = DispatchQueue(label: "com.undersong.broadcast.ocr", qos: .utility)
    private var lastFrame: CFTimeInterval = 0
    private var busy = false
    private let interval: CFTimeInterval = 1.2

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        SharedStore.defaults.set(true, forKey: SharedStore.Key.screenReading)
    }

    override func broadcastFinished() {
        SharedStore.defaults.set(false, forKey: SharedStore.Key.screenReading)
    }

    override func broadcastPaused() {
        SharedStore.defaults.set(false, forKey: SharedStore.Key.screenReading)
    }

    override func broadcastResumed() {
        SharedStore.defaults.set(true, forKey: SharedStore.Key.screenReading)
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .video else { return }
        let now = CACurrentMediaTime()
        guard !busy, now - lastFrame >= interval, let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastFrame = now
        busy = true
        let orientation = Self.orientation(of: sampleBuffer)
        let rotated = [.left, .right, .leftMirrored, .rightMirrored].contains(orientation)
        let (w, h) = (CVPixelBufferGetWidth(pixels), CVPixelBufferGetHeight(pixels))
        let landscape = rotated ? h > w : w > h
        let capturedAt = Date().timeIntervalSince1970

        queue.async { [weak self] in
            defer { self?.busy = false }
            autoreleasepool {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                // Romanised Hindi/Urdu isn't a dictionary language: don't "correct" it.
                request.usesLanguageCorrection = false
                request.recognitionLanguages = ["en-US"]
                request.minimumTextHeight = 0.012
                let handler = VNImageRequestHandler(cvPixelBuffer: pixels, orientation: orientation, options: [:])
                guard (try? handler.perform([request])) != nil else { return }
                let items: [[String: Any]] = (request.results ?? []).prefix(60).compactMap { observation in
                    guard let best = observation.topCandidates(1).first, best.confidence >= 0.3 else { return nil }
                    let text = best.string.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard text.count >= 2 else { return nil }
                    let box = observation.boundingBox   // normalised, origin bottom-left
                    return ["t": text, "x": box.minX, "y": 1 - box.maxY, "w": box.width, "h": box.height]
                }
                guard let data = try? JSONSerialization.data(withJSONObject: ["at": capturedAt, "items": items, "landscape": landscape]) else { return }
                SharedStore.defaults.set(data, forKey: SharedStore.Key.screenText)
            }
        }
    }

    private static func orientation(of sampleBuffer: CMSampleBuffer) -> CGImagePropertyOrientation {
        guard let raw = CMGetAttachment(sampleBuffer, key: RPVideoSampleOrientationKey as CFString, attachmentModeOut: nil) as? NSNumber,
              let value = CGImagePropertyOrientation(rawValue: raw.uint32Value) else { return .up }
        return value
    }
}
