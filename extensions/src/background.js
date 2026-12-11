// Background for UnderSong's and Capiche's browser extensions (Chrome service worker, Firefox and
// Safari event page). It talks to the UnderSong API and LRCLIB for the overlay (pages can't, as
// another origin), keeps the free-tier count, and in Chrome hears a tab's sound through an
// offscreen page when the listener asks it to.
if (typeof importScripts === "function" && !globalThis.APP) {
  importScripts("config.js", "lib/ext.js", "lib/languages.js", "lib/text.js", "lib/plan.js");
}

// ---------- API ----------

async function server() {
  const { server } = await ext.storage.local.get("server");
  return {
    base: String(server?.base || APP.apiBase || "").trim().replace(/\/+$/, ""),
    token: String(server?.token || APP.apiToken || "").trim(),
  };
}

async function api(path, { method = "GET", query = {}, json, body, contentType, timeout = 25000 } = {}) {
  const { base, token } = await server();
  if (!base) return { error: "The translation server isn't set. Add it in the extension's settings.", code: "no-server" };
  const url = new URL(base + path);
  for (const [k, v] of Object.entries(query)) if (v !== undefined && v !== null && v !== "") url.searchParams.set(k, String(v));
  const headers = {};
  if (token) headers["X-Undersong-Token"] = token;
  if (json !== undefined) { headers["Content-Type"] = "application/json"; body = JSON.stringify(json); }
  else if (contentType) headers["Content-Type"] = contentType;
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeout);
  try {
    const r = await fetch(url, { method, headers, body, signal: controller.signal });
    const data = await r.json().catch(() => ({}));
    if (!r.ok) return { error: data.error || `The server said ${r.status}.`, status: r.status };
    return data;
  } catch (e) {
    return { error: e?.name === "AbortError" ? "The server took too long." : "Couldn't reach the server.", offline: true };
  } finally {
    clearTimeout(timer);
  }
}

// Translations already made this session (the API caches them for everyone too).
const translated = new Map();
async function translate(request) {
  const key = JSON.stringify(request);
  if (translated.has(key)) return translated.get(key);
  let reply = await api("/v1/translate", { method: "POST", json: request });
  if (!reply.error) {
    reply = await checked(reply, request);
    translated.set(key, reply);
    if (translated.size > 400) translated.delete(translated.keys().next().value);
  }
  return reply;
}

/**
 * Lines that came back in English letters for a language with its own, with a word in a stray
 * script, or carrying the context lines too: asked for again on their own, without the context
 * (as the apps' TranslationCoordinator does). A stray word still there is left out, when it's
 * one of a few.
 */
async function checked(reply, request) {
  const hadContext = !!request.context?.length;
  const problem = (l) => (typeof request.lines[l.index] === "string"
    ? TextKit.translationProblem(l.meaning, request.lines[l.index], request.target, hadContext) : null);
  const lines = (reply.lines || []).map((l) => ({ ...l }));
  const wrong = lines.flatMap((l, at) => (problem(l) ? [at] : []));
  if (!wrong.length) return reply;
  const again = { ...request, context: undefined, lines: wrong.map((at) => request.lines[lines[at].index]) };
  const redo = await api("/v1/translate", { method: "POST", json: again });
  for (const l of redo.lines || []) {
    const at = wrong[l.index];
    if (at === undefined) continue;
    const fixed = { ...l, index: lines[at].index };
    // Still too short, but less so: the more of the line, the better.
    const short = problem(fixed) === "tooShort" && problem(lines[at]) === "tooShort" && String(fixed.meaning || "").length > String(lines[at].meaning || "").length;
    if (!problem(fixed) || short) lines[at] = fixed;
  }
  // Still too short: asked for a sentence (or half) at a time, the meanings put together.
  for (const [at, l] of lines.entries()) {
    if (problem(l) !== "tooShort") continue;
    const parts = TextKit.pieces(request.lines[l.index]);
    if (parts.length < 2) continue;
    const split = await api("/v1/translate", { method: "POST", json: { ...request, context: undefined, lines: parts } });
    const got = (split.lines || []).filter((p) => p.index >= 0 && p.index < parts.length).sort((a, b) => a.index - b.index);
    if (got.length !== parts.length) continue;
    const fixed = { ...l, meaning: got.map((p) => p.meaning).join(" ") };
    if (got.every((p) => p.transliteration)) fixed.transliteration = got.map((p) => p.transliteration).join(" ");
    if (!problem(fixed) || fixed.meaning.length > String(l.meaning || "").length) lines[at] = fixed;
  }
  for (const l of lines) {
    if (problem(l) !== "strayScript") continue;
    const kept = TextKit.withoutStrayWords(l.meaning, request.lines[l.index], request.target);
    if (kept) l.meaning = kept;
  }
  return { ...reply, lines };
}

