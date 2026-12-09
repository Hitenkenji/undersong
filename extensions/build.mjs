#!/usr/bin/env node
// Builds the browser extensions: every app (UnderSong, Capiche) for every browser (Chrome and
// other Chromium browsers, Firefox, Safari) from the one codebase in src/.
//
//   node extensions/build.mjs                       all six, into extensions/dist/<app>-<browser>/
//   node extensions/build.mjs --app capiche --browser firefox --zip
//
// The API address and token come from the environment (UNDERSONG_API_BASE, UNDERSONG_API_TOKEN,
// UNDERSONG_TESTER=1 for builds with Pro unlocked) or from extensions/config.local.json, which
// git ignores. Listeners can also set the address in the extension's settings.
import { cpSync, existsSync, mkdirSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from "node:fs";
import { dirname, join, relative } from "node:path";
import { fileURLToPath } from "node:url";
import { deflateRawSync } from "node:zlib";
import { APPS, BROWSERS } from "./apps.mjs";

const here = dirname(fileURLToPath(import.meta.url));
const pkg = JSON.parse(readFileSync(join(here, "package.json"), "utf8"));

const args = process.argv.slice(2);
const arg = (name, fallback) => {
  const i = args.indexOf(`--${name}`);
  return i >= 0 && args[i + 1] && !args[i + 1].startsWith("--") ? args[i + 1] : fallback;
};
const pick = (value, all) => (value === "all" ? all : value.split(","));
const apps = pick(arg("app", "all"), Object.keys(APPS));
const browsers = pick(arg("browser", "all"), BROWSERS);
const outRoot = join(here, arg("out", "dist"));
const wantZip = args.includes("--zip");

const local = existsSync(join(here, "config.local.json")) ? JSON.parse(readFileSync(join(here, "config.local.json"), "utf8")) : {};
const apiBase = String(process.env.UNDERSONG_API_BASE ?? local.apiBase ?? "").replace(/\/+$/, "");
const apiToken = String(process.env.UNDERSONG_API_TOKEN ?? local.apiToken ?? "");
const tester = (process.env.UNDERSONG_TESTER ?? String(local.tester ?? "")) === "1" || local.tester === true;
// LRCLIB's address (a mirror, or the test server).
const lyricsBase = String(process.env.UNDERSONG_LRCLIB_BASE ?? local.lyricsBase ?? "https://lrclib.net").replace(/\/+$/, "");
// --dev: the overlay also starts by itself on pages served from this computer (for testing).
const dev = args.includes("--dev");

// The overlay's scripts, in the order they load (each adds to the page's isolated world).
const CONTENT_SCRIPTS = [
  "config.js", "lib/ext.js", "lib/languages.js", "lib/text.js", "lib/lrc.js", "lib/audio-clips.js",
  "content/overlay-css.js", "content/overlay.js", "content/captions.js", "content/audio.js", "content/main.js",
];
const BACKGROUND_SCRIPTS = ["config.js", "lib/ext.js", "lib/languages.js", "lib/text.js", "lib/plan.js", "background.js"];

function manifest(app, browser) {
  const origins = [];
  if (app.mode === "song") origins.push(`${new URL(lyricsBase).origin}/*`);
  if (apiBase) origins.push(`${new URL(apiBase).origin}/*`);
  const sites = dev ? [...app.sites, "http://localhost/*", "http://127.0.0.1/*"] : app.sites;
  const m = {
    manifest_version: 3,
    name: app.storeName,
    short_name: app.name,
    description: app.description,
    version: pkg.version,
    icons: { 16: "icons/icon-16.png", 32: "icons/icon-32.png", 48: "icons/icon-48.png", 96: "icons/icon-96.png", 128: "icons/icon-128.png" },
    action: { default_popup: "popup/popup.html", default_title: app.name, default_icon: { 16: "icons/icon-16.png", 32: "icons/icon-32.png" } },
    options_ui: { page: "options/options.html", open_in_tab: true },
    permissions: ["storage", "activeTab", "scripting"],
    host_permissions: origins,
    optional_host_permissions: ["https://*/*", "http://localhost/*", "http://127.0.0.1/*"],
    content_scripts: [{ matches: sites, js: CONTENT_SCRIPTS, run_at: "document_idle" }],
    commands: {
      "toggle-overlay": { suggested_key: { default: app.shortcut }, description: `Show or hide the ${app.name} overlay` },
    },
  };
  if (browser === "chrome") {
    m.background = { service_worker: "background.js" };
    // Hearing a whole tab's sound (tabCapture, from an offscreen page).
    m.permissions.push("tabCapture", "offscreen");
    m.minimum_chrome_version = "116";
  } else if (browser === "firefox") {
    m.background = { scripts: BACKGROUND_SCRIPTS };
    m.browser_specific_settings = {
      gecko: {
        id: app.geckoId,
        strict_min_version: "140.0",
        // Captions and short sound clips of the page go to the API to be translated.
        data_collection_permissions: { required: ["websiteContent"] },
      },
    };
  } else if (browser === "safari") {
    m.background = { scripts: BACKGROUND_SCRIPTS, persistent: false };
    // Pro from the UnderSong or Capiche app the extension ships inside.
    m.permissions.push("nativeMessaging");
    delete m.optional_host_permissions;
    m.browser_specific_settings = { safari: { strict_min_version: "16.4" } };
  }
  return m;
}

function config(app, browser) {
  return {
    id: app.id,
    name: app.name,
    mode: app.mode,
    tagline: app.tagline,
    shortcut: app.shortcut,
    proUrl: app.proUrl,
    privacyUrl: app.privacyUrl,
    pricing: app.pricing,
    unit: app.unit,
    version: pkg.version,
    browser,
    apiBase,
    apiToken,
    tester,
    lyricsBase,
    contentScripts: CONTENT_SCRIPTS,
  };
}

function copyTree(from, to, skip = () => false) {
  for (const name of readdirSync(from)) {
    const src = join(from, name);
    const rel = relative(join(here, "src"), src);
    if (skip(rel)) continue;
    const dst = join(to, name);
    if (statSync(src).isDirectory()) { mkdirSync(dst, { recursive: true }); copyTree(src, dst, skip); }
    else cpSync(src, dst);
  }
}

// ---------- Zip (stored with deflate; no dependencies) ----------

const CRC_TABLE = Array.from({ length: 256 }, (_, n) => {
  let c = n;
  for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
  return c >>> 0;
});
const crc32 = (buf) => {
  let c = 0xffffffff;
  for (const b of buf) c = CRC_TABLE[(c ^ b) & 0xff] ^ (c >>> 8);
  return (c ^ 0xffffffff) >>> 0;
};

function zipDir(dir, file) {
  const files = [];
  const walk = (d) => {
    for (const name of readdirSync(d).sort()) {
      const p = join(d, name);
      if (statSync(p).isDirectory()) walk(p);
      else files.push(p);
    }
  };
  walk(dir);
  const parts = [], central = [];
  let offset = 0;
  for (const p of files) {
    const name = Buffer.from(relative(dir, p).split("\\").join("/"));
    const data = readFileSync(p);
    const packed = deflateRawSync(data, { level: 9 });
    const crc = crc32(data);
    const head = Buffer.alloc(30);
    head.writeUInt32LE(0x04034b50, 0); head.writeUInt16LE(20, 4); head.writeUInt16LE(0x0800, 6); head.writeUInt16LE(8, 8);
    head.writeUInt16LE(0, 10); head.writeUInt16LE(0x21, 12); head.writeUInt32LE(crc, 14);
    head.writeUInt32LE(packed.length, 18); head.writeUInt32LE(data.length, 22); head.writeUInt16LE(name.length, 26); head.writeUInt16LE(0, 28);
    const dirEntry = Buffer.alloc(46);
    dirEntry.writeUInt32LE(0x02014b50, 0); dirEntry.writeUInt16LE(20, 4); dirEntry.writeUInt16LE(20, 6); dirEntry.writeUInt16LE(0x0800, 8);
    dirEntry.writeUInt16LE(8, 10); dirEntry.writeUInt16LE(0, 12); dirEntry.writeUInt16LE(0x21, 14); dirEntry.writeUInt32LE(crc, 16);
    dirEntry.writeUInt32LE(packed.length, 20); dirEntry.writeUInt32LE(data.length, 24); dirEntry.writeUInt16LE(name.length, 28);
    dirEntry.writeUInt32LE(offset, 42);
    parts.push(head, name, packed);
    central.push(dirEntry, name);
    offset += head.length + name.length + packed.length;
  }
  const size = central.reduce((n, b) => n + b.length, 0);
  const end = Buffer.alloc(22);
  end.writeUInt32LE(0x06054b50, 0); end.writeUInt16LE(files.length, 8); end.writeUInt16LE(files.length, 10);
  end.writeUInt32LE(size, 12); end.writeUInt32LE(offset, 16);
  writeFileSync(file, Buffer.concat([...parts, ...central, end]));
}

// ---------- Build ----------

const css = readFileSync(join(here, "src/content/overlay.css"), "utf8");
for (const id of apps) {
  const app = APPS[id];
  if (!app) throw new Error(`Unknown app "${id}" (${Object.keys(APPS).join(", ")})`);
  if (app.description.length > 132) throw new Error(`${app.name}'s description is over Chrome's 132 characters.`);
  for (const browser of browsers) {
    if (!BROWSERS.includes(browser)) throw new Error(`Unknown browser "${browser}" (${BROWSERS.join(", ")})`);
    const out = join(outRoot, `${id}-${browser}`);
    rmSync(out, { recursive: true, force: true });
    mkdirSync(out, { recursive: true });
    copyTree(join(here, "src"), out, (rel) => rel === join("content", "overlay.css") || (browser !== "chrome" && rel.startsWith("offscreen")));
    cpSync(join(here, "apps", id, "icons"), join(out, "icons"), { recursive: true });
    writeFileSync(join(out, "content/overlay-css.js"), `globalThis.OVERLAY_CSS = ${JSON.stringify(css)};\n`);
    writeFileSync(join(out, "config.js"), `// Made by build.mjs for ${app.name} on ${browser}.\nglobalThis.APP = ${JSON.stringify(config(app, browser), null, 2)};\n`);
    writeFileSync(join(out, "manifest.json"), JSON.stringify(manifest(app, browser), null, 2) + "\n");
    let line = `${app.name} for ${browser}: ${relative(process.cwd(), out)}`;
    if (wantZip) {
      const zip = join(outRoot, `${id}-${browser}-${pkg.version}.zip`);
      zipDir(out, zip);
      line += ` (+ ${relative(process.cwd(), zip)})`;
    }
    console.log(line);
  }
}
if (!apiBase) console.log("Note: no API address was built in (UNDERSONG_API_BASE). Set it in the extension's settings, or rebuild with it.");
