// End to end: loads the Chrome builds of both extensions into Chromium, plays the mock server's
// test pages and checks what the overlay does. Run: node extensions/test/e2e.mjs [--shots dir]
import { execFileSync } from "node:child_process";
import { mkdtempSync, mkdirSync } from "node:fs";
import { createRequire } from "node:module";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { HEARD, log, start } from "./mock-server.mjs";

const require = createRequire(import.meta.url);
const { chromium } = require("playwright");
const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, "..");
const shotsArg = process.argv.indexOf("--shots");
const shots = shotsArg > 0 ? process.argv[shotsArg + 1] : null;
if (shots) mkdirSync(shots, { recursive: true });

execFileSync(process.execPath, [join(root, "build.mjs"), "--browser", "chrome", "--dev", "--out", "dist-test"], {
  stdio: "inherit",
  env: { ...process.env, UNDERSONG_API_BASE: "http://localhost:8787", UNDERSONG_API_TOKEN: "test-token", UNDERSONG_LRCLIB_BASE: "http://localhost:8787" },
});
const server = await start(8787);

let failures = 0;
const check = (ok, what) => { console.log(`${ok ? "✓" : "✗"} ${what}`); if (!ok) failures++; };

async function launch(app) {
  const path = join(root, "dist-test", `${app}-chrome`);
  const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), `${app}-`)), {
    headless: true,
    // The full Chromium (the default headless shell can't load extensions).
    channel: "chromium",
    viewport: { width: 1280, height: 800 },
    deviceScaleFactor: shots ? 2 : 1,
    args: [`--disable-extensions-except=${path}`, `--load-extension=${path}`, "--autoplay-policy=no-user-gesture-required"],
  });
  const worker = ctx.serviceWorkers()[0] || (await ctx.waitForEvent("serviceworker"));
  return { ctx, worker, id: new URL(worker.url()).host };
}

/** Text in the overlay's shadow root. */
const overlay = (page, app, selector) =>
  page.evaluate(([a, sel]) => document.getElementById(`${a}-overlay-host`)?.shadowRoot?.querySelector(sel)?.textContent ?? null, [app, selector]);

async function waitFor(fn, ms = 15000) {
  const end = Date.now() + ms;
  while (Date.now() < end) {
    const v = await fn();
    if (v) return v;
    await new Promise((r) => setTimeout(r, 200));
  }
  return null;
}

