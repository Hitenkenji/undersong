import SwiftUI
import WebKit

/// YouTube's official embedded player (the IFrame Player API) in a web view, reporting the
/// video's time several times a second. Nothing is drawn over it and it's never changed:
/// the lyrics go in their own panel below (YouTube's rules for embedded players).
@MainActor
@Observable
final class YouTubePlayer {
    enum State: Int { case unstarted = -1, ended = 0, playing = 1, paused = 2, buffering = 3, cued = 5 }

    private(set) var state: State = .unstarted
    private(set) var time: Double = 0
    private(set) var problem: String?
    /// The time and whether it's playing, several times a second.
    var onTime: ((Double, Bool) -> Void)?
    private(set) var videoID: String?
    @ObservationIgnored fileprivate weak var webView: WKWebView?
    /// Test builds: start playing by itself, this many seconds in (see SimulatedPlay).
    @ObservationIgnored var autoplayFrom: Double?

    /// The page's origin, which YouTube sees as the player's referrer (its rules ask for
    /// the app's bundle id).
    static var origin: String { "https://" + (Bundle.main.bundleIdentifier ?? "com.undersong.app").lowercased() }

    func makeWebView(for id: String) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        if autoplayFrom != nil { config.mediaTypesRequiringUserActionForPlayback = [] }
        let relay = MessageRelay { [weak self] body in self?.handle(body) }
        config.userContentController.add(relay, name: "yt")
        let view = WKWebView(frame: .zero, configuration: config)
        view.isOpaque = false
        view.backgroundColor = .black
        view.scrollView.isScrollEnabled = false
        webView = view
        videoID = id
        view.loadHTMLString(Self.page(videoID: id, autoplayFrom: autoplayFrom), baseURL: URL(string: Self.origin))
        return view
    }

    func load(_ id: String) {
        guard id != videoID else { return }
        videoID = id
        state = .unstarted
        time = 0
        problem = nil
        webView?.evaluateJavaScript("loadVideo('\(id)')")
    }

    /// Moves the video to `seconds` (timing by hand, and test builds).
    func seek(to seconds: Double) {
        webView?.evaluateJavaScript("if (player && player.seekTo) player.seekTo(\(seconds), true)")
    }

    func play() { webView?.evaluateJavaScript("if (player && player.playVideo) player.playVideo()") }
    func pause() { webView?.evaluateJavaScript("if (player && player.pauseVideo) player.pauseVideo()") }
    /// Playback speed (1, 0.75, 0.5): slower while timing a video by hand.
    func setRate(_ rate: Double) { webView?.evaluateJavaScript("if (player && player.setPlaybackRate) player.setPlaybackRate(\(rate))") }

    private func handle(_ body: [String: Any]) {
        switch body["e"] as? String {
        case "time", "state":
            if let t = body["t"] as? Double { time = t }
            if let s = body["s"] as? Int, let new = State(rawValue: s) { state = new }
            onTime?(time, state == .playing)
        case "error":
            let code = body["code"] as? Int ?? 0
            // 101 and 150: the uploader doesn't allow playing it in other apps.
            problem = code == 101 || code == 150 ? "This video can only be played on YouTube." : "YouTube couldn't play this video (error \(code))."
        default:
            break
        }
    }

    static func page(videoID: String, autoplayFrom: Double? = nil) -> String {
        let ready = autoplayFrom.map { "player.seekTo(\($0), true); player.playVideo(); " } ?? ""
        return """
        <!doctype html><html><head>
        <meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1">
        <style>html,body{margin:0;padding:0;background:#000;height:100%;overflow:hidden}#player{position:absolute;top:0;left:0;width:100%;height:100%}</style>
        </head><body><div id="player"></div>
        <script src="https://www.youtube.com/iframe_api"></script>
        <script>
        var player;
        function post(m){ try { window.webkit.messageHandlers.yt.postMessage(m); } catch(e) {} }
        function onYouTubeIframeAPIReady(){
          player = new YT.Player('player', {
            width: '100%', height: '100%', videoId: '\(videoID)',
            playerVars: { playsinline: 1, rel: 0, origin: '\(origin)' },
            events: {
              onReady: function(){ \(ready)setInterval(tick, 200); },
              onStateChange: function(ev){ post({ e: 'state', s: ev.data, t: player.getCurrentTime() }); },
              onError: function(ev){ post({ e: 'error', code: ev.data }); }
            }
          });
        }
        function tick(){ if (player && player.getCurrentTime) post({ e: 'time', t: player.getCurrentTime(), s: player.getPlayerState() }); }
        function loadVideo(id){ if (player && player.cueVideoById) player.cueVideoById(id); }
        </script></body></html>
        """
    }
}

/// Passes the page's messages on without the web view keeping the player alive.
private final class MessageRelay: NSObject, WKScriptMessageHandler {
    let handler: @MainActor ([String: Any]) -> Void
    init(_ handler: @escaping @MainActor ([String: Any]) -> Void) { self.handler = handler }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        MainActor.assumeIsolated { handler(body) }
    }
}

struct YouTubePlayerView: UIViewRepresentable {
    let player: YouTubePlayer
    let videoID: String

    func makeUIView(context: Context) -> WKWebView { player.makeWebView(for: videoID) }
    func updateUIView(_ view: WKWebView, context: Context) { player.load(videoID) }
}
