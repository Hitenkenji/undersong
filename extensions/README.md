# UnderSong and Capiche for Chrome, Firefox and Safari

One WebExtension codebase (`src/`) builds both apps for all three browsers:

| | UnderSong | Capiche |
|---|---|---|
| What it does | Song lyrics, translated, with karaoke spelling | Live translated captions for talks, lectures and videos |
| Words from | 1. lyrics (LRCLIB) timed to the video and checked against the singing, 2. the video's captions, 3. its sound | 1. the video's captions, 2. captions as they appear, 3. its sound |
| Chrome, Edge, Brave, Opera | `dist/undersong-chrome` | `dist/capiche-chrome` |
| Firefox (140+) | `dist/undersong-firefox` | `dist/capiche-firefox` |
| Safari (Mac, and iPhone/iPad with `--ios`) | `dist/undersong-safari` → `safari/UnderSong` | `dist/capiche-safari` → `safari/Capiche` |

Everything that differs between the two apps is in `apps.mjs` (names, mode, sites, prices,
shortcut). The code reads it as `APP` at runtime.

## Build

```bash
UNDERSONG_API_BASE=https://undersong-api.<you>.workers.dev UNDERSONG_API_TOKEN=<APP_TOKEN> \
  node extensions/build.mjs --zip
```

Or put `{ "apiBase": "...", "apiToken": "..." }` in `extensions/config.local.json` (git ignores
it). Without an address built in, listeners can set one in the extension's settings page under
Server. `--app capiche`, `--browser firefox` and `UNDERSONG_TESTER=1` (Pro unlocked, like the
iPhone app's tester builds) narrow or change a build.

## Try it

- **Chrome**: `chrome://extensions` › Developer mode › Load unpacked › `extensions/dist/undersong-chrome`.
- **Firefox**: `about:debugging#/runtime/this-firefox` › Load Temporary Add-on › the build's `manifest.json`.
- **Safari (Mac)**: `bash extensions/scripts/package-safari.sh`, open `extensions/safari/UnderSong/UnderSong.xcodeproj`,
  pick your team, Run. Then Safari › Settings › Advanced › Show features for web developers, and
  Develop › Allow Unsigned Extensions, and turn it on in Safari › Settings › Extensions.

Then play a song (UnderSong) or a talk (Capiche) on YouTube. The card opens by itself on the
sites in `apps.mjs`; on any other page, click the toolbar button and Show the overlay.

## The overlay

- Drag it by any part of it; pull its bottom-right corner to resize. It remembers where it was.
- Its settings button: see-through (0 to 100%), text size, which lines to show (original,
  karaoke/Latin letters, translation), translation language, Glass/Night/Daylight looks.
- The lock lets clicks through to the video underneath while it stays on screen.
- Minimise turns it into a small pill with the current line. It follows the video into full screen.
- `Alt+Shift+U` (UnderSong) or `Alt+Shift+C` (Capiche) shows or hides it.

## How it hears a video with no captions

Short clips (8 s for songs, 6 s for talk, as on the iPhone) go to the API's `/v1/transcribe` as
16 kHz WAV, and what comes back is translated with `/v1/translate`. Nothing is kept.

- **Chrome**: the video's own sound is copied with `captureStream()`, which leaves the page
  alone. For players that don't allow that (sound from another site, DRM), the popup's
  **Listen to this tab** hears the whole tab through `chrome.tabCapture` in an offscreen page,
  and plays it on so nothing goes quiet.
- **Firefox and Safari** have no tab capture. The `<video>` is routed through Web Audio and on to
  the speakers, only for sound the page itself serves or streams (YouTube does), since other
  sound can't be heard that way. If a site gives silence anyway, the extension stops, remembers
  the site, and suggests captions instead.

For songs, the lyrics are checked against clips of the singing until they line up, then every
third clip (every clip for remixes, mashups and other edits). A strong match, or two that agree,
moves the lyrics to where the singer really is, so cut verses, repeated choruses and short edits
stay in time. Slowed and sped-up versions are stretched by the title and the two lengths, and
the crowd's timing map for a YouTube video (`/v1/videomap`) is used when there is one. If three
clips in a row don't match the lyrics, it switches to the video's captions or its sound.

## Plans

These are the same as the iPhone app's (all of it is in `docs/PRICING.md`):

- **Free:** 3 new songs (UnderSong) or 1 video (Capiche) a day. Each counts after 30 s on
  screen, and replays that day are free.
- **Pro:** $4.99 a month or $34.99 a year, and unlimited (fair use is 50 new a day). A first
  subscription starts with a 3-day free trial.
- **Regional prices:** India, Pakistan, Bangladesh, Nepal, Sri Lanka, Egypt, Morocco, Türkiye,
  Indonesia and Malaysia pay a local price in their own currency (`backend/src/prices.json`).
  The settings page shows each browser its country's price.
- **Listening to the sound** (a video with no captions, or a song with no lyrics) has its own
  allowance. Pro gets up to 20 hours a month. Capiche's free tier gets 10 minutes a day on top
  of its video. Captions, lyrics, and the clips that check lyrics' timing never count. These
  amounts are `proListenHoursPerMonth` and `freeListenMinutesPerDay` in `apps.mjs`.
- **Safari:** inside the iPhone, iPad or Mac app, the app's own subscription counts (through
  native messaging).
