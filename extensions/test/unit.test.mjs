// Unit tests for the shared code that runs without a browser: node --test extensions/test/
import assert from "node:assert/strict";
import { test } from "node:test";

// The scripts add themselves to globalThis, as they do in the browser.
const store = {};
globalThis.ext = {
  storage: { local: {
    get: async (k) => ({ [k]: structuredClone(store[k]) }),
    set: async (o) => { Object.assign(store, structuredClone(o)); },
  } },
  runtime: {},
};
globalThis.APP = { browser: "chrome", tester: false, pricing: { trialDays: 3, freePerDay: 1 } };
await import("../src/lib/text.js");
await import("../src/lib/lrc.js");
await import("../src/lib/audio-clips.js");
await import("../src/lib/plan.js");

test("song titles: artist, song and version", () => {
  const a = TextKit.parseTitle("Atif Aslam - Tera Hone Laga Hoon (Official Video) | Slowed + Reverb");
  assert.equal(a.artist, "Atif Aslam");
  assert.equal(a.title, "Tera Hone Laga Hoon");
  assert.ok(a.version.slowed && a.version.reverb);
  const b = TextKit.parseTitle("Pasoori (Sped Up)", "Ali Sethi - Topic");
  assert.equal(b.title, "Pasoori");
  assert.equal(b.artist, "Ali Sethi");
  assert.ok(b.version.sped);
  const c = TextKit.parseTitle("Bad Bunny - DtMF [Remix] ft. Someone");
  assert.equal(c.title, "DtMF");
  assert.ok(c.version.remix);
});

test("scripts and languages", () => {
  assert.equal(TextKit.languageFromScript("تو ہمیں مشکل وقت میں صبر کرنا چاہیے"), "ur");
  assert.equal(TextKit.languageFromScript("دل دل پاکستان"), null, "could be Urdu or Farsi");
  assert.equal(TextKit.languageFromScript("دلم برای تو تنگ شده"), "fa");
  assert.equal(TextKit.languageFromScript("मेरा दिल"), "hi");
  assert.equal(TextKit.languageFromScript("حبيبي يا نور العين"), "ar");
  assert.equal(TextKit.languageFromScript("hello"), null);
  assert.ok(TextKit.isRTL("سلام"));
});

test("heard words match the right lyric line", () => {
  const lines = ["Tu jo mila", "Le ke chala", "Dil dil Pakistan", "Jaan jaan Pakistan"];
  const heard = "dil dil pakistaan jan jaan";
  const scores = lines.map((l) => TextKit.containment(heard, l));
  assert.equal(scores.indexOf(Math.max(...scores)), 2);
  assert.ok(TextKit.similarity("tera pyar hai mera iman", "Tera pyaar hai mera imaan") > 0.6);
});

test("caption pieces become sentences", () => {
  const out = TextKit.sentences([
    { time: 0, text: "so today we will" }, { time: 2, text: "talk about patience." },
    { time: 4, text: "Allah is with" }, { time: 5, text: "those who are patient" }, { time: 9, text: "and grateful" },
  ]);
  assert.deepEqual(out.map((s) => s.text), ["so today we will talk about patience.", "Allah is with those who are patient", "and grateful"]);
  assert.equal(out[1].time, 4);
});

