import CallKit

/// Knows when a phone, FaceTime or VoIP call is in progress. During a call iOS keeps the
/// microphone for the call, so Undersong pauses listening instead of showing an error and
/// picks up again by itself when the call ends.
final class CallMonitor: NSObject, CXCallObserverDelegate {
    private let observer = CXCallObserver()
    /// Called on the main queue whenever a call starts or ends.
    var onChange: ((_ onCall: Bool) -> Void)?

    override init() {
        super.init()
        observer.setDelegate(self, queue: .main)
    }

    var isOnCall: Bool { observer.calls.contains { !$0.hasEnded } }

    func callObserver(_ callObserver: CXCallObserver, callChanged call: CXCall) {
        onChange?(isOnCall)
    }
}