// ---------- Capiche ----------
{
  const { ctx, worker, id } = await launch("capiche");
  const page = await ctx.newPage();
  const errors = [];
  page.on("pageerror", (e) => errors.push(String(e)));
  await page.goto("http://localhost:8787/talk.html");
  check(await waitFor(() => page.$("#capiche-overlay-host")), "Capiche opens by itself when a talk plays");
  const translated = await waitFor(async () => {
    const t = await overlay(page, "capiche", ".translation");
    return t && t.startsWith("EN: ") ? t : null;
  });
  check(!!translated, `shows the captions with their translation ("${translated?.slice(0, 40)}…")`);
  check((await overlay(page, "capiche", ".badge")) === "Captions", "says they come from the captions");
  const req = log.translate.find((r) => r.request.speech);
  check(!!req && req.token === "test-token", "asks the API as speech, with the app token");
  check(/^latin: /.test((await overlay(page, "capiche", ".translit")) || ""), "shows the Latin-letter spelling");
  if (shots) { await page.waitForTimeout(600); await page.screenshot({ path: join(shots, "capiche-captions.png") }); }

  // Moving it.
  const card = await page.evaluateHandle(() => document.getElementById("capiche-overlay-host").shadowRoot.querySelector(".card"));
  // Paused, so no new line changes the card's height (it's anchored by its bottom until moved),
  // and dropped well away from the edges (near one, it settles against it).
  await page.evaluate(() => document.getElementById("v").pause());
  await page.waitForTimeout(400);
  // Once it's still (a new line's height eases in).
  let before = await card.boundingBox();
  for (let i = 0; i < 30; i++) {
    await page.waitForTimeout(100);
    const now = await card.boundingBox();
    if (now.x === before.x && now.y === before.y && now.height === before.height) break;
    before = now;
  }
  await page.mouse.move(before.x + 60, before.y + 16);
  await page.mouse.down();
  await page.mouse.move(300 + 60, 120 + 16, { steps: 8 });
  await page.mouse.up();
  const after = await card.boundingBox();
  check(Math.abs(after.x - 300) < 4 && Math.abs(after.y - 120) < 4, `drags anywhere (from ${Math.round(before.x)}, ${Math.round(before.y)} to ${Math.round(after.x)}, ${Math.round(after.y)})`);
  const saved = await worker.evaluate(() => chrome.storage.local.get("overlay"));
  check(saved.overlay && Math.abs(saved.overlay.x - after.x) < 2, "remembers where it was put");

  // Transparency.
  await page.evaluate(() => {
    const r = document.getElementById("capiche-overlay-host").shadowRoot;
    r.querySelector(".gear").click();
    const s = r.querySelector(".opacity");
    s.value = "70";
    s.dispatchEvent(new Event("input", { bubbles: true }));
  });
  const alpha = await page.evaluate(() => getComputedStyle(document.getElementById("capiche-overlay-host").shadowRoot.querySelector(".card")).getPropertyValue("--alpha"));
  check(Math.abs(parseFloat(alpha) - 0.3) < 0.01, `transparency slider sets the card's see-through (alpha ${alpha})`);
  if (shots) await page.screenshot({ path: join(shots, "capiche-settings.png") });

  // No captions: the sound.
  await page.goto("http://localhost:8787/nocaptions.html");
  const heard = await waitFor(async () => (await overlay(page, "capiche", ".original")) === HEARD, 25000);
  const clip = log.transcribe.find((c) => c.query.kind === "talk");
  check(!!clip && clip.ok, `sends the video's sound as 16 kHz WAV clips (${clip?.bytes} bytes, kind=talk)`);
  check(!!heard, "shows what was heard in the sound");
  check((await waitFor(async () => (await overlay(page, "capiche", ".translation")) === `EN: ${HEARD}`)) !== null, "and its translation");
  check((await overlay(page, "capiche", ".badge")) === "From the sound", "says it comes from the sound");
  if (shots) await page.screenshot({ path: join(shots, "capiche-sound.png") });

  // Free tier: today's video used, the trial over.
  await worker.evaluate(() => chrome.storage.local.set({ plan: { installedAt: 1, trialEndsAt: 2, uses: [{ key: "other", at: Date.now() }] } }));
  await page.goto("http://localhost:8787/talk.html");
  const paywall = await waitFor(async () => /today's free video/.test((await overlay(page, "capiche", ".status .text")) || ""));
  check(!!paywall, "after the trial, a second new video in a day asks for Pro");

  // Popup and settings pages.
  const popup = await ctx.newPage();
  popup.on("pageerror", (e) => errors.push(`popup: ${e}`));
  await popup.goto(`chrome-extension://${id}/popup/popup.html`);
  check(/Free/.test(await popup.textContent("#plan-kind")), "popup shows the plan");
  await popup.goto(`chrome-extension://${id}/options/options.html#welcome`);
  check((await popup.textContent("#monthly")) === "$4.99" && (await popup.textContent("#yearly")) === "$34.99", "settings page shows the prices");
  if (shots) {
    await popup.setViewportSize({ width: 900, height: 1500 });
    await popup.screenshot({ path: join(shots, "capiche-settings-page.png"), fullPage: true });
  }
  check(errors.length === 0, `no script errors${errors.length ? `: ${errors.join(" | ")}` : ""}`);
  await ctx.close();
}

// ---------- UnderSong ----------
{
  const { ctx, worker, id } = await launch("undersong");
  const page = await ctx.newPage();
  const errors = [];
  page.on("pageerror", (e) => errors.push(String(e)));
  await page.goto("http://localhost:8787/song.html");
  check(await waitFor(() => page.$("#undersong-overlay-host")), "UnderSong opens by itself when a song plays");
  const line = await waitFor(async () => {
    const t = await overlay(page, "undersong", ".translation");
    return t && t.startsWith("EN: ") ? t : null;
  });
  check(!!line, `shows the song's lyrics with their translation ("${line}")`);
  check(log.lyrics.some((q) => q.track_name === "Dil Dil Pakistan" && q.artist_name === "Vital Signs"), "looks the lyrics up by song and artist from the video's title");
  check((await overlay(page, "undersong", ".badge")) === "Lyrics", "says they're the lyrics");
  const sweep = await page.evaluate(() => {
    const el = document.getElementById("undersong-overlay-host").shadowRoot.querySelector(".translit");
    return el.classList.contains("sweep") ? el.style.getPropertyValue("--p") : null;
  });
  check(!!sweep, `karaoke line fills as it's sung (${sweep})`);
  if (shots) { await page.waitForTimeout(1500); await page.screenshot({ path: join(shots, "undersong-lyrics.png") }); }

  // The lyrics are checked against the singing.
  const checked = await waitFor(() => log.transcribe.some((c) => c.ok && c.query.kind !== "talk" && c.query.song === "Dil Dil Pakistan" && c.query.prompt), 20000);
  check(!!checked, "listens to the singing to check the lyrics' timing");
  const t = await page.evaluate(() => document.getElementById("v").currentTime);
  const shown = await overlay(page, "undersong", ".original");
  check(t > 9 && t < 25 ? /Pakistan|iman|shaan/.test(shown) : true, `still in time after the check (${t.toFixed(1)} s: "${shown}")`);

  const popup = await ctx.newPage();
  await popup.goto(`chrome-extension://${id}/popup/popup.html`);
  check(/Free trial/.test(await popup.textContent("#plan-kind")), "a new install is on the 3-day trial");
  if (shots) {
    await popup.setViewportSize({ width: 362, height: 560 });
    await popup.screenshot({ path: join(shots, "undersong-popup.png") });
  }
  check(errors.length === 0, `no script errors${errors.length ? `: ${errors.join(" | ")}` : ""}`);
  await ctx.close();
  void worker;
}

server.close();
console.log(failures ? `\n${failures} check(s) failed` : "\nAll checks passed");
process.exit(failures ? 1 : 0);
