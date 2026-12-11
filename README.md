# Undersong: Lyrics Translator

Floating, synced song translations with karaoke transliteration. Play a song in Urdu, Hindi,
Spanish, Arabic, Farsi or another language, and Undersong shows each line in the original
script, its meaning, and how to sing it in Latin letters, floating over the app you're using.

iPhone and iPad apps (UnderSong, and Capiche for talks and lectures), and browser extensions for
both on Chrome, Firefox and Safari. Android next.

## What's here

| Folder | What it is |
|---|---|
| `Undersong/` | The iPhone app (SwiftUI, iOS 18+) |
| `UndersongWidgets/` | Live Activity (Lock Screen + Dynamic Island) and a home-screen widget |
| `UndersongSafari/` | The iPhone app's Safari Web Extension: a draggable overlay with adjustable transparency |
| `extensions/` | UnderSong and Capiche for Chrome, Firefox and Safari, from one codebase ([extensions/README.md](extensions/README.md)) |
| `Packages/UndersongCore/` | Shared Swift logic: lyric sync and edit detection, LRC parsing, transliteration, free-tier rules. Builds and tests on Linux too |
| `backend/` | Tiny translation API (Cloudflare Worker + Claude). Stores no lyrics |
| `docs/` | Setup guide and Phase 0 test plan |

## How a song flows through the app

1. **Identify** the song: Apple Music's now-playing info when available (exact position, works with
   headphones), otherwise ShazamKit through the microphone.
2. **Get lyrics** (no licence fees at launch): the user's saved or pasted lyrics, then LRCLIB
   community lyrics if the user turned that on. LRCLIB is fetched by the phone; our servers never
   store lyric text.
3. **Check against the audio**: on-device speech recognition hears ~10 s at a time and
   `LyricsTracker` lines it up with the lyrics. It follows radio edits, cut verses, short Reels and
   sped-up versions, and if the lyrics don't match this version at all it switches to step 4.
4. **Fallback**: transcribe the singing itself and translate that, marked "from audio".

Translation uses Apple's on-device Translation framework when it supports the language pair and
the Undersong API (Claude) otherwise, which today includes Urdu and Farsi. Karaoke spelling is
rule-based on device (Hindi schwa deletion, an Urdu/Farsi/Arabic song-word lexicon) with the model
filling in words the rules have to guess.

## Pricing (StoreKit 2)

Free: 3 new songs a day (counted after 30 s on screen; replays and library songs are free).
Pro: $4.99/month or $34.99/year, both with a 3-day free trial. Product IDs
`com.undersong.pro.monthly` and `com.undersong.pro.yearly`; `Products.storekit` lets you test
purchases in the simulator without App Store Connect.

## Getting it running

See [docs/SETUP.md](docs/SETUP.md). Short version, on a Mac with Xcode 16 or later:

```bash
brew install xcodegen
xcodegen            # creates Undersong.xcodeproj from project.yml
open Undersong.xcodeproj
```

Set your team under Signing & Capabilities, pick your iPhone, and run.

## Tests

```bash
swift test --package-path Packages/UndersongCore   # 29 tests: sync, edits, transliteration, free tier
npm install --prefix backend && npm run typecheck --prefix backend
node --test extensions/test/unit.test.mjs && node extensions/test/e2e.mjs   # browser extensions
```

## iPhone limits worth knowing

- iOS doesn't let apps draw over other apps, so the floating window is Picture in Picture. You can
  move and resize it but Apple doesn't allow it to be see-through; it offers Glass, Night and
  Daylight looks instead. The Safari overlay does have a transparency slider.
- iOS doesn't let apps hear other apps' audio. Undersong listens through the mic, which can't hear
  headphones. With headphones, Apple Music still syncs exactly; for other apps, paste the lyrics.
