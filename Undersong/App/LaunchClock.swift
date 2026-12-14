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
}
