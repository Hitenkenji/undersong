# Pricing

UnderSong Pro and Capiche Live Pro cost the same everywhere they're sold: **$4.99 a month or $34.99
a year**, with **3 days free** on a first subscription. Some countries get a **regional price**
in their own currency, roughly a third of the US price, close to what people there pay for
similar apps.

## Regional prices

The browser extensions charge these through Stripe (`backend/src/prices.json`, the one source the
API and `backend/scripts/stripe-setup.mjs` read). Set the same prices for the iPhone and iPad apps
in App Store Connect, and for the Android app in Google Play.

| Region | Monthly | Yearly | About, in US$ (monthly / yearly) |
|---|---|---|---|
| Everywhere else (US, Europe, the Gulf…) | $4.99 | $34.99 | 4.99 / 34.99 |
| India | ₹149 | ₹999 | 1.70 / 11.30 |
| Pakistan | Rs 449 | Rs 2,999 | 1.60 / 10.70 |
| Bangladesh | ৳199 | ৳1,299 | 1.65 / 10.65 |
| Nepal | Rs 249 | Rs 1,699 | 1.75 / 12.00 |
| Sri Lanka | Rs 499 | Rs 3,499 | 1.65 / 11.65 |
| Egypt | E£99 | E£699 | 2.05 / 14.55 |
| Morocco | 19 MAD | 129 MAD | 2.05 / 14.00 |
| Türkiye | ₺99.99 | ₺699.99 | 2.40 / 16.65 |
| Indonesia | Rp 29,000 | Rp 199,000 | 1.75 / 12.00 |
| Malaysia | RM 9.90 | RM 69.90 | 2.35 / 16.65 |

The US$ column uses recent exchange rates and is only a guide, because rates move. The Gulf
countries (UAE, Saudi Arabia, Qatar, Kuwait, Bahrain, Oman) pay the base price: their incomes are
close to the US's. Iran and Afghanistan aren't served by Stripe or the App Store.

To change a price or add a region, edit `prices.json` and run the setup script again. Stripe
prices can't be edited, so the script makes new ones and moves the lookup keys to them. People
already subscribed keep their old price until they change plan.

### Browser extensions (Stripe)

- The API sees each browser's country through Cloudflare. `/v1/pro/prices` gives the extension
  that country's prices to show, and Checkout charges in that currency.
- A Stripe customer pays in one currency, so someone who resubscribes keeps the currency they
  first paid in.
- Every other country pays in US dollars. You can turn on **Adaptive Pricing** (Stripe
  Dashboard › Settings › Payments › Adaptive Pricing) to show those countries the dollar price
  converted into their own currency. The regional prices above take precedence over it.
- To try a region in test mode, set `PRO_TEST_COUNTRY` on the Worker. For example:
  `npx wrangler dev --var PRO_TEST_COUNTRY:PK`, or `PRO_TEST_COUNTRY = "PK"` under `[vars]`.
  It only works with a test key.

### iPhone and iPad (App Store Connect)

1. Apps › UnderSong › Subscriptions › **Undersong Pro** (the group) › `com.undersong.pro.monthly` ›
   Subscription Prices › **Add Subscription Price**. Choose United States, $4.99, then Next.
   App Store Connect then fills in a comparable price for every other storefront.
2. On that list, change each storefront in the table to the nearest App Store price point.
   Apple only allows its own price steps, so ₹149 may come out as ₹149 or a step either side.
   Then Next › Confirm.
3. Do the same for `com.undersong.pro.yearly` ($34.99), and then for Capiche Live's two
   subscriptions.
4. The 3-day free trial is an **introductory offer** on each subscription (Free, 3 days). It
   applies in every storefront.

### Android (Google Play Console)

For the Android app, once it's built: Monetize › Products › Subscriptions › the subscription › its base plan › **Set prices**. Set
United States to $4.99 (or $34.99), let Play convert the rest, then edit the countries in the
table to these exact amounts. Play takes any amount, so they can match the table exactly. The
3-day trial is an **offer** on the base plan (Free trial, 3 days, new customers only).

## What Pro and Free include

| | Free | Pro (and the trial) |
|---|---|---|
| Songs (UnderSong) | 3 new songs a day; replays that day are free | Unlimited (fair use: 50 new a day) |
| Videos (Capiche) | 1 new video a day | Unlimited (fair use: 50 new a day) |
| Captions and lyrics | Included | Included, unlimited |
| Listening to the sound (videos with no captions or lyrics) | UnderSong: within its 3 songs a day. Capiche: 10 minutes a day | Up to 20 hours a month (fair use) |

Listening is limited because each clip of sound is written out online, and that's the costly
part of running the apps. Captions and lyrics cost almost nothing, so they never count. The
short clips UnderSong sends to check a song's timing against its lyrics don't count either.

- The browser extensions apply these rules in `extensions/src/lib/plan.js`. The amounts are in
  `extensions/apps.mjs` (`freeListenMinutesPerDay`, `proListenHoursPerMonth`).
- For the iPhone apps, the same rules are in `UndersongCore.ListeningAllowance` (`.undersong()`
  and `.capiche()`), with tests. The apps don't apply them yet. That step is to call
  `decide` before each clip `CloudSinging` sends while the words come from the sound, and to keep
  a `ListeningLog`.