test("translations: English letters, a paragraph for one line, a stray script", () => {
  const P = TextKit.translationProblem;
  assert.equal(P("Unke liye sirf chaar ya paanch naare", "Only four or five slogans for them", "ur", false), "romanised");
  assert.equal(P("ان کے لیے صرف چار یا پانچ نعرے", "Only four or five slogans for them", "ur", false), null);
  assert.equal(P("Solo cuatro o cinco lemas", "Only four or five slogans", "es", false), null);
  assert.equal(P("Jannah", "Jannah", "ur", false), null, "a name alone is the same in any letters");
  const paragraph = "یہ ایک لمبا جملہ ہے جو پچھلی سطروں کا ترجمہ بھی کرتا ہے۔ ".repeat(4);
  assert.equal(P(paragraph, "He said yes", "ur", true), "overlong");
  assert.equal(P(paragraph, "He said yes", "ur", false), null);
  assert.equal(P("اس نے ہاں کہا", "He said yes", "ur", true), null);

  const source = "focus and try to act upon it; because the Quran says that such people receive";
  const meaning = "قران کہتا ہے کہ ایسے لوگ нагر انعام پاتے ہیں";
  assert.equal(P(meaning, source, "ur", false), "strayScript");
  assert.equal(TextKit.withoutStrayWords(meaning, source, "ur"), "قران کہتا ہے کہ ایسے لوگ انعام پاتے ہیں");
  assert.equal(TextKit.withoutStrayWords("нагр слово انعام", source, "ur"), null, "most of it stray: asked again, not cut");
  // A name, a reference, ﷺ and the line's own script are all at home.
  assert.equal(P("نبی ﷺ نے TED پر کہا (Quran 39:18)", "The Prophet ﷺ said on TED (Quran 39:18)", "ur", false), null);
  // English the line doesn't have, in a meaning in Urdu letters.
  assert.equal(P("اگر ان کا کسی Daniels خاتب جیسے مجھ سے اچھا رشتہ ہے", "he has a good relationship with a wise Khateeb like me, then still he will say", "ur", false), "strayScript");
  assert.equal(P("جمعہ کے خطبے (sermon) میں فون", "when you come to Friday sermons with phones", "ur", false), null);
  assert.equal(P("Daniels was here", "Daniels yahan tha", "en", false), null);
  assert.equal(P("وہ اسے کھیلtamashi کرتے ہوئے سنتے ہیں", "they listen to it while playing around", "ur", false), "strayScript");
  assert.equal(P("میرے بھائیو اور بہโนں", "Mere bhaiyon aur behnon", "ur", false), "strayScript");
  assert.equal(P("Oʻzbekcha gapiring", "Speak Uzbek", "uz", false), null);
  // Most of the line left out.
  const line = "from their Lord comes to them, they listen to it while playing around Even today, what happens?";
  assert.equal(P("آج بھی کیا ہوتا ہے؟", line, "ur", true), "tooShort");
  assert.equal(P("ان کے رب کی طرف سے جو بھی نصیحت ان کے پاس آتی ہے، وہ اسے کھیلتے ہوئے سنتے ہیں۔ آج بھی کیا ہوتا ہے؟", line, "ur", true), null);
  assert.equal(P("今天也一样，会发生什么？他们边玩边听。", line, "zh", false), null);
  const long = "aur woh log har jummah ko masjid mein ikatthe hote the aur khutbah sun kar phir apne ghar chale jaate";
  assert.equal(P("Congregations gathered weekly, listening attentively afterwards.", long, "en", false), "tooShort");
  assert.equal(P("And those people would gather in the mosque every Friday, listen to the sermon and then go home.", long, "en", false), null);
  assert.deepEqual(TextKit.pieces("make a mockery of it, and would not focus on it. The Quran says: \"Ma Rabbim min dhikrin any reminder"),
    ["make a mockery of it, and would not focus on it.", "The Quran says: \"Ma Rabbim min dhikrin any reminder"]);
  assert.deepEqual(TextKit.pieces(line), ["from their Lord comes to them,", "they listen to it while playing around Even today, what happens?"]);
  assert.deepEqual(TextKit.pieces("Yes. He said that we should go now. Okay."), ["Yes. He said that we should go now. Okay."]);
  assert.equal(P("He said नमस्ते to them", "उसने उनसे नमस्ते कहा", "en", false), null);
  assert.equal(P("He said 你好 to them", "Unse kaha salam", "en", false), "strayScript");
  assert.equal(P("Мен сени севаман", "I love you", "uz", false), null);
});

