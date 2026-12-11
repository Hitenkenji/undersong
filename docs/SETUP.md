# Setup: from this repo to Undersong on your iPhone

You need a Mac with Xcode 16 or later, an iPhone on iOS 18 or later, and the Apple Developer account.

## 1. Build and run on your iPhone (about 15 minutes)

1. Install the project generator: `brew install xcodegen` (install Homebrew from https://brew.sh first if needed).
2. In the repo folder run `xcodegen`, then `open Undersong.xcodeproj`.
3. In Xcode, select the **Undersong** project, then for each of the three targets (Undersong,
   UndersongWidgets, UndersongSafari) open **Signing & Capabilities** and choose your team.
4. The bundle IDs start with `com.undersong.app`. If Xcode says they're taken, change the prefix to
   something of yours (for example `com.shan.undersong`) in `project.yml`, and update the App
   Group (`group.com.undersong.shared`) in `project.yml` and `Shared/SharedStore.swift` to match.
   Then run `xcodegen` again.
5. Plug in your iPhone, pick it as the run destination, and press Run. The first time, approve the
   developer on the phone in Settings › General › VPN & Device Management.

Purchases work in testing straight away using `Products.storekit` (no real money).

## 2. Turn on the Apple services (developer.apple.com › Certificates, IDs & Profiles › Identifiers)

For the `com.undersong.app` identifier, enable:
- **ShazamKit** (under App Services) so song recognition works.
- **App Groups**, adding `group.com.undersong.shared` to the app, widget and Safari identifiers.

## 3. Translation service (needed for Urdu and Farsi)

Apple's on-device translator covers Hindi, Spanish and Arabic into English, but not Urdu or Farsi.
For those, deploy the small API in `backend/`:

```bash
cd backend
npm install
npx wrangler login                     # free Cloudflare account
npx wrangler secret put ANTHROPIC_API_KEY
npx wrangler deploy                    # prints a URL like https://undersong-api.<you>.workers.dev
```

Optional, for the most accurate live lyrics: a Gemini API key (Google AI Studio › Get API key)
hears singing through a remix's beat far better than Whisper, and translates Urdu, Hindi,
Punjabi, Farsi and Arabic well. With it set, the API uses Gemini first and falls back to
Workers AI on any error:

```bash
npx wrangler secret put GEMINI_API_KEY
```

Put that URL in `project.yml` as `UNDERSONG_API_BASE`, run `xcodegen`, and rebuild.
It costs a few cents per new song; translations are then cached on the phone.

## 3b. Pro in Chrome and Firefox (Stripe)

The browser extensions sell Pro with Stripe ($4.99 a month or $34.99 a year, 3 days free on a
first subscription, as in the app). Do it in Stripe's **test mode** first: nothing is charged.

1. Make a Stripe account at dashboard.stripe.com and leave the **Test mode** switch on.
2. Developers › API keys: copy the **Secret key** (`sk_test_...`). Don't paste it anywhere but
   the two commands below.
3. In `backend/`, make sure the KV namespace is on (the `[[kv_namespaces]]` block in
   `wrangler.toml`, see above): Pro keeps its subscriptions there.
4. Store the key in the Worker and deploy:
   ```bash
   cd backend
   npx wrangler secret put STRIPE_SECRET_KEY        # paste sk_test_...
   npx wrangler deploy                              # note the URL it prints
   ```
5. Make the products, prices, customer portal and webhook (safe to run again):
   ```bash
   STRIPE_SECRET_KEY=sk_test_... node scripts/stripe-setup.mjs https://undersong-api.<you>.workers.dev
   ```
   It prints a webhook signing secret (`whsec_...`). Store it:
   ```bash
   npx wrangler secret put STRIPE_WEBHOOK_SECRET    # paste whsec_...
   ```
6. Build the extensions with that API (`UNDERSONG_API_BASE=https://undersong-api.<you>.workers.dev
   UNDERSONG_API_TOKEN=<APP_TOKEN> node extensions/build.mjs`), load one, open its settings ›
   Your plan › Start 3-day free trial, and pay with the test card `4242 4242 4242 4242` (any
   future date, any CVC). The settings page turns to "Free trial" within a few seconds.

Regional prices (India, Pakistan and the rest, in `backend/src/prices.json`) go on the same
Stripe prices, and each browser is shown its country's. To try one in test mode, run the Worker
with `npx wrangler dev --var PRO_TEST_COUNTRY:IN` (it only works with a test key). For every
other country you can turn on Adaptive Pricing in Stripe (Settings › Payments). The prices
to set in App Store Connect and Google Play are in `docs/PRICING.md`.

Going live: switch off Test mode in Stripe, finish the account's activation (business details,
bank account), then repeat steps 2, 4 and 5 with the live key (`sk_live_...`; the setup script
needs `--live` for it). Test-mode subscriptions don't carry over.

## 4. Safari extension

After installing the app: iPhone Settings › Apps › Safari › Extensions › Undersong › allow, and
allow it on the music sites. In Safari, tap the puzzle icon › Undersong › Show lyrics.

## 5. TestFlight

1. In App Store Connect create the app "Undersong: Lyrics Translator" with bundle ID `com.undersong.app`.
2. Under Subscriptions create the group "Undersong Pro" with `com.undersong.pro.monthly` ($4.99) and
   `com.undersong.pro.yearly` ($34.99), each with a 3-day free-trial introductory offer.
3. In Xcode: Product › Archive › Distribute App › TestFlight.
