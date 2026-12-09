import SwiftUI
import WebKit

/// YouTube's official embedded player (the IFrame Player API) in a web view, reporting the
/// video's time several times a second. Nothing is drawn over it and it's never changed:
/// the lyrics go in their own panel below (YouTube's rules for embedded players). A video
/// picked plays at once (the pick is the listener asking for it); the app's own play and
/// pause sit beside the player (see `PlayerDock`).
@MainActor
@Observable
final class YouTubePlayer {
    enum State: Int { case unstarted = -1, ended = 0, playing = 1, paused = 2, buffering = 3, cued = 5 }

    private(set) var state: State = .unstarted
    private(set) var time: Double = 0
    private(set) var problem: String?
    /// The time and whether it's playing, several times a second.
    var onTime: ((Double, Bool) -> Void)?
    /// YouTube's own captions, turned on in the player: the lines showing, each
    /// time they change, with the video's time then. Spoken words appear in them as they're
    /// said, so they're exactly in time, and spelled as the uploader (or YouTube) wrote them.
    var onCaption: ((String, Double) -> Void)?
    /// Whether the video loaded has captions (false as each video loads, true once YouTube
    /// lists its caption tracks).
    var onCaptionTracks: ((Bool) -> Void)?
    /// The player shows YouTube's captions (its documented `cc_load_policy`), when the
    /// video has them: both apps read them as they appear (see `onCaption`).
    static let showsCaptions = true
    private(set) var videoID: String?
    @ObservationIgnored fileprivate weak var webView: WKWebView?
    /// Whether the video has played since it was loaded.
    @ObservationIgnored private var started = false
    @ObservationIgnored private var tapWatcher: TapWatcher?
    /// Test builds: start playing by itself, this many seconds in (see SimulatedPlay).
    @ObservationIgnored var autoplayFrom: Double?
    /// Test builds: the video plays muted (its captions still come), so tests on the Mac
    /// make no sound.
    @ObservationIgnored var startsMuted = false
    /// An ad is playing in the player (its page says so): its captions are left out.
    @ObservationIgnored private var inAd = false
    #if DEBUG
    /// Test builds: when the page last sent the time, and when buffering began, to tell
    /// a stalled video or page apart from the app falling behind.
    @ObservationIgnored private var lastPageAt: Date?
    @ObservationIgnored private var bufferingSince: (at: Date, t: Double)?
    #endif

    /// The page's origin, which YouTube sees as the player's referrer (its rules ask for
    /// the app's bundle id).
    static var origin: String { "https://" + (Bundle.main.bundleIdentifier ?? "com.undersong.app").lowercased() }

