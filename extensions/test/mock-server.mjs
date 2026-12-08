// A stand-in for the UnderSong API and LRCLIB, with test pages, for the end-to-end test
// (e2e.mjs). Translations are "EN: <line>", the karaoke spelling "latin: <line>", and every
// sound clip is "heard" as the same Urdu words. Pro runs the real backend/src/pro.ts against a
// fake Stripe at /stripe (set up by backend/scripts/stripe-setup.mjs, as Shan would).
import { execFile } from "node:child_process";
import { createServer } from "node:http";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { createFakeStripe, memoryKV } from "../../backend/test/fake-stripe.mjs";
import { handlePro, proRoute } from "../../backend/src/pro.ts";

const backend = join(dirname(fileURLToPath(import.meta.url)), "../../backend");

export const HEARD = "دل دل پاکستان جان جان پاکستان";
const URDU = ["السلام علیکم، آج ہم صبر کے بارے میں بات کریں گے۔", "اللہ تعالیٰ صبر کرنے والوں کے ساتھ ہے۔", "یہ قرآن مجید میں کئی جگہ آیا ہے۔", "تو ہمیں مشکل وقت میں صبر کرنا چاہیے۔", "اور شکر بھی ادا کرنا چاہیے۔", "یہی مومن کی نشانی ہے۔", "اب ہم ایک حدیث سنتے ہیں۔", "جزاک اللہ خیراً۔"];
const LYRICS = ["Dil dil Pakistan", "Jaan jaan Pakistan", "Tera pyar hai mera iman", "Dil dil Pakistan", "Jaan jaan Pakistan", "Mere watan ki shaan"];

/** Seconds of sound with a voice-like rise and fall, so it isn't dropped as silence. */
function wav(seconds, rate = 16000) {
  const n = seconds * rate, buf = Buffer.alloc(44 + n * 2);
  buf.write("RIFF", 0); buf.writeUInt32LE(36 + n * 2, 4); buf.write("WAVEfmt ", 8); buf.writeUInt32LE(16, 16);
  buf.writeUInt16LE(1, 20); buf.writeUInt16LE(1, 22); buf.writeUInt32LE(rate, 24); buf.writeUInt32LE(rate * 2, 28);
  buf.writeUInt16LE(2, 32); buf.writeUInt16LE(16, 34); buf.write("data", 36); buf.writeUInt32LE(n * 2, 40);
  for (let i = 0; i < n; i++) {
    const t = i / rate, env = 0.5 + 0.5 * Math.sin(2 * Math.PI * 2.5 * t);
    const v = env * (0.35 * Math.sin(2 * Math.PI * 220 * t) + 0.15 * Math.sin(2 * Math.PI * 440 * t) + 0.05 * (Math.random() - 0.5));
    buf.writeInt16LE(Math.round(v * 32767), 44 + i * 2);
  }
  return buf;
}
const SOUND = wav(45);

const vtt = () => "WEBVTT\n\n" + URDU.map((line, i) => {
  const t = (s) => `00:00:${String(s).padStart(2, "0")}.000`;
  return `${t(i * 4)} --> ${t(i * 4 + 4)}\n${line}`;
}).join("\n\n") + "\n";

const lrc = () => LYRICS.map((l, i) => `[00:${String(i * 5 + 1).padStart(2, "0")}.00]${l}`).join("\n");

const page = (title, body, script = "") => `<!doctype html><html><head><meta charset="utf-8"><title>${title}</title>
<style>body{margin:0;font:16px system-ui;background:#0f0f0f;color:#eee}video{display:block;width:960px;height:540px;background:#222;margin:24px auto}</style></head>
<body><h1 style="text-align:center;font-weight:600">${title}</h1>${body}<script>${script}</script></body></html>`;

export const log = { translate: [], transcribe: [], lyrics: [], pro: [] };

export const TOKEN = "test-token";

