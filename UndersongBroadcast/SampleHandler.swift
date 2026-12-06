import AudioToolbox
import CoreImage
import CoreMedia
import ImageIO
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
    /// The progress bar alone is cheap to find: looked at several times a second, so the
    /// app follows a skip at once (the text reading above is the slow part).
    private let barQueue = DispatchQueue(label: "com.undersong.broadcast.bar", qos: .userInitiated)
    private var barBusy = false
    private var lastBarFrame: CFTimeInterval = 0
    private let barInterval: CFTimeInterval = 0.3
    /// Captions on the video: once a full reading finds them, the caption strip alone is
    /// read several times a second (while the app asks), so each caption reaches the app as
    /// it appears; the full reading, once every 1.2 s, kept captions 2 to 3 s behind the speech.
    /// The strip in Vision's coordinates (normalised, origin bottom-left), and when captions
    /// were last seen in it.
    private var captionZone: CGRect?
    private var captionsSeenAt: CFTimeInterval = 0
    private var lastStrip: CFTimeInterval = 0
    private let stripInterval: CFTimeInterval = 0.35
    private var wantsStrip = false
    private var wantsStripCheckedAt: CFTimeInterval = 0
    /// The phone's own sound, for the app to recognise (see `AppAudioPipe`).
    private let audioOut = AppAudioPipe.Writer()
    private var counts = [0, 0, 0]   // video, app sound, mic
    private var lastStatus: CFTimeInterval = 0
    /// The progress bar's last reading, for the status line ("bar 0.412 at 0.281").
    private var barNote = "bar not looked for"
    #if DEBUG
    private var lastDebugFrame: CFTimeInterval = 0
    private lazy var debugContext = CIContext(options: [.useSoftwareRenderer: false])
    #endif

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        SharedStore.defaults.set(true, forKey: SharedStore.Key.screenReading)
        SharedStore.defaults.set(Date().timeIntervalSince1970, forKey: SharedStore.Key.screenReadingBeat)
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
        SharedStore.defaults.set(Date().timeIntervalSince1970, forKey: SharedStore.Key.screenReadingBeat)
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
            SharedStore.defaults.set(Date().timeIntervalSince1970, forKey: SharedStore.Key.screenReadingBeat)
            var format = "?"
            if sampleBufferType == .audioApp, let d = CMSampleBufferGetFormatDescription(sampleBuffer),
               let a = CMAudioFormatDescriptionGetStreamBasicDescription(d)?.pointee {
                format = "\(Int(a.mSampleRate)) Hz \(a.mChannelsPerFrame) ch \(a.mBitsPerChannel) bit flags \(a.mFormatFlags)"
            }
            SharedStore.defaults.set("at \(Date()): video \(counts[0]), app sound \(counts[1]), mic \(counts[2]); last \(sampleBufferType.rawValue) \(format); \(barNote)",
                                     forKey: AppAudioPipe.Key.status)
        }
        if sampleBufferType == .audioApp {
            if let (samples, rate) = Self.mono16(sampleBuffer) { audioOut.write(samples, rate: rate) }
            return
        }
        guard sampleBufferType == .video else { return }
        if !barBusy, now - lastBarFrame >= barInterval, Self.orientation(of: sampleBuffer) == .up,
           let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) {
            lastBarFrame = now
            barBusy = true
            let at = Date().timeIntervalSince1970
            barQueue.async { [weak self] in
                defer { self?.barBusy = false }
                guard let bar = Self.progressBar(in: pixels),
                      let data = try? JSONSerialization.data(withJSONObject: ["at": at, "bar": bar.fraction, "barStep": bar.step, "barY": bar.y])
                else { return }
                SharedStore.defaults.set(data, forKey: SharedStore.Key.screenBar)
            }
        }
        if now - wantsStripCheckedAt > 1 {
            wantsStripCheckedAt = now
            wantsStrip = SharedStore.defaults.bool(forKey: SharedStore.Key.wantsCaptionStrip)
        }
        // Between full readings: the caption strip alone, while captions are coming.
        if !busy, wantsStrip, now - lastFrame < interval, now - lastStrip >= stripInterval, now - captionsSeenAt < 8,
           let zone = captionZone, let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) {
            lastStrip = now
            busy = true
            readCaptionStrip(pixels, zone: zone, orientation: Self.orientation(of: sampleBuffer))
            return
        }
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
                // YouTube's thin red progress bar stays on screen while the video plays,
                // when its time label is hidden: how far along it is gives the position.
                let bar = orientation == .up ? Self.progressBar(in: pixels) : nil
                let fmt = CVPixelBufferGetPixelFormatType(pixels)
                self?.barNote = bar.map { String(format: "bar %.3f at %.3f", $0.fraction, $0.y) }
                    ?? "no bar (orientation \(orientation.rawValue), format \(fmt), \(CVPixelBufferGetWidth(pixels))x\(CVPixelBufferGetHeight(pixels)))"
                #if DEBUG
                self?.saveDebugFrame(pixels, at: CACurrentMediaTime())
                #endif
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                // Romanised Hindi/Urdu isn't a dictionary language: don't "correct" it.
                request.usesLanguageCorrection = false
                request.recognitionLanguages = Self.textLanguages(for: request)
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
                var body: [String: Any] = ["at": capturedAt, "items": items, "landscape": landscape,
                                           "langs": request.recognitionLanguages]
                // The caption strip as a picture, for the app to have read online when the
                // iPhone can't read its script (see `captionCrop`).
                if SharedStore.defaults.bool(forKey: "wantsCaptionCrops"),
                   let crop = self?.captionCrop(pixels, orientation: orientation, observations: request.results ?? [], landscape: landscape) {
                    body["crop"] = crop
                }
                if let bar { body["bar"] = bar.fraction; body["barStep"] = bar.step; body["barY"] = bar.y }
                self?.noteCaptions(request.results ?? [], landscape: landscape)
                guard let data = try? JSONSerialization.data(withJSONObject: body) else { return }
                SharedStore.defaults.set(data, forKey: SharedStore.Key.screenText)
            }
        }
    }

    /// Whether text sits where a video's captions do: centred, in the lower part of the
    /// video (the top third of the screen in portrait). Vision's box, origin bottom-left.
    private static func isCaptionPlace(_ box: CGRect, landscape: Bool) -> Bool {
        let top = 1 - box.maxY
        guard abs(box.midX - 0.5) < 0.18 else { return false }
        return landscape ? (top > 0.6 && top < 0.97) : (top > 0.04 && top < 0.34)
    }

    /// After a full reading: captions on the video start (or keep up) the strip readings.
    private func noteCaptions(_ observations: [VNRecognizedTextObservation], landscape: Bool) {
        guard observations.contains(where: { Self.isCaptionPlace($0.boundingBox, landscape: landscape) }) else { return }
        // The whole band captions can sit in (one line or two, any width).
        captionZone = landscape ? CGRect(x: 0.08, y: 0.03, width: 0.84, height: 0.37) : CGRect(x: 0.08, y: 0.66, width: 0.84, height: 0.3)
        captionsSeenAt = CACurrentMediaTime()
    }

    /// Reads the caption strip alone and hands its text to the app (`screenCaptions`), with
    /// each line's place on the whole screen, as a full reading gives it.
    private func readCaptionStrip(_ pixels: CVPixelBuffer, zone: CGRect, orientation: CGImagePropertyOrientation) {
        let rotated = [.left, .right, .leftMirrored, .rightMirrored].contains(orientation)
        let (w, h) = (CVPixelBufferGetWidth(pixels), CVPixelBufferGetHeight(pixels))
        let landscape = rotated ? h > w : w > h
        let capturedAt = Date().timeIntervalSince1970
        queue.async { [weak self] in
            defer { self?.busy = false }
            autoreleasepool {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = false
                request.recognitionLanguages = Self.textLanguages(for: request)
                // Heights relative to the strip (a caption is about a twentieth of it).
                request.minimumTextHeight = 0.025
                request.regionOfInterest = zone
                let handler = VNImageRequestHandler(cvPixelBuffer: pixels, orientation: orientation, options: [:])
                guard (try? handler.perform([request])) != nil else { return }
                // Boxes come relative to the strip: back to the whole screen.
                let items: [[String: Any]] = (request.results ?? []).prefix(12).compactMap { observation in
                    guard let best = observation.topCandidates(1).first, best.confidence >= 0.3 else { return nil }
                    let text = best.string.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard text.count >= 2 else { return nil }
                    let b = observation.boundingBox
                    let box = CGRect(x: zone.minX + b.minX * zone.width, y: zone.minY + b.minY * zone.height,
                                     width: b.width * zone.width, height: b.height * zone.height)
                    return ["t": text, "x": box.minX, "y": 1 - box.maxY, "w": box.width, "h": box.height]
                }
                let boxes = (request.results ?? []).map { o -> CGRect in
                    let b = o.boundingBox
                    return CGRect(x: zone.minX + b.minX * zone.width, y: zone.minY + b.minY * zone.height, width: b.width * zone.width, height: b.height * zone.height)
                }
                if boxes.contains(where: { Self.isCaptionPlace($0, landscape: landscape) }) { self?.captionsSeenAt = CACurrentMediaTime() }
                guard let data = try? JSONSerialization.data(withJSONObject: ["at": capturedAt, "items": items, "landscape": landscape] as [String: Any]) else { return }
                SharedStore.defaults.set(data, forKey: SharedStore.Key.screenCaptions)
            }
        }
    }

    /// English, plus the scripts of songs' own captions when this iPhone's text reader knows
    /// them (Hindi's Devanagari, Urdu, Punjabi's Gurmukhi aren't known everywhere: without
    /// them those captions come out as nonsense, which the app drops).
    nonisolated(unsafe) private static var chosenLanguages: (codes: [String], at: CFTimeInterval)?
    private static func textLanguages(for request: VNRecognizeTextRequest) -> [String] {
        let now = CACurrentMediaTime()
        if let chosen = chosenLanguages, now - chosen.at < 30 { return chosen.codes }
        let supported = (try? request.supportedRecognitionLanguages()) ?? []
        // The listener's song languages (set in the app), in the text reader's codes.
        let vision = ["hi": "hi-IN", "ur": "ur-PK", "pa": "pa-IN", "ar": "ar-SA", "fa": "fa-IR", "ru": "ru-RU", "uz": "uz-UZ",
                      "zh": "zh-Hans", "ja": "ja-JP", "ko": "ko-KR", "es": "es-ES", "fr": "fr-FR", "pt": "pt-BR", "tr": "tr-TR",
                      "id": "id-ID"]
        let listening = SharedStore.defaults.stringArray(forKey: "listeningLanguages") ?? ["ur", "hi"]
        // Urdu and Punjabi songs are often captioned in Hindi letters.
        let wanted = (listening + (listening.contains { ["ur", "pa"].contains($0) } ? ["hi"] : [])).compactMap { vision[$0] }
        // Languages in other scripts go first: the reader reads letters by its first language,
        // and with English first a Hindi title comes out as Latin nonsense ("aşirr A'aşiur |
        // Baazigar O Baazigar"). English letters still read fine with Hindi first.
        let nonLatin: Set<String> = ["hi", "mr", "ar", "fa", "ru", "uk", "zh", "ja", "ko", "th"]
        var first: [String] = [], after: [String] = ["en-US"]
        for code in wanted where first.count + after.count < 4 {
            guard let match = supported.first(where: { $0 == code }) ?? supported.first(where: { $0.lowercased().hasPrefix(String(code.prefix(2))) }),
                  !first.contains(match), !after.contains(match) else { continue }
            if nonLatin.contains(String(match.prefix(2)).lowercased()) { first.append(match) } else { after.append(match) }
        }
        let codes = first + after
        chosenLanguages = (codes, now)
        return codes
    }

    private var lastCropText = ""
    private var lastCropAt: CFTimeInterval = 0
    private lazy var cropContext = CIContext(options: [.useSoftwareRenderer: false])

    /// Saves the strip of the video where captions sit (only that strip, only when its text
    /// changed, at most every 1.5 s) to the app group, and returns when it was taken.
    private func captionCrop(_ pixels: CVPixelBuffer, orientation: CGImagePropertyOrientation,
                             observations: [VNRecognizedTextObservation], landscape: Bool) -> Double? {
        let now = CACurrentMediaTime()
        guard now - lastCropAt >= 1.5 else { return nil }
        // Captions: centred in the lower part of the video (top third of the screen in portrait).
        let captions = observations.filter { o in
            let b = o.boundingBox, top = 1 - b.maxY, centre = b.midX
            guard abs(centre - 0.5) < 0.18 else { return false }
            return landscape ? (top > 0.6 && top < 0.97) : (top > 0.04 && top < 0.34)
        }
        guard !captions.isEmpty else { return nil }
        let text = captions.compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
        guard text != lastCropText else { return nil }
        var box = captions.map(\.boundingBox).reduce(captions[0].boundingBox) { $0.union($1) }
        box = box.insetBy(dx: -0.03, dy: -box.height * 0.35).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        let image = CIImage(cvPixelBuffer: pixels).oriented(orientation)
        let extent = image.extent
        let rect = CGRect(x: extent.minX + box.minX * extent.width, y: extent.minY + box.minY * extent.height,
                          width: box.width * extent.width, height: box.height * extent.height)
        let strip = image.cropped(to: rect).transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
        let scale = min(1, 1000 / max(1, rect.width))
        let small = strip.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: SharedStore.appGroup)?
                .appendingPathComponent("caption-crop.jpg"),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let data = cropContext.jpegRepresentation(of: small, colorSpace: space,
                                                        options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.8]),
              (try? data.write(to: url, options: .atomic)) != nil else { return nil }
        lastCropText = text
        lastCropAt = now
        return Date().timeIntervalSince1970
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

    #if DEBUG
    /// Development only: every 15 s, the top 40% of the screen (where the video sits),
    /// small, in the App Group, to see what the progress bar looks like. Never sent anywhere.
    private func saveDebugFrame(_ pixels: CVPixelBuffer, at now: CFTimeInterval) {
        guard now - lastDebugFrame > 15,
              let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: SharedStore.appGroup)?
                .appendingPathComponent("debug-frame.jpg") else { return }
        lastDebugFrame = now
        let image = CIImage(cvPixelBuffer: pixels)
        let extent = image.extent
        let top = image.cropped(to: CGRect(x: 0, y: extent.height * 0.6, width: extent.width, height: extent.height * 0.4))
        let scale = 600 / max(1, extent.width)
        let small = top.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let data = debugContext.jpegRepresentation(of: small, colorSpace: space, options: [:]) else { return }
        try? data.write(to: url)
    }
    #endif

    /// Finds a thin red line that starts at the screen's left edge (YouTube's progress bar
    /// across the bottom of the video) and returns how far across it reaches, and the
    /// fraction one step of the scan covers. Nil when there's no such line.
    static func progressBar(in pixels: CVPixelBuffer) -> (fraction: Double, step: Double, y: Double)? {
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        let format = CVPixelBufferGetPixelFormatType(pixels)
        let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels)
        guard width > 100, height > 100 else { return nil }
        // YouTube draws the played part of the bar red (or pink), or white/light grey in
        // some versions and themes, with a dimmer grey track after it.
        let red: (Int, Int) -> Bool
        let white: (Int, Int) -> Bool
        // The unplayed part of a red bar: grey or white, no colour.
        let grey: (Int, Int) -> Bool
        // The unplayed part of a white bar: grey, clearly dimmer than the played part.
        let dimGrey: (Int, Int) -> Bool
        switch format {
        case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange:
            guard let lumaBase = CVPixelBufferGetBaseAddressOfPlane(pixels, 0),
                  let chromaBase = CVPixelBufferGetBaseAddressOfPlane(pixels, 1) else { return nil }
            let luma = lumaBase.assumingMemoryBound(to: UInt8.self), chroma = chromaBase.assumingMemoryBound(to: UInt8.self)
            let lumaRow = CVPixelBufferGetBytesPerRowOfPlane(pixels, 0), chromaRow = CVPixelBufferGetBytesPerRowOfPlane(pixels, 1)
            let neutral: (Int, Int) -> Bool = { x, y in
                let c = (y / 2) * chromaRow + (x / 2) * 2
                return abs(Int(chroma[c]) - 128) < 28 && abs(Int(chroma[c + 1]) - 128) < 28
            }
            // YouTube red (#FF0000) to its pink (#FF2791): strong red chroma, weak blue.
            red = { x, y in
                let c = (y / 2) * chromaRow + (x / 2) * 2
                let cb = Int(chroma[c]), cr = Int(chroma[c + 1]), l = Int(luma[y * lumaRow + x])
                // A thin line shares its half-resolution colour with the rows beside it,
                // which dilutes it: a lower bar than a solid red area would need.
                return cr > 165 && cb < 170 && l > 35
            }
            white = { x, y in Int(luma[y * lumaRow + x]) > 190 && neutral(x, y) }
            grey = neutral
            dimGrey = { x, y in
                let l = Int(luma[y * lumaRow + x])
                return l >= 40 && l <= 170 && neutral(x, y)
            }
        case kCVPixelFormatType_32BGRA:
            guard let base = CVPixelBufferGetBaseAddress(pixels) else { return nil }
            let p = base.assumingMemoryBound(to: UInt8.self), row = CVPixelBufferGetBytesPerRow(pixels)
            red = { x, y in
                let i = y * row + x * 4
                let b = Int(p[i]), g = Int(p[i + 1]), r = Int(p[i + 2])
                return r > 180 && g < 100 && b < 180 && r - g > 120
            }
            white = { x, y in
                let i = y * row + x * 4
                let b = Int(p[i]), g = Int(p[i + 1]), r = Int(p[i + 2])
                return min(r, g, b) > 190 && max(r, g, b) - min(r, g, b) < 30
            }
            grey = { x, y in
                let i = y * row + x * 4
                let b = Int(p[i]), g = Int(p[i + 1]), r = Int(p[i + 2])
                return max(r, g, b) - min(r, g, b) < 30 && g > 60
            }
            dimGrey = { x, y in
                let i = y * row + x * 4
                let b = Int(p[i]), g = Int(p[i + 1]), r = Int(p[i + 2])
                return max(r, g, b) - min(r, g, b) < 30 && g >= 40 && g <= 170
            }
        default:
            return nil
        }
        let step = 2
        let edge = max(4, width / 100)
        let thin = max(6, height / 200)   // a bar is at most a few points tall
        var best: (end: Int, y: Int)?
        // The longest thin line of `played` from the left edge, followed by `track`.
        func scan(_ played: (Int, Int) -> Bool, then track: (Int, Int) -> Bool, mayFinish: Bool) {
            var y = thin
            // The video sits in the top part of the screen in portrait. Every row: the bar
            // is only a few pixels tall.
            while y < height * 3 / 4 - thin {
                defer { y += 1 }
                guard played(edge, y), played(edge / 2, y), !played(edge, y - thin), !played(edge, y + thin) else { continue }
                // Follow the bar to the right, allowing tiny gaps.
                var x = edge, misses = 0, end = edge
                while x < width - 1, misses < 3 {
                    if played(x, y) { end = x; misses = 0 } else { misses += 1 }
                    x += step
                }
                // Very short runs are an icon, not a bar.
                guard end - edge >= width / 50 else { continue }
                // A bar is a thin line all along (not video content), and the rest of the
                // track after it is grey, unless it's played to the end.
                let along = [1, 2, 3].map { edge + (end - edge) * $0 / 4 }
                guard along.allSatisfy({ played($0, y) && !played($0, y - thin) && !played($0, y + thin) }) else { continue }
                let finished = end >= width - step * 3
                if finished {
                    guard mayFinish else { continue }
                } else {
                    // The track carries on for a while after the played part.
                    let after = [3, 6, 10].map { min(width - 1, end + step * $0) }
                    guard after.allSatisfy({ track($0, y) }) else { continue }
                }
                if end > (best?.end ?? -1) { best = (end, y) }
            }
        }
        scan(red, then: grey, mayFinish: true)
        if best == nil {
            // A full-width white line is a divider, not a finished bar.
            scan(white, then: dimGrey, mayFinish: false)
        }
        guard let best else { return nil }
        return (min(1, Double(best.end + 1) / Double(width)), Double(step) / Double(width), Double(best.y) / Double(height))
    }

    private static func orientation(of sampleBuffer: CMSampleBuffer) -> CGImagePropertyOrientation {
        guard let raw = CMGetAttachment(sampleBuffer, key: RPVideoSampleOrientationKey as CFString, attachmentModeOut: nil) as? NSNumber,
              let value = CGImagePropertyOrientation(rawValue: raw.uint32Value) else { return .up }
        return value
    }
}
