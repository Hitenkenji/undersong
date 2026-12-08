import Foundation

/// The sound the iPhone itself is playing (the YouTube app, Spotify…), handed from the
/// screen reading extension to the app through a file in the App Group.
///
/// ReplayKit gives a broadcast extension this sound separately from the microphone, so
/// Undersong can still hear the song during a phone or FaceTime call (when iOS keeps the
/// mic for the call) and with headphones on. It's also cleaner than the mic: no room noise.
/// 16-bit mono PCM; the file holds at most about 45 seconds and is only read by the app.
enum AppAudioPipe {
    static let maxBytes = 4_000_000

    enum Key {
        /// Changes each time the extension starts a new file.
        static let generation = "appAudioGeneration"
        static let sampleRate = "appAudioRate"
        /// The extension's latest counts, for the app's log.
        static let status = "appAudioStatus"
    }

    static var fileURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: SharedStore.appGroup)?
            .appendingPathComponent("appaudio.pcm")
    }

    /// In the broadcast extension.
    final class Writer {
        private var handle: FileHandle?
        private var written = 0
        private var rate: Double = 0

        func write(_ samples: [Int16], rate: Double) {
            guard !samples.isEmpty, let url = AppAudioPipe.fileURL else { return }
            if handle == nil || written > AppAudioPipe.maxBytes || rate != self.rate { restart(url, rate: rate) }
            guard let handle else { return }
            let data = samples.withUnsafeBufferPointer { Data(buffer: $0) }
            do { try handle.write(contentsOf: data) } catch {
                self.handle = nil
                return
            }
            written += data.count
        }

        func finish() {
            try? handle?.close()
            handle = nil
        }

        private func restart(_ url: URL, rate: Double) {
            try? handle?.close()
            FileManager.default.createFile(atPath: url.path, contents: nil)
            handle = try? FileHandle(forWritingTo: url)
            written = 0
            self.rate = rate
            let d = SharedStore.defaults
            d.set(rate, forKey: Key.sampleRate)
            d.set(Date().timeIntervalSince1970, forKey: Key.generation)
        }
    }

    /// In the app.
    final class Reader {
        private var generation: Double = -1
        private var offset: UInt64 = 0

        /// For the log: the extension's status and the file's age and size.
        var diagnostics: String {
            let status = SharedStore.defaults.string(forKey: Key.status) ?? "no status"
            guard let url = AppAudioPipe.fileURL else { return "no App Group container; extension: \(status)" }
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            let size = (attributes?[.size] as? NSNumber)?.intValue ?? -1
            let age = (attributes?[.modificationDate] as? Date).map { Int(Date().timeIntervalSince($0)) } ?? -1
            return "file age \(age) s, size \(size); extension: \(status)"
        }

        /// Seconds since the extension last wrote, or nil when there's no file.
        var age: TimeInterval? {
            guard let url = AppAudioPipe.fileURL,
                  let modified = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date else { return nil }
            return Date().timeIntervalSince(modified)
        }

        /// What was written since the last read (at most `maxSeconds`, the newest), its
        /// sample rate, and whether this is a new stream.
        func read(maxSeconds: Double = 2) -> (samples: [Int16], rate: Double, restarted: Bool)? {
            let d = SharedStore.defaults
            let gen = d.double(forKey: Key.generation)
            let rate = d.double(forKey: Key.sampleRate)
            guard gen > 0, rate > 0, let url = AppAudioPipe.fileURL, let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }
            guard let end = try? handle.seekToEnd() else { return nil }
            var restarted = false
            if generation < 0 {
                // Just started: skip what's already there (old sound).
                generation = gen
                offset = end - end % 2
                return nil
            }
            if gen != generation || end < offset {
                generation = gen
                offset = 0
                restarted = true
            }
            let available = (end - offset) - (end - offset) % 2
            guard available > 0 else { return nil }
            let cap = UInt64(maxSeconds * rate) * 2
            if available > cap {
                offset += available - cap
                restarted = true
            }
            guard (try? handle.seek(toOffset: offset)) != nil,
                  let data = try? handle.read(upToCount: Int(min(available, cap))), !data.isEmpty else { return nil }
            let usable = data.count - data.count % 2
            offset += UInt64(usable)
            let samples = data.prefix(usable).withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
            return (samples, rate, restarted)
        }
    }
}
