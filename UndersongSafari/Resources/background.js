// Undersong Safari extension: background worker.
// Talks to the app's native handler (settings, karaoke spelling, translation, free tier)
// and fetches community lyrics from LRCLIB on the user's device when they've opted in.

const APP_ID = "com.undersong.app";

function native(message) {
  return browser.runtime.sendNativeMessage(APP_ID, message).catch((e) => ({ error: String(e) }));
}

async function fetchLyrics({ title, artist, duration }) {
  const ua = { headers: { "Lrclib-Client": "Undersong Safari 0.1 (https://undersong.app)" } };
  const q = new URLSearchParams({ track_name: title, artist_name: artist || "" });
  if (duration) {
    const exact = new URLSearchParams(q);
    exact.set("duration", String(Math.round(duration)));
    const r = await fetch(`https://lrclib.net/api/get?${exact}`, ua);
    if (r.ok) return r.json();
  }
  const r = await fetch(`https://lrclib.net/api/search?${q}`, ua);
  if (!r.ok) return null;
  const results = await r.json();
  // Prefer synced lyrics with the closest duration, like the iPhone app does.
  const score = (x) =>
    (x.syncedLyrics ? 2 : 0) - (duration && x.duration ? Math.min(3, Math.abs(x.duration - duration) / 5) : 0) - (x.instrumental ? 5 : 0);
  return results.sort((a, b) => score(b) - score(a))[0] || null;
}

browser.runtime.onMessage.addListener((msg, _sender, sendResponse) => {
  (async () => {
    switch (msg.type) {
      case "status": return native({ action: "status" });
      case "romanize": return native({ action: "romanize", lines: msg.lines, language: msg.language });
      case "useSong": return native({ action: "useSong", key: msg.key });
      case "translate": return native({ action: "translate", request: msg.request });
      case "titleHint": return native({ action: "titleHint", title: msg.title, url: msg.url });
      case "lyrics": return fetchLyrics(msg.song).catch(() => null);
      default: return { error: "unknown" };
    }
  })().then(sendResponse);
  return true;
});