test("talk: a meaning that carries an earlier line's again", () => {
  // From a talk's captions: the line's meaning said line 0's again, in other words.
  const earlier = [
    { source: "Then what does the Quran say next Ulaika hadahumullah", meaning: "پھر قرآن کے اگلے کیا کہتے ہیں، اُلاِکَ ہَدَہُمُ اللہُ…" },
    { source: "the Quran says that such people receive guidance and they are the wise ones Now, what about",
      meaning: "اب یہ قرآن کیا فرماتا ہے کہ ایسے لوگ ہدایت یافتہ ہیں اور وہ سمجھدار ہیں۔ اب کفار کے بارے میں بتلائیے" },
  ];
  const source = "has guided and they are the wise ones So, MashaAllah, when you come to Friday";
  assert.equal(TextKit.repeatsEarlier("تو قرآن کے اگلے الفاظ ہیں، اُلاِکَ ہَدَہُمُ اللہُ… یہ وہ لوگ ہیں جنہیں اللہ نے ہدایت دی ہے اور یہی سمجھدار ہیں۔ تو", source, earlier), 0);
  assert.equal(TextKit.repeatsEarlier("جنہیں اللہ نے ہدایت دی ہے اور یہی عقل والے ہیں۔ تو ماشاءاللہ، جب آپ جمعہ کو آتے ہیں", source, earlier), null, "its own meaning only");
  assert.equal(TextKit.repeatsEarlier("پھر قرآن کے اگلے کیا کہتے ہیں، سنو", "Then what does the Quran say next, listen", earlier), null,
    "a line that says the earlier one's words again rightly means the same");
  assert.equal(TextKit.repeatsEarlier(
    "کچھ لوگ قالین کے ساتھ کھیلتے ہیں، یا اگر مسجد میں چٹائیاں ہوتی ہیں، تو وہ اس کے دھاگے کھینچتے ہیں",
    "phones, some play with the carpet, or if there are mats in the mosque, they",
    [{ source: "listen to it while playing around Even today, what happens? A lecture is going on",
       meaning: "آج بھی جو ہوتا ہے، کوئی تقریر ہو رہی ہوتی ہے، لوگ اپنے فون میں مشغول ہوتے ہیں" }]), null, "unrelated lines share little");
});

test("caption pieces cut for length don't end on words that leave them open", () => {
  assert.equal(TextKit.openEnd("they would ignore it, make a mockery of it and would not".split(" ")), 3);
  assert.equal(TextKit.openEnd("we should be very afraid, we".split(" ")), 1);
  assert.equal(TextKit.openEnd("that's what it is".split(" ")), 0);
  assert.equal(TextKit.openEnd("ہم مسجد گئے اور".split(" ")), 1);
  const out = TextKit.sentences([
    { time: 0, text: "some of them would ignore it make a mockery of it and would not" },
    { time: 4, text: "listen to it while playing around." },
  ], { maxWords: 12 });
  assert.deepEqual(out.map((s) => s.text), ["some of them would ignore it make a mockery of it", "and would not listen to it while playing around."]);
  assert.equal(TextKit.carryOver("and would not focus on it. The Quran says".split(" ")), 3);
  assert.equal(TextKit.carryOver("he went to see Dr. Ahmad yesterday".split(" ")), 0);
  assert.equal(TextKit.carryOver("he went to see Dr. Ahmad about".split(" ")), 1);
  assert.equal(TextKit.carryOver("and they are the wise ones.".split(" ")), 0);
});

test("LRC: times, offsets and the line playing", () => {
  const lines = LRC.parse("[ar:x]\n[offset:500]\n[00:01.00]one\n[00:05.50][00:20.00]two\n[00:10.00]three");
  assert.deepEqual(lines.map((l) => l.text), ["one", "two", "three", "two"]);
  assert.equal(lines[0].time, 0.5);
  assert.equal(LRC.indexAt(lines, 0.2), -1);
  assert.equal(LRC.indexAt(lines, 6), 1);
  assert.equal(LRC.indexAt(lines, 30), 3);
});