function fromBase64(b64) {
  const s = atob(b64);
  const out = new Uint8Array(s.length);
  for (let i = 0; i < s.length; i++) out[i] = s.charCodeAt(i);
  return out;
}

/** Sound to words. Clips whose words are shown (no captions or lyrics) count against the
 *  listening allowance (see plan.js); the ones that only check lyrics' timing don't. */
async function transcribe({ b64, query, seconds, counts }) {
  if (counts) {
    const gate = await Plan.listen(Math.max(0, Number(seconds) || 0));
    if (!gate.allowed) return { error: "Listening allowance used.", code: "listen-limit", listen: gate };
  }
  return api("/v1/transcribe", { method: "POST", query, body: fromBase64(b64), contentType: "audio/wav", timeout: 20000 });
}

// ---------- Lyrics (LRCLIB, fetched by the listener's browser; our server never sees them) ----------

const LRCLIB_HEADERS = { "Lrclib-Client": `${APP.name} browser extension ${APP.version} (https://undersong.app)` };

async function lyrics({ title, artist, duration, rate }) {
  const q = new URLSearchParams({ track_name: title, artist_name: artist || "" });
  // The original's length: a slowed or sped-up video is longer or shorter than the song.
  const songLength = duration ? duration * (rate || 1) : null;
  if (songLength && artist) {
    const exact = new URLSearchParams(q);
    exact.set("duration", String(Math.round(songLength)));
    const r = await fetch(`${APP.lyricsBase}/api/get?${exact}`, { headers: LRCLIB_HEADERS }).catch(() => null);
    if (r?.ok) {
      const record = await r.json();
      if (record?.syncedLyrics || record?.plainLyrics) return record;
    }
  }
  const tries = [q, new URLSearchParams({ q: `${artist || ""} ${title}`.trim() })];
  for (const params of tries) {
    const r = await fetch(`${APP.lyricsBase}/api/search?${params}`, { headers: LRCLIB_HEADERS }).catch(() => null);
    if (!r?.ok) continue;
    const results = (await r.json()).filter((x) => !x.instrumental && (x.syncedLyrics || x.plainLyrics));
    if (!results.length) continue;
    const norm = (s) => String(s || "").toLowerCase().replace(/[^\p{L}\p{N}]/gu, "");
    const score = (x) =>
      (x.syncedLyrics ? 3 : 0) +
      (norm(x.trackName) === norm(title) ? 3 : norm(x.trackName).includes(norm(title)) ? 1 : 0) +
      (artist && norm(x.artistName).includes(norm(artist).slice(0, 6)) ? 2 : 0) -
      (songLength && x.duration ? Math.min(4, Math.abs(x.duration - songLength) / 6) : 0);
    return results.sort((a, b) => score(b) - score(a))[0];
  }
  return null;
}

// ---------- The overlay on a tab ----------

async function sendToTab(tabId, message) {
  try { return await ext.tabs.sendMessage(tabId, message); } catch { return null; }
}

