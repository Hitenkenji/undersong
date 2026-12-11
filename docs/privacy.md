# Privacy Policy

**UnderSong, Capiche Live, and their browser extensions**
Effective 11 December 2026 (updated the same day: who writes out the clips, and Google's free tier)

UnderSong shows the lyrics of the music around you, in time and translated. Capiche Live writes out what's being said, live, and translates it. Both apps share one engine and one server, and this policy covers both, along with their extensions for Chrome, Firefox and Safari.

In short: you don't need an account, so we don't know who you are. Sound and pictures sent to our server are processed and then thrown away by us. Some of the services that process them may keep them, as said below. We don't sell data, show ads, or track you across other apps and websites.

## What stays on your device

- **Your library and transcripts.** The songs you've translated, the talks you've captioned, and your favourites are kept on your device only. Deleting the app deletes them.
- **Your settings.** Your languages, text size and other choices.
- **A random install number.** It's made on your device the first time it's needed. It isn't tied to your name, your Apple ID or your device's own identifiers. Its only use is described under "Timings shared by listeners".

## What leaves your device, and why

**Sound from the microphone.** The apps listen only while you've started listening, and they stop when you stop them.

- To name a song, UnderSong uses Apple's ShazamKit. Apple receives a fingerprint of the sound, not the sound itself.
- To write out words as they're sung or said, the apps use Apple's speech recognition. It runs on your device where it can, and on Apple's servers where it can't, under [Apple's privacy policy](https://www.apple.com/legal/privacy/).
- With online hearing on ("Hear the words online" in UnderSong, which it asks you about when you first open it; "Sharper captions" in Capiche Live, on unless you turn it off), short clips of a few seconds are sent to our server to be written out more accurately. We don't store them or listen to them. Our server has them written out by:
  - **Google Gemini**, for singing and Quran recitations;
  - **ElevenLabs**, for speech (talks, lectures, conversations);
  - **Cloudflare Workers AI** (OpenAI's Whisper model, run by Cloudflare), when the others can't.

  We use Gemini's free tier. On it, Google may keep what it's sent and use it to improve its products, and its reviewers may read or listen to it, though not linked to you. So clips of speech (which may be a private conversation) are never sent to Gemini's free tier, and if you're in the European Economic Area, the UK or Switzerland nothing of yours is sent to it at all. ElevenLabs and Cloudflare process clips under their own privacy policies.

**Text to translate.** The lines being translated (the words of a song, or of what was said) are sent to our server, which uses a language model to translate them. Depending on the moment, that's Google Gemini, Cloudflare Workers AI or Anthropic Claude. As above, Google may keep text sent to Gemini's free tier to improve its products; lines from the European Economic Area, the UK and Switzerland go to the other models instead. To avoid translating the same line twice, translations are kept for up to 90 days. They aren't linked to you or your device. Some translations happen on your device with Apple's Translation framework or Apple Intelligence and never leave it. Don't use Capiche Live's translation for anything confidential.

**Screen reading (optional).** When you start a screen broadcast, the app reads the title and captions on your screen. Most of this happens on your device. A small picture of the caption strip may be sent to our server to read its text, using Google Cloud Vision, or Cloudflare Workers AI if that fails. Pictures are processed and discarded. Nothing is recorded, and screen reading stops when you stop the broadcast.

**Finding songs and videos.** To name a song and find its timing, the apps send its title and artist, or the video's title and id, to our server. When a song can't be named from its sound, a few of the words heard in it go to our server too, to search for it (with Cloudflare Workers AI and the Genius song search). The browser extensions can also look the song up in the free lyrics library [LRCLIB](https://lrclib.net); the iPhone and iPad apps don't. Searches in the Watch tab go through our server to YouTube's search service. YouTube videos play in YouTube's own player, under [YouTube's terms](https://www.youtube.com/t/terms) and [Google's privacy policy](https://policies.google.com/privacy).

**Timings shared by listeners.** When a song's lyrics are found to match a video, the server remembers the song and its timing for that video, for up to a year. That way the next listener gets it straight away. If you time a video by tapping along, your timing is sent with your install number and a short code made from your network. Both are turned one-way into short keys, used only to make sure two different phones agree before a timing is shared. Nothing in this identifies you. You can turn this off with "Share what works" in UnderSong's Settings.

**Feedback you send.** When you answer "How were the lyrics?", the server keeps your rating, the problems you picked, anything you typed (up to 500 characters), the song or video title and the app version. These are kept for 180 days so we can fix what went wrong. They're stored with nothing that says who sent them.

## Subscriptions

Subscriptions in the apps are handled by Apple. We never see your payment details, only whether your subscription is active. If Pro is offered on the web for the browser extensions, payment is handled by [Stripe](https://stripe.com/privacy), and we don't see your card.

## Browser extensions

The extensions work like the apps:

- They read the captions shown on the video page you're watching, and send lines to our server to translate.
- They hear a tab's sound only after you click Listen, and send short clips to be written out, as above.
- They can look up a song's lyrics on LRCLIB, from your browser.
- Your settings are kept in your browser's own storage.

They don't read other sites, your browsing history or your tabs' contents. They only start by themselves on the video and music sites they list.

## What we don't do

- No accounts, no names, no email addresses collected by the apps.
- No advertising, no ad identifiers, no tracking across apps or websites.
- No selling or renting of data.
- No keeping of audio, screen pictures, or the text of song lyrics on our servers.
- No selling of what you say or hear to anyone, and no use of it to train AI models of our own.

## Service providers

Our server runs on Cloudflare. The providers above (Cloudflare Workers AI, Google Gemini, Google Cloud Vision, ElevenLabs, Anthropic, Apple, YouTube, LRCLIB for the browser extensions, and Stripe for web payments) receive only what they need to do their part, as described above, and handle it under their own privacy policies: [Google](https://policies.google.com/privacy), [ElevenLabs](https://elevenlabs.io/privacy-policy), [Cloudflare](https://www.cloudflare.com/privacypolicy/), [Anthropic](https://www.anthropic.com/legal/privacy).

## Children

The apps aren't directed at children under 13, and we don't knowingly collect personal information from them.

## Your choices

- Stop listening or screen reading at any time.
- Turn off online hearing ("Hear the words online" in UnderSong, "Sharper captions" in Capiche Live), and "Share what works" in UnderSong's Settings.
- Delete songs and transcripts in the app, or delete the app to remove everything it kept on your device.
- Withdraw the microphone or speech recognition permission in your device's Settings.

Because we don't hold data that identifies you, there's nothing on our servers we could find and hand back to you. If you have a question or a request, we're glad to help.

## Changes

If this policy changes, the new version will be posted here with a new effective date.

## Contact

Questions about privacy: see the [support page](support.md), or open an issue at [github.com/Hitenkenji/undersong/issues](https://github.com/Hitenkenji/undersong/issues). The [terms of use](terms.md) cover the rest.