export async function start(port = 8787) {
  const origin = `http://localhost:${port}`;
  const kv = memoryKV();
  const stripe = createFakeStripe({
    base: `${origin}/stripe`,
    deliver: (payload, signature) => fetch(`${origin}/v1/stripe/webhook`, { method: "POST", body: payload, headers: { "stripe-signature": signature } }),
  });
  // `country`: where the browser seems to be, for regional prices (set by the test).
  const options = { country: null };
  const proEnv = () => ({ STRIPE_SECRET_KEY: "sk_test_fake", STRIPE_WEBHOOK_SECRET: stripe.state.webhookSecret, STRIPE_API_BASE: `${origin}/stripe`, TRANSLATIONS: kv, PRO_TEST_COUNTRY: options.country || undefined });

  const server = createServer(async (req, res) => {
    const url = new URL(req.url, origin);
    const body = await new Promise((r) => { const parts = []; req.on("data", (c) => parts.push(c)); req.on("end", () => r(Buffer.concat(parts))); });
    const json = (data, status = 200) => { res.writeHead(status, { "content-type": "application/json" }); res.end(JSON.stringify(data)); };
    const send = (type, data) => { res.writeHead(200, { "content-type": type }); res.end(data); };
    if (url.pathname.startsWith("/stripe/")) return stripe.serve(req, res, url.pathname.slice("/stripe".length), body.toString());
    // As backend/src/index.ts routes them.
    const pro = proRoute(url, req.method);
    if (pro) {
      log.pro.push({ method: req.method, path: url.pathname, token: req.headers["x-undersong-token"] || null });
      if (!pro.open && req.headers["x-undersong-token"] !== TOKEN) return json({ error: "Unauthorized" }, 401);
      const headers = Object.fromEntries(["content-type", "stripe-signature", "x-undersong-token"].filter((h) => req.headers[h]).map((h) => [h, req.headers[h]]));
      const request = new Request(url, { method: req.method, headers, body: req.method === "POST" ? body : undefined });
      const reply = await handlePro(request, url, proEnv());
      res.writeHead(reply.status, Object.fromEntries(reply.headers));
      return res.end(Buffer.from(await reply.arrayBuffer()));
    }
    switch (url.pathname) {
      case "/health": return json({ ok: true });
      case "/v1/translate": {
        const request = JSON.parse(body.toString());
        log.translate.push({ request, token: req.headers["x-undersong-token"] || null });
        return json({ lines: request.lines.map((line, index) => ({ index, meaning: `EN: ${line}`, transliteration: `latin: ${line}` })) });
      }
      case "/v1/transcribe": {
        const ok = body.toString("ascii", 0, 4) === "RIFF" && body.readUInt32LE(24) === 16000 && body.readUInt16LE(22) === 1;
        log.transcribe.push({ bytes: body.length, ok, query: Object.fromEntries(url.searchParams) });
        // Talk is heard as Urdu; a song as its chorus (in the Latin letters its lyrics use).
        const text = url.searchParams.get("kind") === "talk" ? HEARD : "Dil dil Pakistan jaan jaan Pakistan";
        return ok ? json({ text, words: [], language: "ur", engine: "mock" }) : json({ error: "Not a 16 kHz mono WAV" }, 400);
      }
      case "/v1/videomap": return json({ error: "No map for this video." }, 404);
      case "/api/get": case "/api/search": {
        log.lyrics.push(Object.fromEntries(url.searchParams));
        const record = { id: 42, trackName: "Dil Dil Pakistan", artistName: "Vital Signs", duration: 45, instrumental: false, plainLyrics: LYRICS.join("\n"), syncedLyrics: lrc() };
        return url.pathname === "/api/get" ? json(record) : json([record]);
      }
      case "/sound.wav": return send("audio/wav", SOUND);
      case "/captions.vtt": return send("text/vtt", vtt());
      case "/talk.html":
        return send("text/html", page("Sabr: a talk in Urdu", `<video id="v" src="/sound.wav" controls crossorigin><track kind="captions" srclang="ur" src="/captions.vtt" default></video>`,
          `document.getElementById("v").play().catch(()=>{});`));
      case "/nocaptions.html":
        return send("text/html", page("A talk with no captions", `<video id="v" src="/sound.wav" controls></video>`, `document.getElementById("v").play().catch(()=>{});`));
      case "/song.html":
        return send("text/html", page("Vital Signs - Dil Dil Pakistan (Official Video)", `<video id="v" src="/sound.wav" controls></video>`,
          `navigator.mediaSession.metadata = new MediaMetadata({ title: "Vital Signs - Dil Dil Pakistan (Official Video)", artist: "Vital Signs" });
           document.getElementById("v").play().catch(()=>{});`));
      default: res.writeHead(404); res.end("not found");
    }
  });
  await new Promise((resolve) => server.listen(port, resolve));
  // Products, prices, portal and webhook, made by the real setup script.
  await promisify(execFile)(process.execPath, [join(backend, "scripts/stripe-setup.mjs"), origin], {
    env: { ...process.env, STRIPE_SECRET_KEY: "sk_test_fake", STRIPE_API_BASE: `${origin}/stripe` },
  });
  server.stripe = stripe;
  server.options = options;
  server.kv = kv;
  return server;
}

if (process.argv[1] && import.meta.url.endsWith(process.argv[1].split("/").pop())) {
  start().then(() => console.log("Mock API and test pages on http://localhost:8787 (talk.html, nocaptions.html, song.html)"));
}
