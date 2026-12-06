#if DEBUG
import Foundation
import UIKit

/// Test builds only (compiled out of App Store builds): sends the app's decision log for
/// each run to Undersong's server, so a problem can be found from what the app decided
/// (the title it read, the lyrics it chose and why, timing fixes), without the phone
/// tethered to a Mac. No audio, and no lyric text: lines that carry sung or shown words
/// keep only how many words there were, and quoted text and Hindi or Urdu letters are
/// taken out before anything leaves the phone.
///
/// It reads the app's own `[Undersong]` lines from its standard output, which it passes
/// on unchanged, so the Xcode console still shows everything.
final class TestLog: @unchecked Sendable {
    static let shared = TestLog()
    static let offKey = "testLogsOff"

    private let lock = NSLock()
    private var pending: [String] = []
    private var partial = ""
    private var part = 0
    private var console: Int32 = -1
    private let run = ISO8601DateFormatter().string(from: Date())
    private var timer: Timer?
    private var started = false
    private var flusher: DispatchSourceTimer?
    private var pipe: Pipe?

    static var isOn: Bool { !UserDefaults.standard.bool(forKey: offKey) }

    func start() {
        guard !started, CloudConfig.baseURL != nil else { return }
        started = true
        // With no console attached (a Simulator launch, or the Mac's console detached),
        // writing to the original output raises SIGPIPE, which would end the app.
        signal(SIGPIPE, SIG_IGN)
        setvbuf(stdout, nil, _IOLBF, 0)
        // Kept for the life of the app: a Pipe that's let go closes its ends, and then
        // every print hits a closed pipe.
        let pipe = Pipe()
        self.pipe = pipe
        console = dup(STDOUT_FILENO)
        _ = fcntl(console, F_SETNOSIGPIPE, 1)
        _ = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        dup2(pipe.fileHandleForWriting.fileDescriptor, STDOUT_FILENO)
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self, !data.isEmpty else { return }
            data.withUnsafeBytes { _ = write(self.console, $0.baseAddress, data.count) }
            self.take(String(decoding: data, as: UTF8.self))
        }
        // print() keeps its own buffer when the output isn't a terminal: push it through
        // every second so lines arrive while they're fresh.
        let flusher = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        flusher.schedule(deadline: .now() + 1, repeating: 1)
        flusher.setEventHandler { fflush(stdout) }
        flusher.resume()
        self.flusher = flusher
        DispatchQueue.main.async {
            self.timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.send() }
            NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                self?.send()
            }
        }
    }

    private func take(_ text: String) {
        lock.lock(); defer { lock.unlock() }
        let lines = (partial + text).components(separatedBy: "\n")
        partial = lines.last ?? ""
        for line in lines.dropLast() where line.contains("[Undersong]") {
            pending.append(Self.redact(line))
            // A simulated or scripted Watch play on the Mac also keeps the whole line in a file there, for its
            // harness to read (it stays on the Mac).
            if SimulatedPlay.isOn || SimulatedPlay.watchID != nil { Self.keepLocally(line) }
            // Every test build also keeps its own redacted log on the phone, for the Mac to
            // copy off when the upload or the device console misses a run.
            Self.keepOnPhone(Self.redact(line))
        }
        if pending.count > 5000 { pending.removeFirst(pending.count - 5000) }
    }

    private static let localFile: FileHandle? = {
        guard let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: SharedStore.appGroup)?
            .appendingPathComponent("Library/simulated-play.log") else { return nil }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        return try? FileHandle(forWritingTo: url)
    }()

    private static let phoneFile: FileHandle? = {
        guard let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: SharedStore.appGroup)?
            .appendingPathComponent("Library/device-play.log") else { return nil }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Started afresh past 8 MB, the last one kept as device-play.old.log.
        if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 8_000_000 {
            let old = url.deletingLastPathComponent().appendingPathComponent("device-play.old.log")
            try? FileManager.default.removeItem(at: old)
            try? FileManager.default.moveItem(at: url, to: old)
        }
        if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
        guard let handle = try? FileHandle(forWritingTo: url) else { return nil }
        _ = try? handle.seekToEnd()
        return handle
    }()

    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        f.timeZone = TimeZone(identifier: "UTC")
        return f
    }()

    private static func keepOnPhone(_ line: String) {
        try? phoneFile?.write(contentsOf: Data((stamp.string(from: .now) + "Z " + line + "\n").utf8))
    }

    private static func keepLocally(_ line: String) {
        try? localFile?.write(contentsOf: Data((line + "\n").utf8))
    }

    /// Markers of lines whose rest is sung, shown or captioned words.
    static let wordMarkers = ["identifying by words", "singing online", "heard line", "shown:", "screen captions",
                              "words vs", "words search skipped", "transcri", "caption", "translat", "has stayed on screen",
                              "own text read back", "appendHeard", "words:"]

    static func redact(_ line: String) -> String {
        var line = line
        if let marker = wordMarkers.first(where: { line.localizedCaseInsensitiveContains($0) }),
           let range = line.range(of: marker, options: .caseInsensitive) {
            let rest = line[range.upperBound...]
            // The words start after the marker's own colon ("shown:") or the next one.
            let head: Substring, words: Substring
            if marker.hasSuffix(":") {
                (head, words) = (line[..<range.upperBound], rest)
            } else if let colon = rest.firstIndex(of: ":") {
                (head, words) = (line[...colon], rest[rest.index(after: colon)...])
            } else {
                (head, words) = (line[...], "")
            }
            if !words.isEmpty {
                line = String(head) + " (\(words.split(whereSeparator: \.isWhitespace).count) words)"
            }
        }
        line = line.replacingOccurrences(of: #""[^"]*""#, with: "\"…\"", options: .regularExpression)
        line = line.replacingOccurrences(of: #"[^\u{0000}-\u{024F}\u{2000}-\u{27FF}\s]+"#, with: "·", options: .regularExpression)
        return String(line.prefix(400))
    }

    func send() {
        guard Self.isOn, let base = CloudConfig.baseURL else { return }
        lock.lock()
        let lines = pending
        pending = []
        part += 1
        let part = self.part
        lock.unlock()
        guard !lines.isEmpty else { return }
        let body: [String: Any] = [
            "run": run, "part": part, "lines": lines,
            "app": (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                + " (" + (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") + ")",
            "device": UIDevice.current.model + " iOS " + UIDevice.current.systemVersion,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return }
        var request = URLRequest(url: base.appendingPathComponent("v1/testlog"), timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token = CloudConfig.token { request.setValue(token, forHTTPHeaderField: "X-Undersong-Token") }
        request.httpBody = data
        Task.detached {
            let status = ((try? await URLSession.shared.data(for: request))?.1 as? HTTPURLResponse)?.statusCode ?? 0
            if status != 200 {
                // Keep them for the next try.
                self.lock.lock(); self.pending.insert(contentsOf: lines, at: 0); self.lock.unlock()
            }
        }
    }
}
#endif
