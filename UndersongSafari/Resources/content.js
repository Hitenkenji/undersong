// Undersong overlay for Safari: a draggable, resizable, see-through lyrics card on top of
// YouTube, Spotify Web, SoundCloud and other players. Lines follow the page's own media
// clock, so sync works perfectly even with headphones.
(() => {
  if (window.top !== window || document.getElementById("undersong-root")) return;

  const send = (msg) => browser.runtime.sendMessage(msg);
  const store = browser.storage.local;
  const RTL = /[֐-ࣿיִ-ﻼ]/;

  const state = {
    enabled: false,
    song: null,          // { title, artist, duration, key }
    lines: [],           // [{ time, text, translit, translation }]
    source: null,        // "community" | "captions"
    index: -1,
    status: null,
    prefs: { opacity: 0.88, x: null, y: null, w: 380, original: true, karaoke: true, translation: true, collapsed: false },
  };

  // ---------- UI ----------
  const root = document.createElement("div");
  root.id = "undersong-root";
  root.innerHTML = `
    <div class="us-card" role="dialog" aria-label="UnderSong lyrics">
      <div class="us-bar">
        <span class="us-logo">〰</span>
        <span class="us-title">UnderSong</span>
        <span class="us-badge"></span>
        <button class="us-btn us-collapse" title="Collapse">–</button>
        <button class="us-btn us-close" title="Close">×</button>
      </div>
      <div class="us-body">
        <div class="us-line us-original"></div>
        <div class="us-line us-translit"></div>
        <div class="us-line us-translation"></div>
        <div class="us-next"></div>
        <div class="us-status"></div>
      </div>
      <div class="us-controls">
        <label title="Transparency">◐ <input class="us-opacity" type="range" min="20" max="100"></label>
        <button class="us-chip" data-layer="original">Original</button>
        <button class="us-chip" data-layer="karaoke">Karaoke</button>
        <button class="us-chip" data-layer="translation">Translation</button>
      </div>
    </div>`;
  const $ = (s) => root.querySelector(s);
  const card = $(".us-card");

  function applyPrefs() {
    const p = state.prefs;
    card.style.setProperty("--us-alpha", String(p.opacity));
    $(".us-opacity").value = Math.round(p.opacity * 100);
    card.style.width = `${p.w}px`;
    if (p.x !== null) {
      card.style.left = `${Math.min(p.x, innerWidth - 120)}px`;
      card.style.top = `${Math.min(p.y, innerHeight - 60)}px`;
      card.style.right = "auto";
      card.style.bottom = "auto";
    }
    card.classList.toggle("collapsed", p.collapsed);
    for (const chip of root.querySelectorAll(".us-chip")) chip.classList.toggle("on", !!p[chip.dataset.layer]);
    $(".us-original").hidden = !p.original;
    $(".us-translit").hidden = !p.karaoke;
    $(".us-translation").hidden = !p.translation;
  }
  const savePrefs = () => store.set({ usPrefs: state.prefs });

  // Drag anywhere on the title bar; snap softly to edges.
  let drag = null;
  $(".us-bar").addEventListener("pointerdown", (e) => {
    if (e.target.closest("button")) return;
    const r = card.getBoundingClientRect();
    drag = { dx: e.clientX - r.left, dy: e.clientY - r.top };
    card.setPointerCapture(e.pointerId);
  });
  card.addEventListener("pointermove", (e) => {
    if (!drag) return;
    state.prefs.x = Math.max(0, Math.min(innerWidth - 80, e.clientX - drag.dx));
    state.prefs.y = Math.max(0, Math.min(innerHeight - 40, e.clientY - drag.dy));
    applyPrefs();
  });
  card.addEventListener("pointerup", () => {
    if (!drag) return;
    drag = null;
    const r = card.getBoundingClientRect();
    if (r.left < 24) state.prefs.x = 8;
    if (innerWidth - r.right < 24) state.prefs.x = innerWidth - r.width - 8;
    applyPrefs();
    savePrefs();
  });
  new ResizeObserver(() => {
    const w = Math.round(card.getBoundingClientRect().width);
    if (w && Math.abs(w - state.prefs.w) > 4) { state.prefs.w = w; savePrefs(); }
  }).observe(card);

  $(".us-opacity").addEventListener("input", (e) => { state.prefs.opacity = e.target.value / 100; applyPrefs(); savePrefs(); });
  $(".us-collapse").addEventListener("click", () => { state.prefs.collapsed = !state.prefs.collapsed; applyPrefs(); savePrefs(); });
  $(".us-close").addEventListener("click", () => setEnabled(false));
  for (const chip of root.querySelectorAll(".us-chip")) {
    chip.addEventListener("click", () => { state.prefs[chip.dataset.layer] = !state.prefs[chip.dataset.layer]; applyPrefs(); savePrefs(); });
  }

  function render() {
    const line = state.lines[state.index];
    const next = state.lines[state.index + 1];
    const original = $(".us-original");
    original.textContent = line ? line.text || "♪" : state.song ? "♪" : "Play a song to begin";
    original.dir = line && RTL.test(line.text) ? "rtl" : "ltr";
    $(".us-translit").textContent = line && line.translit && line.translit !== line.text ? line.translit : "";
    $(".us-translation").textContent = line?.translation || "";
    $(".us-next").textContent = next?.text || "";
    $(".us-next").dir = next && RTL.test(next.text) ? "rtl" : "ltr";
    $(".us-title").textContent = state.song ? `${state.song.title}${state.song.artist ? " · " + state.song.artist : ""}` : "UnderSong";
    $(".us-badge").textContent = { captions: "Captions", community: "Community", transcript: "Transcript" }[state.source] || "";
    $(".us-status").textContent = state.status || "";
  }

  // ---------- Song detection ----------
  function media() {
    const all = [...document.querySelectorAll("video, audio")];
    return all.find((m) => !m.paused) || all[0] || null;
  }

  function currentSong() {
    const md = navigator.mediaSession?.metadata;
    let title = md?.title, artist = md?.artist;
    if (!title && location.hostname.includes("youtube.com")) {
      title = document.querySelector("h1.ytd-watch-metadata, #title h1")?.textContent?.trim();
      artist = document.querySelector("#owner #channel-name a, ytd-channel-name a")?.textContent?.trim()?.replace(/ - Topic$/, "");
    }
    if (!title) return null;
    const rawTitle = title;
    // "Artist - Song (Official Video)" → title/artist
    title = title.replace(/\s*[\(\[](official|lyric|lyrics|audio|video|hd|4k)[^\)\]]*[\)\]]/gi, "").trim();
    if (!artist && title.includes(" - ")) [artist, title] = title.split(" - ", 2).map((s) => s.trim());
    const m = media();
    const duration = m && isFinite(m.duration) ? m.duration : null;
    return { title, rawTitle, artist: artist || "", duration, key: `meta:${(artist || "").toLowerCase()}|${title.toLowerCase()}` };
  }

  async function loadSong(song) {
    state.song = song;
    state.lines = [];
    state.index = -1;
    state.source = null;
    state.status = "Finding the words…";
    render();

    const gate = await send({ type: "useSong", key: song.key });
    if (gate && gate.allowed === false) {
      state.status = "You've used today's free songs. Open the UnderSong app to go Pro.";
      return render();
    }

    // Let the app know too, so its floating window and Lock Screen follow this video.
    send({ type: "titleHint", title: song.rawTitle || song.title, url: location.href });

    const status = (await send({ type: "status" })) || {};
    let lines = [];
    // Best source: the video's own transcript, timed to this exact video (mashups, live
    // versions and remixes included). Read from the page, never downloaded from YouTube.
    const transcript = await readTranscript();
    if (song !== state.song) return;
    if (transcript.length >= 4) { lines = transcript; state.source = "transcript"; }
    if (!lines.length && status.communityLyrics) {
      const record = await send({ type: "lyrics", song });
      const text = record?.syncedLyrics || record?.plainLyrics;
      if (text) { lines = UndersongLRC.parse(text); state.source = "community"; }
    }
    if (!lines.length) {
      state.source = "captions";
      state.status = captionsAvailable() ? null
        : status.communityLyricsAvailable ? "Turn on captions (CC), or enable community lyrics in the UnderSong app."
        : "Turn on the video's captions (CC) to see the words here.";
      return render();
    }
    state.lines = lines.map((l) => ({ ...l }));
    state.status = null;
    render();
    await annotate(state.lines, status.targetLanguage || "en");
  }

  /** Adds karaoke spelling (native rules) and translations (app's translator) to lines. */
  async function annotate(lines, target) {
    const texts = lines.map((l) => l.text);
    const roman = await send({ type: "romanize", lines: texts });
    if (roman?.lines) roman.lines.forEach((t, i) => { if (lines[i]) lines[i].translit = t; });
    render();
    const reply = await send({
      type: "translate",
      request: { song: { title: state.song?.title || "", artist: state.song?.artist || "" }, target, lines: texts, includePoetic: false, includeNotes: false },
    });
    if (reply?.lines) reply.lines.forEach((t) => { if (lines[t.index]) lines[t.index].translation = t.meaning; });
    else if (reply?.error) state.status = reply.error;
    render();
  }

  // ---------- Transcript (YouTube "Show transcript") ----------
  const STAMP = /^\s*(\d{1,2}):(\d{2})(?::(\d{2}))?\s*$/;
  const seconds = (m) => (m[3] !== undefined ? (+m[1] * 3600 + +m[2] * 60 + +m[3]) : (+m[1] * 60 + +m[2]));

  /** Timed lines from the transcript panel, desktop or mobile layout. */
  function transcriptSegments() {
    const nodes = [...document.querySelectorAll("*")].filter((n) => /transcript-segment/i.test(n.tagName));
    const lines = [];
    for (const node of nodes) {
      const parts = (node.innerText || "").split("\n").map((t) => t.trim()).filter(Boolean);
      const stampIndex = parts.findIndex((t) => STAMP.test(t));
      if (stampIndex < 0) continue;
      const text = parts.filter((_, i) => i !== stampIndex && !/^\d+ (seconds?|minutes?)/.test(parts[i])).join(" ")
        .replace(/[♪\[\]]/g, " ").replace(/\s+/g, " ").trim();
      if (text && !/^\(?(music|applause|instrumental)\)?$/i.test(text)) {
        lines.push({ time: seconds(STAMP.exec(parts[stampIndex])), text });
      }
    }
    // De-duplicate and order.
    const seen = new Set();
    return lines.filter((l) => !seen.has(l.time + l.text) && seen.add(l.time + l.text)).sort((a, b) => a.time - b.time);
  }

  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

  /** Reads the transcript if it's open; otherwise opens it, reads it, and closes it again. */
  async function readTranscript() {
    if (!location.hostname.includes("youtube.com")) return [];
    let lines = transcriptSegments();
    if (lines.length) return lines;
    const open = [...document.querySelectorAll("button, ytd-button-renderer, ytm-button-renderer, [role=button]")]
      .find((b) => /show transcript|transcript/i.test(b.getAttribute("aria-label") || b.textContent || "") && b.offsetParent !== null);
    if (!open) return [];
    open.click();
    for (let i = 0; i < 12 && !lines.length; i++) { await sleep(300); lines = transcriptSegments(); }
    // Put the page back the way it was.
    const panel = document.querySelector("[target-id*=transcript], ytd-engagement-panel-section-list-renderer[visibility*=EXPANDED], ytm-engagement-panel");
    const close = panel && [...panel.querySelectorAll("button, [role=button]")].find((b) => /close/i.test(b.getAttribute("aria-label") || ""));
    if (close) close.click();
    return lines;
  }

  // ---------- Captions fallback (YouTube) ----------
  function captionsAvailable() { return !!document.querySelector(".ytp-caption-segment"); }
  let lastCaption = "";
  function readCaptions() {
    const text = [...document.querySelectorAll(".ytp-caption-segment")].map((s) => s.textContent).join(" ").trim();
    if (!text || text === lastCaption) return;
    lastCaption = text;
    const m = media();
    const line = { time: m ? m.currentTime : null, text };
    state.lines.push(line);
    state.index = state.lines.length - 1;
    state.status = null;
    render();
    send({ type: "status" }).then((s) => annotate([line], s?.targetLanguage || "en"));
  }

  // ---------- Main loop ----------
  let timer = null;
  function tick() {
    const song = currentSong();
    if (song && (!state.song || song.key !== state.song.key)) { loadSong(song); return; }
    if (state.source === "captions") return readCaptions();
    const m = media();
    if (!m || !state.lines.length) return;
    const i = UndersongLRC.indexAt(state.lines, m.currentTime + 0.15);
    if (i !== state.index) { state.index = i; render(); }
  }

  function setEnabled(on) {
    state.enabled = on;
    store.set({ usEnabled: on });
    if (on) {
      if (!root.isConnected) document.documentElement.appendChild(root);
      applyPrefs();
      render();
      timer = timer || setInterval(tick, 250);
      tick();
    } else {
      root.remove();
      clearInterval(timer);
      timer = null;
    }
  }

  browser.runtime.onMessage.addListener((msg) => {
    if (msg.type === "toggle") setEnabled(!state.enabled);
    if (msg.type === "show") setEnabled(true);
    return Promise.resolve({ enabled: state.enabled });
  });

  store.get(["usPrefs", "usEnabled"]).then(({ usPrefs, usEnabled }) => {
    if (usPrefs) Object.assign(state.prefs, usPrefs);
    if (usEnabled) setEnabled(true);
  });
})();