    func makeWebView(for id: String) -> WKWebView {
        state = .unstarted
        started = false
        onCaptionTracks?(false)
        wantsPlay = true
        time = 0
        problem = nil
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        // A video picked, or a tap on play (YouTube's or the app's), is the listener asking
        // for it, but the player starts the video only after loading it, and by then WebKit
        // no longer counts the tap: with its default rule the video stayed paused.
        config.mediaTypesRequiringUserActionForPlayback = []
        // An iPad's web views ask for desktop pages by default, and YouTube's desktop player
        // sat buffering there (on the iPad Simulator it never started): ask for the phone's
        // player, the one whose captions are read below, on every device.
        config.defaultWebpagePreferences.preferredContentMode = .mobile
        let relay = MessageRelay { [weak self] body in self?.handle(body) }
        config.userContentController.add(relay, name: "yt")
        if Self.showsCaptions {
            // Reads the captions YouTube's player shows (in its own frame), never changing them.
            config.userContentController.addUserScript(WKUserScript(source: Self.captionReader, injectionTime: .atDocumentEnd, forMainFrameOnly: false))
        }
        let view = WKWebView(frame: .zero, configuration: config)
        view.isOpaque = false
        view.backgroundColor = .black
        view.scrollView.isScrollEnabled = false
        // Taps still go to YouTube's player; this only notices them.
        let watcher = TapWatcher { [weak self] in self?.tapped() }
        let tap = UITapGestureRecognizer(target: watcher, action: #selector(TapWatcher.fire))
        tap.cancelsTouchesInView = false
        tap.delegate = watcher
        view.addGestureRecognizer(tap)
        tapWatcher = watcher
        webView = view
        videoID = id
        view.loadHTMLString(Self.page(videoID: id, autoplayFrom: autoplayFrom, muted: startsMuted), baseURL: URL(string: Self.origin))
        return view
    }

    func load(_ id: String) {
        guard id != videoID else { return }
        videoID = id
        state = .unstarted
        started = false
        onCaptionTracks?(false)
        wantsPlay = true
        time = 0
        problem = nil
        webView?.evaluateJavaScript("loadVideo('\(id)')")
    }

    /// Playing, or about to (loading after play was asked for).
    var isPlaying: Bool { state == .playing || (state == .buffering && wantsPlay) }
    /// Play was asked for last (not pause): the button shows pause straight away.
    @ObservationIgnored private var wantsPlay = true
    @ObservationIgnored private var pauseAskedAt: Date?

    /// The app's own play and pause button: one tap, whatever YouTube's player shows.
    func togglePlay() {
        if isPlaying {
            wantsPlay = false
            state = .paused
            pause()
        } else {
            wantsPlay = true
            if state == .ended { seek(to: 0) }
            state = .buffering
            play()
        }
    }

    /// Moves the video to `seconds` (timing by hand, and test builds).
    func seek(to seconds: Double) {
        webView?.evaluateJavaScript("if (player && player.seekTo) player.seekTo(\(seconds), true)")
    }

    func play() {
        wantsPlay = true
        pauseAskedAt = nil
        webView?.evaluateJavaScript("if (player && player.playVideo) player.playVideo()")
    }
    func pause() {
        wantsPlay = false
        pauseAskedAt = Date()
        webView?.evaluateJavaScript("if (player && player.pauseVideo) player.pauseVideo()")
    }
    /// Playback speed (1, 0.75, 0.5): slower while timing a video by hand.
    func setRate(_ rate: Double) { webView?.evaluateJavaScript("if (player && player.setPlaybackRate) player.setPlaybackRate(\(rate))") }

    /// A tap on the player before the video has ever played: YouTube's player starts it.
    /// If it hasn't a moment later (still loading aside), the app does, as a backstop.
    private func tapped() {
        guard !started, problem == nil else { return }
        Task { [weak self] in
            for _ in 0..<6 {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !self.started, self.problem == nil else { return }
                if self.state == .buffering { continue }
                print("[Undersong] watch: a tap on the player didn't start the video: starting it")
                self.play()
                return
            }
        }
    }

    private func handle(_ body: [String: Any]) {
        switch body["e"] as? String {
        case "time", "state":
            if let t = body["t"] as? Double { time = t }
            #if DEBUG
            noteStalls(body)
            #endif
            if let s = body["s"] as? Int, let new = State(rawValue: s) {
                // Pause asked for a moment ago and on its way: the button doesn't flicker back.
                let pausing = new == .playing && body["e"] as? String == "time"
                    && pauseAskedAt.map { Date().timeIntervalSince($0) < 1.5 } == true
                if !pausing { state = new }
                // Played or paused with YouTube's own controls.
                if body["e"] as? String == "state", new == .playing || new == .paused { wantsPlay = new == .playing }
            }
            if state == .playing { started = true }
            onTime?(time, state == .playing)
        case "cc":
            guard let text = body["text"] as? String else { return }
            // An ad's captions (an ad playing before the video, or partway) aren't the video's.
            if body["ad"] as? Bool == true {
                if !inAd { print("[Undersong] watch: an ad is playing: its captions are left out") }
                inAd = true
                return
            }
            if inAd { print("[Undersong] watch: the ad is over") }
            inAd = false
            onCaption?(text, body["t"] as? Double ?? time)
        case "cctracks":
            let list = body["list"] as? String ?? "[]"
            print("[Undersong] watch: the video's caption tracks: \(list)")
            onCaptionTracks?(list != "[]")
        case "error":
            let code = body["code"] as? Int ?? 0
            // 101 and 150: the uploader doesn't allow playing it in other apps.
            problem = code == 101 || code == 150 ? "This video can only be played on YouTube." : "YouTube couldn't play this video (error \(code))."
        default:
            break
        }
    }

    #if DEBUG
    private func noteStalls(_ body: [String: Any]) {
        let now = Date()
        if let last = lastPageAt, now.timeIntervalSince(last) > 1 {
            print(String(format: "[Undersong] watch: the player's page sent nothing for %.1f s (to %.1f s)", now.timeIntervalSince(last), time))
        }
        lastPageAt = now
        guard let s = body["s"] as? Int else { return }
        if s == State.buffering.rawValue {
            if bufferingSince == nil, started {
                bufferingSince = (now, time)
                print(String(format: "[Undersong] watch: the video is buffering at %.1f s", time))
            }
        } else if let since = bufferingSince {
            bufferingSince = nil
            print(String(format: "[Undersong] watch: the video went on at %.1f s after %.1f s of buffering", time, now.timeIntervalSince(since.at)))
        }
    }
    #endif

    static func page(videoID: String, autoplayFrom: Double? = nil, muted: Bool = false) -> String {
        // Test builds: the caption track asked for (the documented `cc_lang_pref`), so a
        // video's Hindi or English track can be tested on purpose.
        #if DEBUG
        let captionLanguage = ProcessInfo.processInfo.environment["UNDERSONG_WATCH_CC"]
            .map { $0.filter { $0.isLetter || $0 == "-" } }.flatMap { $0.isEmpty ? nil : ", cc_lang_pref: '\($0)'" } ?? ""
        #else
        let captionLanguage = ""
        #endif
        // The video picked plays as soon as the player is ready (from a point, in test builds).
        let ready = (muted ? "player.mute(); " : "")
            + (autoplayFrom.map { "player.seekTo(\($0), true); player.playVideo(); " } ?? "player.playVideo(); ")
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
            playerVars: { playsinline: 1, rel: 0, origin: '\(origin)'\(showsCaptions ? ", cc_load_policy: 1" : "")\(captionLanguage) },
            events: {
              onReady: function(){ \(ready)setInterval(tick, 200); },
              onApiChange: function(){ try { var l = player.getOption('captions', 'tracklist'); if (l) post({ e: 'cctracks', list: JSON.stringify(l.map(function(t){ return t.languageCode + (t.kind ? '/' + t.kind : ''); })) }); } catch(e) {} },
              onStateChange: function(ev){ post({ e: 'state', s: ev.data, t: player.getCurrentTime() }); },
              onError: function(ev){ post({ e: 'error', code: ev.data }); }
            }
          });
        }
        function tick(){ if (player && player.getCurrentTime) post({ e: 'time', t: player.getCurrentTime(), s: player.getPlayerState() }); }
        function loadVideo(id){ if (player && player.loadVideoById) player.loadVideoById(id); }
        </script></body></html>
        """
    }
}

extension YouTubePlayer {
    /// Runs in YouTube's player frame only: posts the caption lines showing whenever they
    /// change (a word added, a new line), with the video's time. Reads, never changes.
    static let captionReader = """
    (function(){
      if (!/(^|\\.)youtube(-nocookie)?\\.com$/.test(location.hostname) || location.pathname.indexOf('/embed/') !== 0) return;
      var last = null, lastAd = false, queued = false;
      function read(){
        queued = false;
        var lines = [];
        document.querySelectorAll('.caption-window').forEach(function(w){
          var rows = w.querySelectorAll('.caption-visual-line');
          if (rows.length) { rows.forEach(function(r){ var t = (r.textContent || '').trim(); if (t) lines.push(t); }); }
          else { var t = (w.textContent || '').trim(); if (t) lines.push(t); }
        });
        var text = lines.join('\\n');
        // An ad playing first (or partway): its captions aren't the video's.
        var ad = !!document.querySelector('.ad-showing, .ad-interrupting');
        if (text === last && ad === lastAd) return;
        last = text;
        lastAd = ad;
        var v = document.querySelector('video');
        try { window.webkit.messageHandlers.yt.postMessage({ e: 'cc', text: text, t: v ? v.currentTime : -1, ad: ad }); } catch (e) {}
      }
      new MutationObserver(function(){ if (!queued) { queued = true; setTimeout(read, 40); } })
        .observe(document.documentElement, { childList: true, subtree: true, characterData: true });
    })();
    """
}

/// Notices taps on the web view without taking them from it.
private final class TapWatcher: NSObject, UIGestureRecognizerDelegate {
    let onTap: @MainActor () -> Void
    init(_ onTap: @escaping @MainActor () -> Void) { self.onTap = onTap }
    @objc func fire() { MainActor.assumeIsolated { onTap() } }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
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
