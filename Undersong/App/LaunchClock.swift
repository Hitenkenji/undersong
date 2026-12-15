import Darwin
import Foundation

/// How long after the process started each step of a launch came, in the log
/// ("[Undersong] launch: home shown at 1.84 s"): what the launch screen waits on, measured
/// on any build, the Simulator in CI included (.github/launch).
enum LaunchClock {
    /// When the kernel started this process, before any of its code ran.
    static let processStart: Date? = {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0 else { return nil }
        let started = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: Double(started.tv_sec) + Double(started.tv_usec) / 1_000_000)
    }()

    private static let lock = NSLock()
    nonisolated(unsafe) private static var marked: Set<String> = []

    /// Seconds since the process started.
    static var elapsed: TimeInterval? { processStart.map { Date().timeIntervalSince($0) } }

    /// Logs `step` the first time it's reached in this launch.
    static func mark(_ step: String) {
        guard let elapsed else { return }
        let first = lock.withLock { marked.insert(step).inserted }
        guard first else { return }
        print(String(format: "[Undersong] launch: %@ at %.2f s", step, elapsed))
    }

    // MARK: First switch to a tab

    nonisolated(unsafe) private static var switchedAt: [String: Date] = [:]

    /// A tab was chosen. Only the first switch to each is timed: that's when its screen is made.
    static func switched(to tab: String) {
        lock.withLock { if switchedAt[tab] == nil { switchedAt[tab] = Date() } }
    }

    /// The tab's screen appeared: logs how long after the switch it was on screen (at the end
    /// of the update that drew it), the first time only.
    static func shown(_ tab: String) {
        guard lock.withLock({ marked.insert("tab " + tab).inserted }), let at = lock.withLock({ switchedAt[tab] }) else { return }
        DispatchQueue.main.async {
            print(String(format: "[Undersong] tab: %@ shown %.2f s after switching to it", tab, Date().timeIntervalSince(at)))
        }
    }

    /// For the launch profile in CI only, from launch arguments no one else passes
    /// ("-UndersongTestOpenWatchAfter 5"): seconds after the tabs appear to switch to Watch
    /// by itself, so the first switch can be timed without a finger.
    static var testOpenWatchAfter: Double { UserDefaults.standard.double(forKey: "UndersongTestOpenWatchAfter") }
    /// The same, "-UndersongTestNoPrewarm YES": text input isn't made ahead (see `InputPrewarm`),
    /// to measure what that saves.
    static var testNoPrewarm: Bool { UserDefaults.standard.bool(forKey: "UndersongTestNoPrewarm") }
}
