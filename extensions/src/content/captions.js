// Captions already on the page: a video's whole timed transcript when it can be read (YouTube's
// "Show transcript" panel, or a <track> of captions), else the captions as they appear on the
// player. Read from the page itself, never downloaded from the site.
(() => {
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
  const STAMP = /^\s*(\d{1,2}):(\d{2})(?::(\d{2}))?\s*$/;
  const toSeconds = (m) => (m[3] !== undefined ? +m[1] * 3600 + +m[2] * 60 + +m[3] : +m[1] * 60 + +m[2]);
  const NOISE = /^[\[(]?\s*(music|applause|laughter|instrumental|موسیقی|संगीत|música|موسيقى)\s*[\])]?$/i;
  const clean = (t) => String(t || "").replace(/<[^>]+>/g, " ").replace(/[♪♫]/g, " ").replace(/\s+/g, " ").trim();

  // ---------- YouTube's transcript ----------

  function transcriptSegments() {
    const lines = [];
    for (const node of document.querySelectorAll("ytd-transcript-segment-renderer, ytm-transcript-segment-renderer, transcript-segment-view-model")) {
      let stamp = node.querySelector(".segment-timestamp, [class*=timestamp]")?.textContent?.trim();
      let text = node.querySelector(".segment-text, yt-formatted-string.segment-text, [class*=segment-text]")?.textContent;
      if (!stamp || text === undefined) {
        const parts = (node.innerText || "").split("\n").map((t) => t.trim()).filter(Boolean);
        const i = parts.findIndex((t) => STAMP.test(t));
        if (i < 0) continue;
        stamp = parts[i];
        text = parts.filter((_, k) => k !== i && !/^\d+ (seconds?|minutes?)/.test(parts[k])).join(" ");
      }
      const m = STAMP.exec(stamp || "");
      text = clean(text);
      if (m && text && !NOISE.test(text)) lines.push({ time: toSeconds(m), text });
    }
    const seen = new Set();
    return lines.filter((l) => !seen.has(l.time + l.text) && seen.add(l.time + l.text)).sort((a, b) => a.time - b.time);
  }

  /** Reads the transcript, opening the panel and closing it again if it wasn't open. */
  async function youtubeTranscript() {
    if (!/(^|\.)youtube\.com$/.test(location.hostname)) return [];
    let lines = transcriptSegments();
    if (lines.length) return lines;
    const button =
      document.querySelector("ytd-video-description-transcript-section-renderer button") ||
      [...document.querySelectorAll("button, ytm-button-renderer button, [role=button]")].find((b) =>
        /transcript/i.test(b.getAttribute("aria-label") || b.textContent || ""));
    if (!button) return [];
    const wasOpen = !!document.querySelector("[target-id*=transcript][visibility*=EXPANDED]");
    button.click();
    for (let i = 0; i < 20 && !lines.length; i++) { await sleep(250); lines = transcriptSegments(); }
    if (!wasOpen) {
      const panel = document.querySelector("[target-id*=transcript]");
      const close = panel && [...panel.querySelectorAll("#visibility-button button, button[aria-label]")].find((b) => /close/i.test(b.getAttribute("aria-label") || ""));
      if (close) close.click();
      else if (panel) panel.setAttribute("visibility", "ENGAGEMENT_PANEL_VISIBILITY_HIDDEN");
    }
    return lines;
  }

  // ---------- <track> captions ----------

  async function trackCues(media) {
    if (!media?.textTracks?.length) return [];
    const tracks = [...media.textTracks].filter((t) => t.kind === "captions" || t.kind === "subtitles");
    const track = tracks.find((t) => t.mode === "showing") || tracks[0];
    if (!track) return [];
    if (track.mode === "disabled") track.mode = "hidden"; // loads the cues without showing them
    for (let i = 0; i < 20 && !track.cues?.length; i++) await sleep(100);
    return [...(track.cues || [])]
      .map((c) => ({ time: c.startTime, end: c.endTime, text: clean(c.text) }))
      .filter((c) => c.text && !NOISE.test(c.text));
  }

  /** A whole timed transcript, or [] when the page has none to read. */
  async function timed(media) {
    const yt = await youtubeTranscript().catch(() => []);
    if (yt.length >= 4) return { lines: yt, from: "transcript" };
    const cues = await trackCues(media).catch(() => []);
    if (cues.length >= 4) return { lines: cues, from: "track" };
    return { lines: [], from: null };
  }

  // ---------- Captions as they appear on the player ----------

  const LIVE_SELECTORS = [
    ".ytp-caption-window-container .ytp-caption-segment",
    ".captions-text .caption-visual-line",
    ".vjs-text-track-display div div",
    ".vp-captions span",
    ".jw-text-track-cue",
    ".shaka-text-container span",
    "[data-testid='caption-line']",
  ];

  function visibleCaptionText() {
    for (const sel of LIVE_SELECTORS) {
      const nodes = [...document.querySelectorAll(sel)].filter((n) => n.textContent.trim());
      if (!nodes.length) continue;
      // One caption line per visual line: segments on the same line are joined.
      const byLine = new Map();
      for (const n of nodes) {
        const line = n.closest(".caption-visual-line, .ytp-caption-window-container > div") || n.parentElement;
        byLine.set(line, `${byLine.get(line) || ""} ${n.textContent}`);
      }
      return [...byLine.values()].map(clean).filter(Boolean).join("\n");
    }
    return "";
  }

  const SENTENCE_END = /[.!?।۔؟。！？]["'”’)\]]*$/;
  const words = (t) => clean(t).split(" ").filter(Boolean);
  const key = (w) => TextKit.normalize(w);

  /**
   * Turns the captions on the player into lines. Songs: each caption as it settles is a line.
   * Talk: rolling captions are followed word by word and cut into sentences (a full stop, a
   * pause, or about 18 words), since translating half a sentence loses its meaning.
   */
  class LiveCaptions {
    constructor({ mode, onLine }) {
      this.mode = mode;
      this.onLine = onLine;
      this.last = "";
      this.changedAt = 0;
      this.emitted = "";
      this.tail = [];      // the last words already taken, to find where new ones start
      this.pending = [];
      this.pendingAt = null;
    }
    get available() { return !!visibleCaptionText(); }
    poll(t, now = performance.now()) {
      const text = visibleCaptionText();
      if (text !== this.last) { this.last = text; this.changedAt = now; }
      if (this.mode === "song") {
        // A caption counts once it has stayed for 0.15 s (YouTube draws them in pieces).
        if (text && text !== this.emitted && now - this.changedAt > 150) {
          this.emitted = text;
          this.onLine({ time: t, text: text.replace(/\n/g, " ") });
        }
        return;
      }
      if (text) this.take(words(text.replace(/\n/g, " ")), t);
      this.at = t;
      const quiet = now - this.changedAt;
      const n = this.pending.length;
      if (n && (SENTENCE_END.test(this.pending[n - 1]) && n >= 3 || (quiet > 1500 && n >= 2) || (!text && quiet > 800))) this.flush();
      // Cut for length: words that leave the sentence open ("…and would not") start the next.
      else if (n >= 18) this.flush(TextKit.carryOver(this.pending));
    }
    take(current, t) {
      if (!current.length) return;
      const tail = this.tail.map(key), cur = current.map(key);
      // The longest end of what was taken that the captions on screen start with.
      let overlap = 0;
      for (let k = Math.min(tail.length, cur.length); k > 0; k--) {
        let same = true;
        for (let i = 0; i < k; i++) if (tail[tail.length - k + i] !== cur[i]) { same = false; break; }
        if (same) { overlap = k; break; }
      }
      if (!overlap && tail.length) {
        // Captions that are all already taken (drawn again, or scrolled): nothing new.
        const joined = ` ${tail.join(" ")} `;
        if (joined.includes(` ${cur.join(" ")} `)) return;
        // A caption grown in place ("in the" → "in the name of"): the old words are its start.
        for (let k = Math.min(tail.length, cur.length); k > 0 && !overlap; k--) {
          if (cur.slice(0, k).join(" ") === tail.slice(-k).join(" ")) overlap = k;
        }
      }
      const fresh = current.slice(overlap);
      if (!fresh.length) return;
      if (!this.pending.length) this.pendingAt = t;
      this.pending.push(...fresh);
      this.tail = [...this.tail, ...fresh].slice(-40);
      for (let i = 0; i < this.pending.length - 1; i++) {
        if (SENTENCE_END.test(this.pending[i]) && i >= 2) {
          const rest = this.pending.splice(i + 1);
          this.flush();
          this.pending = rest;
          this.pendingAt = t;
          break;
        }
      }
    }
    flush(keep = 0) {
      if (!this.pending.length) return;
      const kept = keep && this.pending.length - keep >= 3 ? this.pending.splice(this.pending.length - keep) : [];
      const text = this.pending.join(" ");
      const time = this.pendingAt ?? 0;
      this.pending = kept;
      if (kept.length) this.pendingAt = this.at ?? time;
      if (!NOISE.test(text)) this.onLine({ time, text });
    }
    reset() { this.tail = []; this.pending = []; this.emitted = ""; this.last = ""; }
  }

  globalThis.Captions = { timed, youtubeTranscript, trackCues, visibleCaptionText, LiveCaptions };
})();
