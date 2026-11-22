import AudioToolbox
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
    /// The phone's own sound, for the app to recognise (see `AppAudioPipe`).
    private let audioOut = AppAudioPipe.Writer()
    private var counts = [0, 0, 0]   // video, app sound, mic
    private var lastStatus: CFTimeInterval = 0

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        SharedStore.defaults.set(true, forKey: SharedStore.Key.screenReading)
        SharedStore.defaults.set("started at \(Date())", forKey: AppAudioPipe.Key.status)
    }

    override func broadcastFinished() {
        SharedStore.defaults.set(false, forKey: SharedStore.Key.screenReading)
        audioOut.finish()
    }

    override func broadcastPaused() {
        SharedStore.defaults.set(false, forKey: SharedStore.Key.screenReading)
    }

    override func broadcastResumed() {
        SharedStore.defaults.set(true, forKey: SharedStore.Key.screenReading)
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        switch sampleBufferType {
        case .video: counts[0] += 1
        case .audioApp: counts[1] += 1
        case .audioMic: counts[2] += 1
        @unknown default: break
        }
        let now = CACurrentMediaTime()
        if now - lastStatus > 5 {
            lastStatus = now
            var format = "?"
            if sampleBufferType == .audioApp, let d = CMSampleBufferGetFormatDescription(sampleBuffer),
               let a = CMAudioFormatDescriptionGetStreamBasicDescription(d)?.pointee {
                format = "\(Int(a.mSampleRate)) Hz \(a.mChannelsPerFrame) ch \(a.mBitsPerChannel) bit flags \(a.mFormatFlags)"
            }
            SharedStore.defaults.set("at \(Date()): video \(counts[0]), app sound \(counts[1]), mic \(counts[2]); last \(sampleBufferType.rawValue) \(format)",
                                     forKey: AppAudioPipe.Key.status)
        }
        if sampleBufferType == .audioApp {
            if let (samples, rate) = Self.mono16(sampleBuffer) { audioOut.write(samples, rate: rate) }
            return
        }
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

    /// The buffer's sound as 16-bit mono samples, whatever ReplayKit's format (16-bit or
    /// float, interleaved or not, either byte order).
    static func mono16(_ sampleBuffer: CMSampleBuffer) -> ([Int16], Double)? {
        guard let description = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
              asbd.mFormatID == kAudioFormatLinearPCM, asbd.mSampleRate > 0 else { return nil }
        let frames = CMSampleBufferGetNumSamples(sampleBuffer)
        let channels = max(1, Int(asbd.mChannelsPerFrame))
        guard frames > 0 else { return nil }
        var needed = 0
        CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(sampleBuffer, bufferListSizeNeededOut: &needed, bufferListOut: nil, bufferListSize: 0,
                                                                blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, blockBufferOut: nil)
        guard needed > 0 else { return nil }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: needed, alignment: 16)
        defer { raw.deallocate() }
        let list = raw.bindMemory(to: AudioBufferList.self, capacity: 1)
        var block: CMBlockBuffer?
        guard CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(sampleBuffer, bufferListSizeNeededOut: nil, bufferListOut: list, bufferListSize: needed,
                                                                      blockBufferAllocator: nil, blockBufferMemoryAllocator: nil,
                                                                      flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
                                                                      blockBufferOut: &block) == noErr else { return nil }
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        let flags = asbd.mFormatFlags
        let isFloat = flags & kAudioFormatFlagIsFloat != 0
        let bigEndian = flags & kAudioFormatFlagIsBigEndian != 0
        let separate = flags & kAudioFormatFlagIsNonInterleaved != 0
        let bits = Int(asbd.mBitsPerChannel)
        guard (isFloat && bits == 32) || (!isFloat && (bits == 16 || bits == 32)) else { return nil }

        func sample(_ frame: Int, _ channel: Int) -> Float {
            let buffer = separate ? buffers[min(channel, buffers.count - 1)] : buffers[0]
            guard let data = buffer.mData else { return 0 }
            let index = separate ? frame : frame * channels + channel
            guard (index + 1) * bits / 8 <= Int(buffer.mDataByteSize) else { return 0 }
            if bits == 16 {
                let v = data.loadUnaligned(fromByteOffset: index * 2, as: Int16.self)
                return Float(bigEndian ? Int16(bigEndian: v) : v) / 32768
            }
            let v = data.loadUnaligned(fromByteOffset: index * 4, as: UInt32.self)
            let bitsValue = bigEndian ? UInt32(bigEndian: v) : v
            return isFloat ? Float(bitPattern: bitsValue) : Float(Int32(bitPattern: bitsValue)) / 2_147_483_648
        }

        var out = [Int16](repeating: 0, count: frames)
        let used = separate ? min(channels, buffers.count) : channels
        for f in 0..<frames {
            var sum: Float = 0
            for c in 0..<used { sum += sample(f, c) }
            out[f] = Int16(max(-1, min(1, sum / Float(used))) * 32767)
        }
        return (out, asbd.mSampleRate)
    }

    private static func orientation(of sampleBuffer: CMSampleBuffer) -> CGImagePropertyOrientation {
        guard let raw = CMGetAttachment(sampleBuffer, key: RPVideoSampleOrientationKey as CFString, attachmentModeOut: nil) as? NSNumber,
              let value = CGImagePropertyOrientation(rawValue: raw.uint32Value) else { return .up }
        return value
    }
}