- **Trial from install:** `installTrialDays` in `apps.mjs` can add a no-card trial that starts
  when the extension is installed. It's 0 now, so, as in the app, the only trial is the one
  that comes with a subscription.

### Selling Pro with Stripe

Browser stores don't sell subscriptions, so Chrome and Firefox sell Pro with Stripe Checkout,
through the API (`backend/src/pro.ts`):

1. "Start 3-day free trial" on the settings page (the popup and the overlay's Go Pro open it)
   asks `POST /v1/pro/checkout` for a Checkout page for the plan picked, and opens it.
2. Stripe sends the buyer back to `/v1/pro/done`, which links the subscription to this
   browser's private install id and shows a **Pro code**. Stripe's webhook
   (`/v1/stripe/webhook`) does the same, and keeps it up to date: renewals, plan changes,
   cancellations, failed cards.
3. The extension sees the done page load and asks `GET /v1/pro/status`; the settings page also
   checks every few seconds while the checkout is open. After that it checks every 6 hours,
   and when a paid period runs out.
4. "Manage subscription" opens Stripe's customer portal (cancel, switch monthly/yearly, card,
   invoices). The Pro code unlocks the same app in up to 10 other browsers.

Safari is part of the App Store app, so it has no Stripe buttons (App Review 3.1.1); it takes
a Pro code, as 3.1.3(b) allows for a subscription bought on another platform. Setting up Stripe:
see `docs/SETUP.md`, "Pro in Chrome and Firefox (Stripe)".

## Tests

```bash
node --test extensions/test/unit.test.mjs   # titles, matching, sentences, LRC, clips, plans
node extensions/test/e2e.mjs                # both Chrome builds in Chromium against a mock API
node --test backend/test/pro.test.mjs       # Pro's API and the Stripe setup script, against a fake Stripe
```

The end-to-end test plays `test/mock-server.mjs`'s pages: a talk with captions, one with only
sound, and a song with lyrics. It checks the overlay opens, translates, follows the sound,
drags, remembers its place, changes transparency, and asks for Pro past the free tier. Then it
buys Pro through a fake Stripe (the real `backend/src/pro.ts` and setup script): the trial
starts, the settings page unlocks by itself, the portal opens, a second browser unlocks with
the Pro code, and a cancelled plan goes back to free.
`--shots <dir>` saves screenshots.

## Store checklist

- Chrome Web Store: upload `undersong-chrome-<version>.zip`. Explain `tabCapture` and `offscreen`
  (hearing a tab the listener chose, to caption it) and the content scripts' sites.
- Firefox Add-ons: `undersong-firefox-<version>.zip`. The manifest declares
  `data_collection_permissions: websiteContent` (captions and sound clips go to the API).
- Safari: archive the Xcode project from `package-safari.sh` and submit to the Mac App Store.
- All: a privacy policy at `privacyUrl` saying clips and caption text are sent to be translated
  and are not stored, that lyrics come from LRCLIB straight to the browser, and that Stripe
  handles payments (the API keeps only a random install id, the Pro code and the plan's dates).
- Pro: switch Stripe to live mode first (`docs/SETUP.md`, "Going live").