test("clips: 16 kHz mono WAV, silence dropped, lead-in carried", () => {
  const clips = [];
  const clipper = new AudioClips.Clipper({ seconds: 2, leadIn: 0.5, onClip: (c) => clips.push(c) });
  const tone = (n) => Int16Array.from({ length: n }, (_, i) => Math.round(20000 * Math.sin(i / 5)));
  for (let k = 0; k < 50; k++) clipper.push(tone(1600)); // 5 s of sound, a tenth of a second at a time
  assert.ok(clips.length >= 2);
  const view = new DataView(clips[0].wav.buffer);
  assert.equal(String.fromCharCode(...clips[0].wav.slice(0, 4)), "RIFF");
  assert.equal(view.getUint32(24, true), 16000);
  assert.equal(view.getUint16(22, true), 1);
  assert.equal(clips[0].leadIn, 0);
  assert.ok(Math.abs(clips[1].leadIn - 0.5) < 0.01, "the next clip starts with the end of the one before");
  assert.ok(clips.every((c) => c.seconds > 0.4 && c.seconds <= 2));
  for (let k = 0; k < 60; k++) clipper.push(new Int16Array(1600)); // the sound's last moments, then quiet
  const sent = clips.length;
  for (let k = 0; k < 60; k++) clipper.push(new Int16Array(1600));
  assert.equal(clips.length, sent, "silent clips aren't sent");
});

test("resampling 48 kHz to 16 kHz", () => {
  const r = new AudioClips.Resampler(48000);
  assert.equal(r.push(new Float32Array(4800).fill(0.5)).length, 1600);
});

test("plan: one new song a day for free", async () => {
  const day = 24 * 3600 * 1000;
  const t0 = new Date(2026, 11, 8, 10).getTime();
  await Plan.ensureTrial(t0);
  const st = await Plan.status(t0);
  assert.equal(st.kind, "free", "no trial without a subscription, as in the app");
  assert.equal(st.freeLeft, 1);
  assert.equal(st.trialOffer, 3, "a first subscription starts with 3 free days");
  assert.equal((await Plan.decide("song-a", t0)).allowed, true);
  await Plan.count("song-a", t0);
  assert.equal((await Plan.decide("song-a", t0)).replay, true, "the same song again is free");
  assert.equal((await Plan.decide("song-b", t0)).allowed, false, "a second new song isn't");
  assert.equal((await Plan.decide("song-b", t0 + day)).allowed, true, "the next day it is");
  await Plan.setPro({ status: "active", plan: "yearly", until: t0 + 365 * day });
  assert.equal((await Plan.decide("song-b", t0)).allowed, true);
});

