// Hearing the video's own sound on the page, for when it has no captions (and, for songs, to
// check the lyrics against what's really sung). Chrome copies the sound with captureStream(),
// which leaves the video untouched. Firefox and Safari route the <video> through Web Audio and
// on to the speakers, which they allow only for sound the page itself serves (or a blob: stream,
// as YouTube uses), so other players are left alone and the overlay offers captions instead.
(() => {
  const tapped = new WeakMap();
  let shared = null;

  function context() {
    if (!shared || shared.state === "closed") shared = new AudioContext();
    return shared;
  }

  /** Can the element's sound be routed through Web Audio without silencing it? */
  function safeToRoute(media) {
    const src = media.currentSrc || media.src || "";
    if (!src || src.startsWith("blob:") || src.startsWith("data:")) return true;
    if (media.crossOrigin) return true;
    try { return new URL(src, location.href).origin === location.origin; } catch { return false; }
  }

  class PageListener {
    constructor({ mode, onClip, onProblem }) {
      this.onProblem = onProblem;
      const talk = mode === "talk";
      this.clipper = new AudioClips.Clipper({ seconds: talk ? 6 : 8, leadIn: talk ? 1.5 : 0, onClip });
      this.tap = null;
      this.media = null;
      this.watchdog = null;
    }

    get active() { return !!this.tap; }

    async start(media) {
      if (this.media === media && this.tap) return true;
      this.stop();
      this.media = media;
      const { noTap = [] } = await ext.storage.local.get("noTap");
      if (noTap.includes(location.hostname)) { this.onProblem?.("blocked"); return false; }
      const ctx = context();
      if (ctx.state !== "running") await ctx.resume().catch(() => {});
      if (ctx.state !== "running") { this.onProblem?.("gesture"); return false; }
      try {
        let node;
        if (APP.browser === "chrome" && media.captureStream) {
          const stream = media.captureStream();
          if (!stream.getAudioTracks().length) {
            await new Promise((resolve) => {
              stream.addEventListener("addtrack", resolve, { once: true });
              setTimeout(resolve, 1500);
            });
          }
          if (!stream.getAudioTracks().length) throw new Error("no-audio-track");
          node = ctx.createMediaStreamSource(stream);
        } else {
          if (!safeToRoute(media)) { this.onProblem?.("cross-origin"); return false; }
          node = tapped.get(media);
          if (!node) {
            node = ctx.createMediaElementSource(media);
            node.connect(ctx.destination);
            tapped.set(media, node);
          }
        }
        this.tap = AudioClips.tapNode(ctx, node, this.clipper);
      } catch (e) {
        this.onProblem?.(/InvalidState/.test(String(e)) ? "taken" : "unsupported");
        return false;
      }
      // A browser that won't let the sound through gives exact silence: never try that site again.
      this.watchdog = setInterval(async () => {
        const m = this.media;
        if (!this.tap || !m || m.paused || m.muted || m.volume === 0) return;
        if (this.tap.digitalSilence > 5) {
          const { noTap = [] } = await ext.storage.local.get("noTap");
          if (!noTap.includes(location.hostname)) await ext.storage.local.set({ noTap: [...noTap, location.hostname].slice(-50) });
          this.stop();
          this.onProblem?.("silent");
        }
      }, 2000);
      return true;
    }

    /** Starts a new clip (after a seek or a pause, so one clip never spans two places). */
    restart() { this.clipper.reset(); }

    stop() {
      clearInterval(this.watchdog);
      this.watchdog = null;
      this.tap?.stop();
      this.tap = null;
      this.media = null;
      this.clipper.reset();
    }
  }

  globalThis.PageAudio = { PageListener, safeToRoute };
})();
