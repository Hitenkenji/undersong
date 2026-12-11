# Privacy Policy

**UnderSong, Capiche Live, and their browser extensions**
Effective 11 December 2026

UnderSong shows the lyrics of the music around you, in time and translated. Capiche Live writes out what's being said, live, and translates it. Both apps share one engine and one server, and this policy covers both, along with their extensions for Chrome, Firefox and Safari.

In short: you don't need an account, so we don't know who you are. Sound and pictures sent to our server are processed and then thrown away. We don't sell data, show ads, or track you across other apps and websites.

## What stays on your device

- **Your library and transcripts.** The songs you've translated, the talks you've captioned, and your favourites are kept on your device only. Deleting the app deletes them.
- **Your settings.** Your languages, text size and other choices.
- **A random install number.** It's made on your device the first time it's needed. It isn't tied to your name, your Apple ID or your device's own identifiers. Its only use is described under "Timings shared by listeners".

## What leaves your device, and why

**Sound from the microphone.** The apps listen only while you've started listening, and they stop when you stop them.

- To name a song, UnderSong uses Apple's ShazamKit. Apple receives a fingerprint of the sound, not the sound itself.
- To write out words as they're sung or said, the apps use Apple's speech recognition. It runs on your device where it can, and on Apple's servers where it can't, under [Apple's privacy policy](https://www.apple.com/legal/privacy/).
- With online recognition on ("Recognise singing online" in UnderSong, "Sharper captions" in Capiche Live), short clips of a few seconds are sent to our server to be written out more accurately. We use Cloudflare Workers AI for this. Clips are processed and discarded. We don't store them or listen to them.

**Text to translate.** The lines being translated are sent to our server, which uses a language model to translate them. Depending on the moment, that's Cloudflare Workers AI, Google Gemini or Anthropic Claude. To avoid translating the same line twice, translations are kept for up to 90 days. They aren't linked to you or your device. Some translations happen on your device with Apple's Translation framework and never leave it.

**Screen reading (optional).** When you start a screen broadcast, the app reads the title and captions on your screen. Most of this happens on your device. A small picture of the caption strip may be sent to our server to read its text, using Google Cloud Vision, or Cloudflare Workers AI if that fails. Pictures are processed and discarded. Nothing is recorded, and screen reading stops when you stop the broadcast.

**Finding songs and videos.** To find a song's lyrics and timing, the apps send its title and artist, or the video's title and id, to our server and to the free lyrics library [LRCLIB](https://lrclib.net). Searches in the Watch tab go through our server to YouTube's search service. YouTube videos play in YouTube's own player, under [YouTube's terms](https://www.youtube.com/t/terms) and [Google's privacy policy](https://policies.google.com/privacy).

**Timings shared by listeners.** When a song's lyrics are found to match a video, the server remembers the song and its timing for that video, for up to a year. That way the next listener gets it straight away. If you time a video by tapping along, your timing is sent with your install number and a short code made from your network. Both are turned one-way into short keys, used only to make sure two different phones agree before a timing is shared. Nothing in this identifies you. You can turn this off with "Share what works" in UnderSong's Settings.

**Feedback you send.** When you answer "How were the lyrics?", the server keeps your rating, the problems you picked, anything you typed (up to 500 characters), the song or video title and the app version. These are kept for 180 days so we can fix what went wrong. They're stored with nothing that says who sent them.

**Publishing a timing to LRCLIB.** UnderSong can share a remix's timing with LRCLIB, but only when you tap Share. It sends the song's name, the video's length and the timed lines. Once published there, they're public under LRCLIB's terms.

## Subscriptions

Subscriptions in the apps are handled by Apple. We never see your payment details, only whether your subscription is active. If Pro is offered on the web for the browser extensions, payment is handled by [Stripe](https://stripe.com/privacy), and we don't see your card.

## Browser extensions

The extensions work like the apps:

- They read the captions shown on the video page you're watching, and send lines to our server to translate.
- They hear a tab's sound only after you click Listen, and send short clips to be written out, as above.
- Your settings are kept in your browser's own storage.

They don't read other sites, your browsing history or your tabs' contents. They only start by themselves on the video and music sites they list.

## What we don't do

- No accounts, no names, no email addresses collected by the apps.
- No advertising, no ad identifiers, no tracking across apps or websites.
- No selling or renting of data.
- No keeping of audio, screen pictures, or the text of song lyrics on our servers.

## Service providers

Our server runs on Cloudflare. The providers above (Cloudflare Workers AI, Google Gemini, Google Cloud Vision, Anthropic, YouTube, LRCLIB, and Stripe for web payments) receive only what they need to do their part, as described above.

## Children

The apps aren't directed at children under 13, and we don't knowingly collect personal information from them.

## Your choices

- Stop listening or screen reading at any time.
- Turn off online recognition ("Recognise singing online" in UnderSong, "Sharper captions" in Capiche Live), and "Share what works" in UnderSong's Settings.
- Delete songs and transcripts in the app, or delete the app to remove everything it kept on your device.
- Withdraw the microphone or speech recognition permission in your device's Settings.

Because we don't hold data that identifies you, there's nothing on our servers we could find and hand back to you. If you have a question or a request, we're glad to help.

## Changes

If this policy changes, the new version will be posted here with a new effective date.

## Contact

Questions about privacy: open an issue at [github.com/Hitenkenji/undersong/issues](https://github.com/Hitenkenji/undersong/issues), or use the support link on the app's App Store page.
