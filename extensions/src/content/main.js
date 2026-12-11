// What the overlay shows, and where it gets it from. In order of preference:
//
// UnderSong (songs):  1. the song's lyrics (LRCLIB), timed to this video: its speed from the title
//                        and length, the crowd's timing map for it, and the singing itself, heard
//                        every few seconds and matched to the lyrics (cut verses, repeats, edits);
//                     2. the video's captions;  3. the words heard in its sound.
// Capiche (talk):     1. the video's captions, whole sentences translated ahead of time;
//                     2. captions as they appear on the player;  3. the words heard in its sound.
//
// Every line is translated, with its Latin-letter spelling for karaoke, by the UnderSong API.
(() => {
  if (window.top !== window || globalThis.__appOverlayLoaded) return;
  globalThis.__appOverlayLoaded = true;

  const talk = APP.mode === "talk";
  const YT = /(^|\.)youtube\.com$/.test(location.hostname);
  const send = (msg) => Promise.resolve(ext.runtime.sendMessage(msg)).catch(() => null);
  const clamp01 = (x) => Math.max(0, Math.min(1, x));
  // Chinese and Japanese without the spaces a recogniser can put between every character.
  const CJK = "\u3000-\u30ff\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff\uff00-\uff65";
  const cjkGap = new RegExp(`([${CJK}])\\s+(?=[${CJK}])`, "g");
  const clean = (t) => String(t || "").replace(/\s+/g, " ").replace(cjkGap, "$1").trim();

  let settings = { ...DEFAULT_SETTINGS };
  let view = null;
  let ui = null;
  let enabled = false;
  let dismissed = false;
  let timer = null;
  let session = null;
  let pending = null;
  let tabAudio = false;
  let planStatus = null;

  const target = () => settings.target || defaultTargetLanguage();
  // Seconds on screen before a song or video uses up the day's free one (as on the iPhone).
  const COUNT_AFTER = 30;

  // ---------- The media on the page ----------

  const area = (m) => (m.tagName === "AUDIO" ? 1 : m.clientWidth * m.clientHeight);
  function media() {
    const all = [...document.querySelectorAll("video, audio")];
    const playing = all.filter((m) => !m.paused && !m.ended && m.readyState > 1);
    const pool = playing.length ? playing : all.filter((m) => m.readyState > 0 && (m.currentTime > 0 || area(m) > 40000));
    return pool.sort((a, b) => area(b) - area(a))[0] || null;
  }

  // The page's media clock against the wall clock, for sound Chrome hears from the whole tab.
  const clock = [];
  function sampleClock(m) {
    clock.push({ wall: Date.now(), t: m.currentTime, rate: m.paused ? 0 : m.playbackRate });
    if (clock.length > 600) clock.shift();
  }
  function mediaTimeAt(wall) {
    for (let i = clock.length - 1; i >= 0; i--) {
      const s = clock[i];
      if (s.wall <= wall) return s.t + ((wall - s.wall) / 1000) * s.rate;
    }
    return null;
  }

  const adPlaying = () => YT && !!document.querySelector("#movie_player.ad-showing, .ad-showing .video-stream, .ad-interrupting");

  function youtubeId() {
    if (!YT) return null;
    const u = new URL(location.href);
    if (u.pathname === "/watch") return u.searchParams.get("v");
    return u.pathname.match(/^\/(shorts|live|embed)\/([\w-]{11})/)?.[2] || null;
  }

  function nowPlaying(m) {
    const md = navigator.mediaSession?.metadata;
    let raw = md?.title || "";
    let channel = md?.artist || "";
    if (YT && location.hostname !== "music.youtube.com") {
      raw = document.querySelector("h1.ytd-watch-metadata yt-formatted-string, h1.ytd-watch-metadata, ytd-reel-video-renderer[is-active] h2, .slim-video-information-title")?.textContent?.trim() || raw;
      channel = document.querySelector("ytd-watch-metadata ytd-channel-name a, #owner #channel-name a, ytm-slim-owner-renderer a")?.textContent?.trim() || channel;
    }
    if (!raw) raw = document.title.replace(/\s*[-|–]\s*(YouTube|Vimeo|Facebook|Dailymotion|Twitch|TED).*$/i, "").trim();
    const id = youtubeId();
    const key = id ? `yt:${id}` : `${location.host}${location.pathname}|${raw.toLowerCase().slice(0, 120)}`;
    return { key, raw, channel, youtubeId: id, duration: m && isFinite(m.duration) ? m.duration : null };
  }

  /** Should the overlay open by itself here? (The listener can turn this off in settings.) */
  function worthStarting(m) {
    if (!m || m.paused || !(m.duration > 25 || m.duration === Infinity)) return false;
    if (YT && location.hostname !== "music.youtube.com" && !/^\/(watch|shorts|live)/.test(location.pathname)) return false;
    if (talk || !YT || location.hostname === "music.youtube.com") return true;
    // UnderSong on YouTube: only for music.
    const info = nowPlaying(m);
    const genre = document.querySelector('meta[itemprop="genre"]')?.content;
    return genre === "Music" || / - Topic$|VEVO$/i.test(info.channel) ||
      /\b(official|lyrics?|lyrical|audio|song|slowed|reverb|sped up|remix|mashup|ost|cover|feat\.?|ft\.)\b|\s[-–]\s/i.test(info.raw);
  }

  // ---------- Sessions: one per song or video ----------

  class Session {
    constructor(info) {
      this.info = info;
      this.alive = true;
      this.lines = [];
      this.source = null;
      this.map = { rate: 1, offset: 0, anchors: [], cues: null };
      this.align = { confirmed: 0, misses: 0, candidate: null, quiet: 0, clips: 0 };
      this.shown = 0;
      this.counted = false;
      this.inflight = 0;
      this.translating = false;
      this.audioErrors = 0;
    }
    end() {
      this.alive = false;
      this.listener?.stop();
    }
  }

  function stopSession() {
    session?.end();
    session = null;
  }

  async function startSession(info) {
    stopSession();
    const s = (session = new Session(info));
    ui.setLine({});
    ui.setHeader({ subtitle: info.raw, badge: "" });
    ui.setStatus(talk ? "Getting the captions…" : "Finding the words…", { busy: true });
    // UnderSong counts songs (any video of the same song is a replay), Capiche videos.
    const parsed = talk ? null : TextKit.parseTitle(info.raw, info.channel);
    s.planKey = talk ? info.key : `song:${parsed.artist.toLowerCase()}|${parsed.title.toLowerCase()}`;
    const gate = await send({ type: "plan.decide", key: s.planKey });
    if (!s.alive) return;
    planStatus = gate?.status || planStatus;
    ui.setPlan(planStatus);
    if (gate && gate.allowed === false) {
      s.blocked = true;
      const free = APP.pricing.freePerDay === 1 ? APP.unit.one : APP.unit.many;
      ui.setStatus(`You've had today's free ${free}. Go Pro for unlimited ${APP.unit.many}, or come back tomorrow.`, { action: { label: planStatus?.trialOffer > 0 && APP.browser !== "safari" ? `Try Pro free for ${planStatus.trialOffer} days` : "Go Pro", kind: "pro" } });
      return;
    }
    if (talk) await startCaptions(s);
    else await startSong(s);
  }

  // ---------- Songs ----------

  async function startSong(s) {
    const parsed = TextKit.parseTitle(s.info.raw, s.info.channel);
    s.song = parsed;
    ui.setHeader({ subtitle: parsed.artist ? `${parsed.title} · ${parsed.artist}` : parsed.title });
    let record = null;
    if (settings.communityLyrics && parsed.title) {
      const guess = parsed.version.slowed ? 0.85 : parsed.version.sped ? 1.2 : 1;
      record = await send({ type: "lyrics", song: { title: parsed.title, artist: parsed.artist, duration: s.info.duration, rate: guess } });
      if (!s.alive) return;
    }
    const lines = record ? LRC.parse(record.syncedLyrics || record.plainLyrics || "") : [];
    if (lines.length < 3) return startCaptions(s);

    s.source = "lyrics";
    s.record = record;
    s.timed = !!record.syncedLyrics;
    s.lines = lines.map((l) => ({ ...l }));
    const all = lines.map((l) => l.text).join(" ");
    s.lyricsScript = TextKit.script(all);
    s.lyricsLanguage = TextKit.languageFromScript(all);
    ui.setHeader({ subtitle: `${record.trackName || parsed.title} · ${record.artistName || parsed.artist}`, badge: "Lyrics" });

    // The video's speed and version against the song's own length.
    const vd = s.info.duration, ld = record.duration;
    if (vd && ld && vd !== Infinity) {
      const ratio = ld / vd;
      if ((parsed.version.slowed && ratio > 0.6 && ratio < 0.98) || (parsed.version.sped && ratio > 1.02 && ratio < 1.6)) s.map.rate = ratio;
      s.versionDiffers = Math.abs(vd * s.map.rate - ld) > 6 || parsed.version.remix || parsed.version.mashup || parsed.version.live;
    }
    // Timing other listeners' plays agreed on for this exact video.
    if (s.info.youtubeId) {
      const vm = await send({ type: "videomap", id: s.info.youtubeId });
      if (!s.alive) return;
      if (Array.isArray(vm?.cues) && vm.cues.length >= 3 && (!vm.recordID || vm.recordID === record.id)) {
        s.map.cues = vm.cues;
        s.map.rate = vm.rate || s.map.rate;
        s.aligned = true;
      }
    }
    ui.setStatus("");
    translateLyrics(s);
    if (settings.listen) startListening(s, "check");
  }

  /** Where the lyrics are at `t` seconds of video (null: a beat with no lyrics). */
  function lyricTime(s, t) {
    const { anchors, cues, rate, offset } = s.map;
    let a = null;
    for (const x of anchors) if (x.video <= t + 0.01) a = x;
    if (a) return a.lrc + (t - a.video) * rate;
    if (cues) {
      let c = null;
      for (const x of cues) { if (x[0] <= t) c = x; else break; }
      if (!c || c[1] < 0) return null;
      return c[1] + (t - c[0]) * rate;
    }
    return t * rate + offset;
  }

  /** Checks a heard clip against the lyrics and moves them to where the singer really is. */
  async function alignLyrics(s, text, reply, startT) {
    const lines = s.lines;
    const forms = [text];
    if (TextKit.script(text) !== s.lyricsScript && s.lyricsScript === "latin") {
      // Heard in Urdu letters, lyrics in Roman Urdu: compare their Latin spelling.
      const tr = await send({ type: "translate", request: { song: songRef(s), target: "en", lines: [text], heard: true, includeNotes: false } });
      const latin = tr?.lines?.[0]?.transliteration;
      if (latin) forms.push(latin);
    }
    if (!s.alive) return;
    // A chorus sung several times matches several places: the one nearest where the lyrics
    // are now wins a tie.
    const expectedHere = s.timed ? lyricTime(s, startT) : null;
    let best = { score: 0, i: -1, rank: -1 };
    for (let i = 0; i < lines.length; i++) {
      const win = `${lines[i].text} ${lines[i + 1]?.text || ""}`;
      const winLatin = `${lines[i].tr?.translit || ""} ${lines[i + 1]?.tr?.translit || ""}`;
      const far = expectedHere !== null && lines[i].time !== null ? Math.min(0.15, Math.abs(lines[i].time - expectedHere) / 200) : 0;
      for (const h of forms) {
        for (const w of [win, winLatin]) {
          if (!w.trim()) continue;
          const score = 0.6 * TextKit.containment(h, w) + 0.4 * TextKit.similarity(h, w);
          if (score - far > best.rank) best = { score, i, rank: score - far };
        }
      }
    }
    const wordCount = text.split(" ").length;
    // Only words in the lyrics' own script (or spelled out in it) can show they don't match.
    const comparable = TextKit.script(text) === s.lyricsScript || forms.length > 1 ||
      (TextKit.script(text) === "latin" && lines.some((l) => l.tr?.translit));
    if (best.score < 0.3) {
      if (wordCount >= 5 && comparable) s.align.misses++;
      if (s.align.misses >= 3 && !s.align.confirmed && !s.map.cues) {
        // These lyrics aren't what's sung in this video: its captions or its sound instead.
        s.listener?.stop();
        s.lines = [];
        s.source = null;
        ui.setStatus("These lyrics don't match this version. Following the singing instead…", { busy: true });
        return startCaptions(s, { afterLyrics: true });
      }
      return;
    }
    if (best.score < 0.5) return;
    s.align.misses = 0;
    if (!s.timed) {
      // Lyrics without times: show the line just heard.
      s.plainIndex = best.i;
      s.aligned = true;
      return;
    }
    // When the matched line started: the first heard word that's in it, if word times came back.
    let video = startT + 0.4;
    const lineWords = new Set(TextKit.normalize(lines[best.i].text).split(" "));
    const first = (reply.words || []).find((w) => lineWords.has(TextKit.normalize(w.w)));
    if (first && typeof first.s === "number") video = startT + first.s;
    const lrc = lines[best.i].time;
    if (lrc === null) return;
    const expected = lyricTime(s, video);
    if (expected !== null && Math.abs(lrc - expected) <= 2.5) {
      s.align.confirmed++;
      s.aligned = true;
      s.beat = false;
      return;
    }
    const cand = { video, lrc, offset: lrc - video * s.map.rate };
    const prev = s.align.candidate;
    const agrees = prev && Math.abs(prev.offset - cand.offset) < 2.5;
    if (best.score >= 0.72 || agrees || (!s.aligned && best.score >= 0.6)) {
      s.map.anchors = s.map.anchors.filter((a) => a.video < video - 0.5);
      s.map.anchors.push({ video, lrc });
      s.align.candidate = null;
      s.align.confirmed = 1;
      s.aligned = true;
      s.beat = false;
    } else {
      s.align.candidate = cand;
    }
  }

  /** Lyrics are checked against every clip until they're lined up, and every third after
   *  (every clip for remixes, mashups and other edits, which can jump at any time). */
  function wantsCheck(s) {
    s.align.clips++;
    if (!s.aligned || s.versionDiffers) return true;
    return s.align.clips % 3 === 0;
  }

  const songRef = (s) => ({
    title: (s.record?.trackName || s.song?.title || s.info.raw || "").slice(0, 200),
    artist: (s.record?.artistName || s.song?.artist || s.info.channel || "").slice(0, 200),
  });

  // ---------- Captions (and the sound when there are none) ----------

  async function startCaptions(s, { afterLyrics = false } = {}) {
    const m = media();
    const found = await Captions.timed(m);
    if (!s.alive) return;
    if (found.lines.length >= 4) {
      s.source = found.from;
      s.lines = (talk ? TextKit.sentences(found.lines) : found.lines).map((l) => ({ ...l }));
      ui.setHeader({ badge: "Captions" });
      ui.setStatus("");
      return;
    }
    s.live = new Captions.LiveCaptions({ mode: APP.mode, onLine: (l) => addLiveLine(s, l, false) });
    if (Captions.visibleCaptionText()) return useLiveCaptions(s);
    s.source = "audio";
    if (settings.listen) {
      ui.setHeader({ badge: "From the sound" });
      startListening(s, "write");
    } else {
      ui.setStatus(`Turn on the video's captions (CC) and ${APP.name} will translate them.`);
    }
    if (afterLyrics) ui.setHeader({ badge: "From the sound" });
  }

  function useLiveCaptions(s) {
    s.source = "captions";
    if (s.listenPurpose === "write") s.listener?.stop();
    ui.setHeader({ badge: "Live captions", live: true });
    ui.setStatus("");
  }

  function addLiveLine(s, line, heard) {
    if (!s.alive) return;
    const entry = { time: line.time, text: clean(line.text), heard, added: Date.now() };
    if (!entry.text) return;
    s.lines.push(entry);
    s.lines.sort((a, b) => a.time - b.time);
    if (s.lines.length > 400) s.lines.shift();
    if (s.source === "audio" || s.source === "captions") ui.setStatus("");
    translateLive(s, entry);
  }

  // ---------- Hearing the sound ----------

  async function startListening(s, purpose) {
    s.listenPurpose = purpose;
    if (tabAudio) { listeningStatus(s); return; }
    const m = media();
    if (!m) return;
    s.listener = new PageAudio.PageListener({
      mode: APP.mode,
      onClip: (clip) => { if (!tabAudio) onClip(s, { ...clip, local: true }); },
      onProblem: (p) => audioProblem(s, p),
    });
    if (await s.listener.start(m)) listeningStatus(s);
  }

  function listeningStatus(s) {
    s.listening = true;
    if (s.listenPurpose !== "write") return;
    ui.setHeader({ badge: "From the sound", live: true });
    if (!s.lines.length) ui.setStatus(talk ? "Listening…" : "Listening to the singing…", { busy: true });
  }

  function audioProblem(s, problem) {
    s.listening = false;
    s.audioProblem = problem;
    if (s.listenPurpose !== "write") return;
    if (problem === "gesture") {
      ui.setStatus(`Click Listen to let ${APP.name} hear this video.`, { action: { label: "Listen", kind: "listen" } });
    } else if (APP.browser === "chrome") {
      ui.setStatus(`This player keeps its sound to itself. Click the ${APP.name} button in the toolbar, then "Listen to this tab". Or turn on captions (CC).`);
    } else if (problem === "silent") {
      ui.setStatus("This site doesn't let extensions hear its sound. Reload the page to hear it again, and turn on captions (CC) instead.");
    } else {
      ui.setStatus(`This site doesn't let extensions hear its sound. Turn on its captions (CC) and ${APP.name} will translate them.`);
    }
  }

  async function onClip(s, clip) {
    if (!s.alive || s.blocked || adPlaying()) return;
    const m = media();
    if (!m || m.paused) return;
    const rate = m.playbackRate || 1;
    const endT = clip.local ? m.currentTime - 0.1 : mediaTimeAt(clip.endWall);
    if (endT === null) return;
    const startT = endT - clip.seconds * rate;
    if (s.source === "lyrics") { if (!wantsCheck(s)) return; }
    else if (s.source !== "audio" || s.listenCapped) return;
    if (s.inflight >= 2) return;

    const query = {};
    if (talk) {
      query.kind = "talk";
      if (settings.spoken && settings.spoken !== "auto") query.language = settings.spoken;
      if (clip.leadIn > 0) query.context = clip.leadIn.toFixed(2);
    } else {
      if (s.lyricsLanguage) query.language = s.lyricsLanguage;
      const title = songRef(s).title;
      if (title) query.song = title;
      if (s.source === "lyrics" && s.timed) {
        // The words the singer should be near, so faint singing is heard as them.
        const lt = lyricTime(s, startT) ?? 0;
        const i = Math.max(0, LRC.indexAt(s.lines, lt));
        query.prompt = s.lines.slice(Math.max(0, i - 2), i + 4).map((l) => l.text).join(" ").slice(0, 400);
      }
    }
    const before = s.source === "audio" && s.lines.length ? s.lines[s.lines.length - 1].text : "";
    if (before) query.before = before.slice(0, 200);

    s.inflight++;
    // Only clips whose words are shown use the listening allowance (not lyrics' timing checks).
    const reply = await send({ type: "transcribe", b64: clip.b64 || AudioClips.base64(clip.wav), query, seconds: clip.seconds, counts: s.source === "audio" });
    s.inflight--;
    if (!s.alive) return;
    if (reply?.code === "listen-limit") return listenCapped(s, reply.listen);
    if (!reply || reply.error) {
      s.audioErrors++;
      if (s.source === "audio" && s.audioErrors >= 2) ui.setStatus(reply?.error || "Couldn't reach the server.");
      return;
    }
    s.audioErrors = 0;
    const text = clean(reply.text);
    if (s.source === "lyrics") {
      if (!text) { s.align.quiet++; if (s.versionDiffers && s.align.quiet >= 2) s.beat = true; return; }
      s.align.quiet = 0;
      return alignLyrics(s, text, reply, startT);
    }
    if (!text) return;
    addLiveLine(s, { time: startT, text }, true);
  }

  /** The listening allowance is used: stop hearing the sound, say why, and what still works. */
  function listenCapped(s, gate) {
    if (s.listenCapped) return;
    s.listenCapped = true;
    if (tabAudio) send({ type: "tabAudio.stop" });
    else s.listener?.stop();
    send({ type: "plan.status" }).then((st) => { if (st) { planStatus = st; ui.setPlan(st); } });
    const when = new Date(gate?.resetsAt || Date.now()).toLocaleDateString(undefined, { month: "short", day: "numeric" });
    const what = talk ? "Videos with captions (CC) still work" : "Songs with lyrics and videos with captions still work";
    if (gate?.kind === "free") {
      const minutes = Math.round((gate.limit || 0) / 60);
      const offer = APP.browser !== "safari";
      ui.setStatus(`That's today's ${minutes} free minutes of listening to the sound. ${what}, and it starts again tomorrow.${offer ? ` Pro listens up to ${APP.pricing.proListenHoursPerMonth} hours a month.` : ""}`,
        { action: { label: offer ? "Go Pro" : "Settings", kind: offer ? "pro" : "options" } });
    } else {
      const hours = Math.round((gate?.limit || 0) / 3600);
      ui.setStatus(`That's this month's ${hours} hours of listening to the sound (fair use). ${what}, and listening starts again on ${when}.`);
    }
  }

  // ---------- Translation ----------

  function setTranslation(line, t, tr) {
    line.tr = { target: t, meaning: clean(tr?.meaning), translit: clean(tr?.transliteration), note: clean(tr?.note) };
    if (line.heard && !line.tr.meaning) line.dropped = true; // noise, or words that made no sense
  }

  async function translateRun(s, idx) {
    const t = target();
    for (const i of idx) s.lines[i].asked = t;
    const first = idx[0];
    const context = s.lines.slice(Math.max(0, first - 3), first).map((l) => l.text);
    const reply = await send({
      type: "translate",
      request: {
        song: songRef(s),
        target: t,
        lines: idx.map((i) => s.lines[i].text.slice(0, 300)),
        context: context.length ? context : undefined,
        speech: talk || undefined,
        includeNotes: talk ? false : undefined,
        includePoetic: false,
      },
    });
    if (!s.alive) return;
    if (reply?.error) {
      for (const i of idx) if (s.lines[i].asked === t) s.lines[i].asked = null;
      s.translateError = reply.error;
      s.retryAt = Date.now() + 8000;
      translationProblem(reply);
      return false;
    }
    for (const tr of reply?.lines || []) {
      const i = idx[tr.index];
      if (i !== undefined && s.lines[i]) setTranslation(s.lines[i], t, tr);
    }
    if (s.translateError) { s.translateError = null; ui.setStatus(""); }
    await askAgainIfRepeated(s, t, idx.map((i) => s.lines[i]), (line) => s.lines.slice(Math.max(0, s.lines.indexOf(line) - 3), s.lines.indexOf(line)));
    return true;
  }

  /**
   * Talk: a line whose meaning carries one of the last few lines' meanings again, though it
   * doesn't say their words again (the model, given them as context, translated one of them
   * too), is asked for again on its own, without the lines before.
   */
  async function askAgainIfRepeated(s, t, lines, before) {
    if (!talk) return;
    const again = lines.filter((line) => {
      if (line.tr?.target !== t || !line.tr.meaning) return false;
      const earlier = before(line).filter((l) => !l.dropped && l.tr?.target === t && l.tr.meaning).reverse()
        .map((l) => ({ source: l.text, meaning: l.tr.meaning }));
      return TextKit.repeatsEarlier(line.tr.meaning, line.text, earlier) !== null;
    });
    if (!again.length) return;
    const reply = await send({
      type: "translate",
      request: {
        song: songRef(s),
        target: t,
        lines: again.map((l) => l.text.slice(0, 300)),
        heard: again.every((l) => l.heard) || undefined,
        speech: true,
        includeNotes: false,
        includePoetic: false,
      },
    });
    if (!s.alive || reply?.error) return;
    for (const tr of reply?.lines || []) {
      const line = again[tr.index];
      if (line && clean(tr.meaning) && line.tr?.target === t) setTranslation(line, t, tr);
    }
  }

  function translationProblem(reply) {
    if (reply.code === "no-server") ui.setStatus(reply.error, { action: { label: "Settings", kind: "options", quiet: true } });
    else ui.setStatus(`Translation: ${reply.error}`);
  }

  /** The whole song, starting where it's playing. */
  async function translateLyrics(s) {
    if (s.translating) return;
    s.translating = true;
    const t = target();
    const m = media();
    const lt = m ? lyricTime(s, m.currentTime) ?? 0 : 0;
    const start = Math.max(0, (s.timed ? LRC.indexAt(s.lines, lt) : 0) - 2);
    const order = [...s.lines.keys()].slice(start).concat([...s.lines.keys()].slice(0, start));
    const todo = order.filter((i) => s.lines[i].tr?.target !== t && s.lines[i].text);
    for (let k = 0; k < todo.length && s.alive && target() === t; k += 50) {
      const chunk = todo.slice(k, k + 50).sort((a, b) => a - b);
      if ((await translateRun(s, chunk)) === false) break;
    }
    s.translating = false;
  }

  /** Captions: the lines about to be shown, a few dozen at a time. */
  async function translateWindow(s, index) {
    if (s.translating || (s.retryAt && Date.now() < s.retryAt)) return;
    const t = target();
    const from = Math.max(0, index - 1);
    const todo = [];
    for (let i = from; i < Math.min(s.lines.length, from + 30) && todo.length < 25; i++) {
      if (s.lines[i].tr?.target !== t && s.lines[i].asked !== t) todo.push(i);
    }
    if (!todo.length) return;
    s.translating = true;
    await translateRun(s, todo);
    s.translating = false;
  }

  async function translateLive(s, line) {
    const t = target();
    line.asked = t;
    const before = s.lines.filter((l) => l !== line && l.time <= line.time && !l.dropped).slice(-4).map((l) => l.text);
    const reply = await send({
      type: "translate",
      request: {
        song: songRef(s),
        target: t,
        lines: [line.text.slice(0, 300)],
        context: before.length ? before : undefined,
        heard: line.heard || undefined,
        speech: talk || undefined,
        includeNotes: false,
      },
    });
    if (!s.alive) return;
    if (reply?.error) { line.asked = null; translationProblem(reply); return; }
    setTranslation(line, t, reply?.lines?.[0]);
    await askAgainIfRepeated(s, t, [line], (l) => s.lines.filter((o) => o !== l && o.time <= l.time && !o.dropped).slice(-3));
  }

  // ---------- Drawing ----------

  function show(line, next, progress) {
    if (!line) return ui.setLine({ original: talk ? "" : "♪" });
    const tr = line.tr && line.tr.target === target() ? line.tr : null;
    const meaning = tr && TextKit.normalize(tr.meaning) !== TextKit.normalize(line.text) ? tr.meaning : "";
    ui.setLine({
      original: line.text,
      translit: tr?.translit || "",
      translation: meaning,
      note: tr?.note || "",
      next: next?.text || "",
      progress: talk ? null : progress,
    });
    session.lineShown = true;
  }

  function render(s, m) {
    const t = m.currentTime;
    if (s.source === "lyrics") {
      if (!s.timed) {
        // Lyrics without times: the line last heard, once the singing's been matched.
        if (s.plainIndex === undefined) {
          if (!s.listening) return show(s.lines[0], s.lines[1], null);
          return ui.setLine({ original: "♪" });
        }
        return show(s.lines[s.plainIndex], s.lines[s.plainIndex + 1], null);
      }
      if (s.versionDiffers && !s.aligned) {
        // An edited version: lines only once the singing's been found in them (up to 45 s).
        s.waitSince = s.waitSince || performance.now();
        if (s.listening && performance.now() - s.waitSince < 45000) {
          ui.setStatus("Lining the lyrics up with this version's singing…", { busy: true });
          s.waiting = true;
          return ui.setLine({});
        }
        if (!s.alignNoted) {
          s.alignNoted = true;
          ui.setStatus("This version is edited, so a line may come early or late. Turn on captions (CC) for exact timing.");
        }
      } else if (s.waiting) {
        s.waiting = false;
        ui.setStatus("");
      }
      const lt = lyricTime(s, t + 0.15);
      if (lt === null || s.beat) return show(null);
      const i = LRC.indexAt(s.lines, lt);
      const line = s.lines[i], next = s.lines[i + 1];
      if (!line) return show(null, next);
      // A long instrumental break: no line hanging on screen.
      if (next && lt - line.time > 12 && next.time - line.time > 16) return show(null);
      const span = next ? next.time - line.time : 4;
      return show(line, next, clamp01((lt - line.time) / Math.max(0.5, span)));
    }
    if (s.source === "transcript" || s.source === "track") {
      const i = LRC.indexAt(s.lines, t + 0.25);
      translateWindow(s, Math.max(0, i));
      const line = s.lines[i];
      if (!line || (line.end && t > line.end + 2.5)) return show(null, s.lines[i + 1]);
      return show(line, s.lines[i + 1], null);
    }
    if (s.source === "captions" || s.source === "audio") {
      const visible = s.lines.filter((l) => !l.dropped && l.time <= t + 1);
      const line = visible[visible.length - 1];
      if (!line) return;
      return show(line, null, null);
    }
  }

  function tick() {
    if (!enabled) return;
    const m = media();
    if (m) sampleClock(m);
    const info = nowPlaying(m);
    if (!session || session.info.key !== info.key) {
      // Wait for the page to finish changing (YouTube updates the title after the address).
      if (!m) return;
      if (pending?.key !== info.key || pending.raw !== info.raw) { pending = { ...info, since: performance.now() }; return; }
      if (performance.now() - pending.since < 900) return;
      pending = null;
      startSession(info);
      return;
    }
    const s = session;
    if (!m || s.blocked) return;
    if (adPlaying()) { ui.setLine({}); ui.setStatus("An ad is playing. Back after it."); s.adShown = true; return; }
    if (s.adShown) { s.adShown = false; ui.setStatus(""); }
    s.live?.poll(m.currentTime);
    if (s.source === "audio" && s.live?.available) useLiveCaptions(s);
    if (s.source) render(s, m);
    // Lyrics whose translation failed (offline for a moment): try again now and then.
    if (s.source === "lyrics" && s.translateError && !s.translating && Date.now() > (s.retryAt || 0)) translateLyrics(s);
    if (!s.counted && s.lineShown && !m.paused) {
      s.shown += 0.25;
      if (s.shown >= COUNT_AFTER) {
        s.counted = true;
        send({ type: "plan.count", key: s.planKey }).then((st) => { if (st) { planStatus = st; ui.setPlan(st); } });
      }
    }
  }

  // A seek or a pause: the next clip starts afresh.
  for (const type of ["seeking", "pause"]) document.addEventListener(type, () => session?.listener?.restart(), true);

  // ---------- On and off ----------

  function setEnabled(on, byUser = false) {
    if (on) {
      if (!ui) {
        ui = Overlay.create({
          onClose: () => setEnabled(false, true),
          onSettings: (next) => ext.storage.local.set({ settings: next }),
          onAction: (kind) => {
            if (kind === "pro") send({ type: "openPro" });
            if (kind === "options") send({ type: "openOptions" });
            if (kind === "listen" && session) startListening(session, session.listenPurpose || "write");
          },
        });
      }
      ui.loadView(view);
      ui.applySettings(settings);
      ui.setPlan(planStatus);
      ui.show();
      enabled = true;
      dismissed = false;
      timer = timer || setInterval(tick, 250);
      send({ type: "plan.status" }).then((st) => { if (st) { planStatus = st; ui.setPlan(st); } });
      send({ type: "tabAudio.state" }).then((st) => { tabAudio = !!st?.on; });
      tick();
    } else {
      enabled = false;
      if (byUser) dismissed = true;
      ui?.hide();
      clearInterval(timer);
      timer = null;
      stopSession();
    }
  }

  function state() {
    const s = session;
    return {
      enabled,
      title: s ? (s.song?.title || s.info.raw) : "",
      source: s?.source || null,
      needsAudio: !!(s && s.source === "audio" && !s.listening),
      listening: !!s?.listening,
      tabAudio,
    };
  }

  ext.runtime.onMessage.addListener((msg, _sender, sendResponse) => {
    switch (msg?.type) {
      case "toggle": setEnabled(!enabled, true); break;
      case "show": setEnabled(true, true); break;
      case "hide": setEnabled(false, true); break;
      case "state": break;
      case "clip": if (session && tabAudio) onClip(session, msg); break;
      case "tabAudio":
        tabAudio = !!msg.on;
        if (session) {
          if (tabAudio) { session.listener?.stop(); if (session.source === "audio" || session.source === "lyrics") listeningStatus(session); }
          else if (settings.listen && (session.source === "audio" || session.source === "lyrics")) startListening(session, session.listenPurpose || "write");
        }
        break;
      default: return false;
    }
    sendResponse(state());
    return false;
  });

  ext.storage.onChanged.addListener((changes, area) => {
    if (area !== "local" || !changes.settings) return;
    const before = target();
    settings = { ...DEFAULT_SETTINGS, ...changes.settings.newValue };
    ui?.applySettings(settings);
    if (session && target() !== before) {
      if (session.source === "lyrics") translateLyrics(session);
      const last = session.lines.filter((l) => !l.dropped).slice(-1)[0];
      if (last && (session.source === "captions" || session.source === "audio")) translateLive(session, last);
    }
  });

  ext.storage.local.get(["settings", "overlay"]).then(({ settings: saved, overlay }) => {
    settings = { ...DEFAULT_SETTINGS, ...saved };
    view = overlay || null;
    // Open by itself once something worth translating plays (until the listener closes it).
    setInterval(() => {
      if (!enabled && !dismissed && settings.autoStart && worthStarting(media())) setEnabled(true);
    }, 1000);
  });
})();