/** Shows the overlay on a tab, adding it first on a site it doesn't start on by itself. */
async function show(tabId, type = "show") {
  let reply = await sendToTab(tabId, { type });
  if (reply) return reply;
  try {
    await ext.scripting.executeScript({ target: { tabId }, files: APP.contentScripts });
  } catch (e) {
    return { error: "This page can't show the overlay (browser pages and the extension stores are off limits)." };
  }
  reply = await sendToTab(tabId, { type: "show" });
  return reply || { error: "The overlay didn't start on this page." };
}

// ---------- The tab's own sound (Chrome: tabCapture in an offscreen page) ----------

let capturedTab = null;

async function ensureOffscreen() {
  const contexts = ext.runtime.getContexts ? await ext.runtime.getContexts({ contextTypes: ["OFFSCREEN_DOCUMENT"] }) : [];
  if (contexts.length) return;
  await ext.offscreen.createDocument({
    url: "offscreen/offscreen.html",
    reasons: ["USER_MEDIA"],
    justification: `Hear the tab's sound so ${APP.name} can write out and translate what's ${APP.mode === "song" ? "sung" : "said"}.`,
  });
}

async function startTabAudio(tabId) {
  if (!ext.tabCapture || !ext.offscreen) return { error: "unsupported" };
  if (capturedTab === tabId) return { ok: true, already: true };
  if (capturedTab !== null) await stopTabAudio();
  try {
    const streamId = await ext.tabCapture.getMediaStreamId({ targetTabId: tabId });
    await ensureOffscreen();
    const reply = await ext.runtime.sendMessage({ target: "offscreen", type: "start", streamId, tabId, mode: APP.mode });
    if (reply?.error) return reply;
    capturedTab = tabId;
    await ext.storage.session?.set({ capturedTab });
    await sendToTab(tabId, { type: "tabAudio", on: true });
    return { ok: true };
  } catch (e) {
    return { error: String(e?.message || e) };
  }
}

async function stopTabAudio() {
  const tabId = capturedTab;
  capturedTab = null;
  await ext.storage.session?.set({ capturedTab: null });
  try { await ext.runtime.sendMessage({ target: "offscreen", type: "stop" }); } catch {}
  try { await ext.offscreen?.closeDocument(); } catch {}
  if (tabId !== null) await sendToTab(tabId, { type: "tabAudio", on: false });
  return { ok: true };
}

ext.tabs.onRemoved.addListener((tabId) => { if (tabId === capturedTab) stopTabAudio(); });

// ---------- Pro (Stripe, through the API: backend/src/pro.ts) ----------

Plan.useServer((query) => api("/v1/pro/status", { query: { app: APP.id, ...query }, timeout: 8000 }));

/** What the server says about a subscription, as Plan stores it. */
const proFrom = (r) => ({ status: r.status, plan: r.plan || null, until: r.until || null, trialEnd: r.trialEnd || null, cancelAtPeriodEnd: !!r.cancelAtPeriodEnd, key: r.key || null });

// App Store rules: in Safari (part of the iPhone, iPad and Mac app) Pro is bought in the app.
const sellsPro = APP.browser !== "safari";

async function proCheckout(m) {
  if (!sellsPro) return { error: `In Safari, Pro comes with the ${APP.name} app.` };
  const plan = m.plan === "monthly" ? "monthly" : "yearly";
  const reply = await api("/v1/pro/checkout", { method: "POST", json: { app: APP.id, plan, install: await Plan.install() }, timeout: 15000 });
  if (reply.error) {
    // The server says this browser is Pro already (paid in another tab, say).
    if (reply.status === 409) { await Plan.refresh(); return { ok: true, already: true }; }
    return reply;
  }
  await Plan.checkoutStarted();
  await ext.tabs.create({ url: reply.url });
  return { ok: true, trial: reply.trial };
}

async function proLink(m) {
  const reply = await api("/v1/pro/link", { method: "POST", json: { app: APP.id, install: await Plan.install(), key: m.key }, timeout: 10000 });
  if (reply.error) return reply;
  return Plan.setPro(proFrom(reply));
}