test("plan: Pro from Stripe, as the server reports it", async () => {
  for (const k of Object.keys(store)) delete store[k];
  const day = 24 * 3600 * 1000;
  const now = Date.now();
  let reply = { pro: false, status: "none", trial: 3 };
  const asked = [];
  Plan.useServer(async (q) => { asked.push(q); return reply; });

  assert.equal((await Plan.status(now)).kind, "free");
  assert.equal(asked.length, 0, "no subscription and no checkout: no need to ask");

  // Back from checkout with the trial.
  await Plan.checkoutStarted(now);
  reply = { pro: true, status: "trialing", plan: "yearly", until: now + 3 * day, trialEnd: now + 3 * day, cancelAtPeriodEnd: false, key: "ABCD-EFGH-JKMN", trial: 0 };
  await Plan.refresh();
  assert.match(asked[0].install, /^[0-9a-f-]{36}$/, "asks about this install");
  let st = await Plan.status(now);
  assert.equal(st.kind, "trial");
  assert.equal(st.subscribed, true);
  assert.equal(st.trialDaysLeft, 3);
  assert.equal(st.key, "ABCD-EFGH-JKMN");
  assert.equal(st.trialOffer, 0);
  assert.equal(store.plan.checkoutAt, undefined, "done looking");
  assert.equal((await Plan.decide("x", now)).allowed, true);

  // The trial becomes the paid year.
  reply = { ...reply, status: "active", until: now + 368 * day, trialEnd: null };
  await Plan.refresh();
  st = await Plan.status(now + 4 * day);
  assert.equal(st.kind, "pro");
  assert.equal(st.renewsAt, now + 368 * day);

  // Offline: what it knew stays.
  reply = { error: "Couldn't reach the server.", offline: true };
  await Plan.refresh();
  assert.equal((await Plan.status(now + 4 * day)).kind, "pro");

  // Cancelled: Pro until the year ends, then (asking the server once it's over) free.
  reply = { pro: true, status: "active", plan: "yearly", until: now + 368 * day, cancelAtPeriodEnd: true, key: "ABCD-EFGH-JKMN", trial: 0 };
  await Plan.refresh();
  st = await Plan.status(now + 4 * day);
  assert.equal(st.endsAt, now + 368 * day);
  assert.equal(st.renewsAt, null);
  reply = { ...reply, pro: false, status: "canceled" };
  const before = asked.length;
  st = await Plan.status(now + 369 * day);
  assert.equal(asked.length, before + 1, "the paid period ran out, so it asked");
  assert.equal(st.kind, "free");
  await Plan.status(now + 370 * day);
  assert.equal(asked.length, before + 1, "and doesn't keep asking about a cancelled plan");

  // Past due past the grace days: free, even without an answer.
  await Plan.setPro({ status: "past_due", plan: "monthly", until: now - 4 * day });
  reply = { error: "offline" };
  assert.equal((await Plan.status(now)).kind, "free");
  Plan.useServer(null);
});

test("plan: listening to the sound has its own allowance", async () => {
  for (const k of Object.keys(store)) delete store[k];
  Object.assign(APP.pricing, { freeListenMinutesPerDay: 10, proListenHoursPerMonth: 20 });
  const day = 24 * 3600 * 1000;
  const t0 = new Date(2026, 11, 8, 10).getTime();

  // Free (Capiche): 10 minutes a day.
  let gate = await Plan.listen(6, t0);
  assert.equal(gate.allowed, true);
  assert.equal(gate.per, "day");
  assert.equal(gate.left, 594);
  for (let i = 0; i < 99; i++) await Plan.listen(6, t0 + i * 6000);
  gate = await Plan.listen(6, t0 + 700_000);
  assert.equal(gate.allowed, false, "past 10 minutes");
  assert.equal(gate.resetsAt, new Date(2026, 11, 9).getTime(), "until midnight");
  assert.equal((await Plan.status(t0 + 700_000)).listen.left, 0);
  assert.equal((await Plan.listen(6, t0 + day)).allowed, true, "the next day it's back");

  // Pro: 20 hours a month, whatever the day.
  await Plan.setPro({ status: "active", plan: "yearly", until: t0 + 365 * day });
  gate = await Plan.listen(6, t0 + day);
  assert.equal(gate.per, "month");
  assert.equal(gate.limit, 20 * 3600);
  store.plan.listen.monthTotal = 20 * 3600 - 3;
  assert.equal((await Plan.listen(6, t0 + day)).allowed, true, "the last seconds");
  gate = await Plan.listen(6, t0 + day);
  assert.equal(gate.allowed, false, "past 20 hours");
  assert.equal(gate.resetsAt, new Date(2027, 0, 1).getTime(), "until the 1st");
  assert.equal((await Plan.listen(6, new Date(2027, 0, 1, 9).getTime())).allowed, true, "a new month");

  // UnderSong's free tier has no minutes of its own (its one song a day is the limit).
  Object.assign(APP.pricing, { freeListenMinutesPerDay: 0 });
  await Plan.setPro(null);
  store.plan.listen = { day: new Date(2026, 11, 8).getTime(), today: 5000, month: "2026-12", monthTotal: 5000 };
  assert.equal((await Plan.listen(6, t0)).allowed, true);
  delete APP.pricing.freeListenMinutesPerDay;
  delete APP.pricing.proListenHoursPerMonth;
});
