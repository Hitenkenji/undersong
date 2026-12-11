// The two products built from the one extension codebase in src/. Everything that differs
// between UnderSong and Capiche lives here; the code reads it from `APP` (config.js) at runtime.

export const APPS = {
  undersong: {
    id: "undersong",
    name: "UnderSong",
    // Store listing name (Chrome: at most 75 characters; Firefox: 50).
    storeName: "UnderSong: Lyrics Translator & Karaoke",
    description:
      "Floating, synced song translations with karaoke spelling over YouTube and other players. Drag it anywhere, set its transparency.",
    // "song": lyrics first (LRCLIB), checked against the video's captions and its sound.
    mode: "song",
    tagline: "Every song, understood.",
    // Firefox needs a fixed add-on id; Safari's app needs a bundle id.
    geckoId: "browser@undersong.app",
    bundleId: "com.undersong.app.browser",
    shortcut: "Alt+Shift+U",
    // Pro is sold on the website for desktop browsers (no app store in between).
    privacyUrl: "https://undersong.app/privacy",
    // The same plan as the iPhone app (UsagePolicy, PaywallView).
    pricing: { monthly: "$4.99", yearly: "$34.99", yearlyPerMonth: "$2.92", trialDays: 3, installTrialDays: 0, freePerDay: 3, freeListenMinutesPerDay: 0, proListenHoursPerMonth: 20 },
    unit: { one: "song", many: "songs" },
    // Sites the overlay starts on by itself. On any other page it's one click on the toolbar
    // button (activeTab), so the extension never asks to read every site.
    sites: [
      "*://*.youtube.com/*", "*://music.youtube.com/*", "*://open.spotify.com/*", "*://soundcloud.com/*",
      "*://*.instagram.com/*", "*://*.tiktok.com/*", "*://music.apple.com/*", "*://*.anghami.com/*",
      "*://*.jiosaavn.com/*", "*://gaana.com/*", "*://*.facebook.com/*", "*://vimeo.com/*",
      "*://*.dailymotion.com/*", "*://*.deezer.com/*", "*://*.wynk.in/*",
    ],
  },
  capiche: {
    id: "capiche",
    name: "Capiche Live",
    storeName: "Capiche Live: Translated Captions",
    description:
      "Live translated captions for talks, lectures and videos, Urdu Islamic lectures and Quran quotes included, in a movable overlay.",
    // "talk": captions of speech, never lyrics.
    mode: "talk",
    tagline: "Understand every word.",
    geckoId: "browser@capiche.app",
    bundleId: "com.capiche.app.browser",
    shortcut: "Alt+Shift+C",
    // capichelive.app: capiche.app belongs to someone else.
    privacyUrl: "https://capichelive.app/privacy",
    pricing: { monthly: "$4.99", yearly: "$34.99", yearlyPerMonth: "$2.92", trialDays: 3, installTrialDays: 0, freePerDay: 1, freeListenMinutesPerDay: 10, proListenHoursPerMonth: 20 },
    unit: { one: "video", many: "videos" },
    sites: [
      "*://*.youtube.com/*", "*://*.facebook.com/*", "*://vimeo.com/*", "*://*.dailymotion.com/*",
      "*://*.instagram.com/*", "*://*.tiktok.com/*", "*://*.twitch.tv/*", "*://*.x.com/*",
      "*://*.ted.com/*", "*://*.coursera.org/*", "*://*.udemy.com/*", "*://*.khanacademy.org/*",
    ],
  },
};

export const BROWSERS = ["chrome", "firefox", "safari"];