async function proPortal() {
  const st = await Plan.status();
  const reply = await api("/v1/pro/portal", { method: "POST", json: { app: APP.id, install: await Plan.install(), key: st.key }, timeout: 15000 });
  if (reply.error) return reply;
  await ext.tabs.create({ url: reply.url });
  return { ok: true };
}

// Stripe sends people back to the API's /v1/pro/done page: look again as soon as it loads.
ext.tabs.onUpdated.addListener(async (tabId, change, tab) => {
  if (change.status !== "complete" || !tab.url) return;
  const { base } = await server();
  if (base && tab.url.startsWith(`${base}/v1/pro/done`)) await Plan.refresh();
});

// ---------- Messages ----------

const handlers = {
  translate: (m) => translate(m.request),
  transcribe: (m) => transcribe(m),
  videomap: (m) => api("/v1/videomap", { query: { id: m.id }, timeout: 8000 }),
  lyrics: (m) => lyrics(m.song).catch(() => null),
  "plan.status": () => Plan.status(),
  "plan.decide": (m) => Plan.decide(m.key),
  "plan.count": (m) => Plan.count(m.key),
  "server.check": async () => {
    const { base } = await server();
    if (!base) return { ok: false, error: "No server set." };
    try { return { ok: (await fetch(base + "/health")).ok }; } catch { return { ok: false, error: "Couldn't reach it." }; }
  },
  show: (m) => show(m.tabId, "show"),
  toggle: (m) => show(m.tabId, "toggle"),
  "tabAudio.start": (m) => startTabAudio(m.tabId),
  "tabAudio.stop": () => stopTabAudio(),
  "tabAudio.state": async (m, sender) => {
    if (capturedTab === null && ext.storage.session) capturedTab = (await ext.storage.session.get("capturedTab")).capturedTab ?? null;
    const tabId = m.tabId ?? sender.tab?.id;
    return { supported: !!(ext.tabCapture && ext.offscreen), on: capturedTab !== null && capturedTab === tabId };
  },
  // Sound heard by the offscreen page, for the tab it came from.
  "offscreen.clip": (m) => sendToTab(m.tabId, { ...m, type: "clip" }),
  "offscreen.ended": () => stopTabAudio(),
  openOptions: () => ext.runtime.openOptionsPage(),
  // Plans, checkout and the Pro code live on the settings page.
  openPro: () => ext.tabs.create({ url: ext.runtime.getURL("options/options.html#plan") }),
  "pro.checkout": (m) => proCheckout(m),
  "pro.link": (m) => proLink(m),
  "pro.portal": () => proPortal(),
  "pro.refresh": async () => { await Plan.refresh(); return Plan.status(); },
  // This country's prices (regional ones in India, Pakistan and others), checked twice a day.
  "pro.prices": async () => {
    const plan = await Plan.ensureTrial();
    if (sellsPro && !(plan.prices?.at > Date.now() - 12 * 3600_000)) {
      const r = await api("/v1/pro/prices", { query: { app: APP.id }, timeout: 8000 });
      if (!r.error && typeof r.currency === "string" && r.monthly > 0 && r.yearly > 0) {
        await Plan.setPrices({ currency: r.currency, monthly: r.monthly, yearly: r.yearly, region: r.region || null, at: Date.now() });
      }
    }
    return Plan.status();
  },
};

ext.runtime.onMessage.addListener((msg, sender, sendResponse) => {
  if (msg?.target === "offscreen") return false;
  const handler = handlers[msg?.type];
  if (!handler) return false;
  Promise.resolve(handler(msg, sender)).then(sendResponse, (e) => sendResponse({ error: String(e?.message || e) }));
  return true;
});

ext.commands?.onCommand.addListener(async (command) => {
  if (command !== "toggle-overlay") return;
  const [tab] = await ext.tabs.query({ active: true, currentWindow: true });
  if (tab?.id !== undefined) show(tab.id, "toggle");
});

ext.runtime.onInstalled.addListener(async ({ reason }) => {
  await Plan.ensureTrial();
  if (reason === "install") ext.tabs.create({ url: ext.runtime.getURL("options/options.html#welcome") });
});
