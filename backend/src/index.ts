/**
 * Undersong translation API (Cloudflare Worker).
 *
 * POST /v1/translate  { song, source?, target, lines[], includePoetic?, includeNotes? }
 *   -> { lines: [{ index, meaning, transliteration?, poetic?, note? }] }
 *
 * Three engines:
 * - Cloudflare Workers AI (default, free daily allowance): an open model, no API key.
 * - Gemini (the GEMINI_API_KEY secret): used for translation and for hearing the singing
 *   when the key is set. While a model's free daily allowance is used up the next Gemini
 *   model is tried (GEMINI_FALLBACK_MODELS), and Workers AI only after all of them. A free
 *   key isn't used for listeners in the EEA, the UK or Switzerland (set GEMINI_PAID = "1"
 *   once the key's project has billing).
 * - Claude (set PROVIDER = "anthropic" and the ANTHROPIC_API_KEY secret).
 *
 * It never stores lyric text. With the optional TRANSLATIONS KV namespace it keeps the
 * translated lines, keyed by a hash of the request, so a song is translated once and
 * every later play (by anyone) is instant and costs nothing.
 */
import Anthropic from "@anthropic-ai/sdk";
import { handlePro, proRoute, type ProEnv } from "./pro";

export interface Env extends ProEnv {
  /** "workers-ai" (default) or "anthropic". */
  PROVIDER?: string;
  /** Workers AI model id; see https://developers.cloudflare.com/workers-ai/models/ */
  AI_MODEL?: string;
  AI?: Ai;
  ANTHROPIC_API_KEY?: string;
  CLAUDE_MODEL?: string;
  /** Shared secret the app sends as X-Undersong-Token, so the URL alone can't spend credits. */
  APP_TOKEN?: string;
  TRANSLATIONS?: KVNamespace;
  /** YouTube Data API v3 key (free, Google Cloud console), for mashup song lists. */
  YOUTUBE_API_KEY?: string;
  /** Google Cloud Vision API key, for reading captions in scripts the iPhone can't (POST /v1/ocr). */
  GOOGLE_VISION_KEY?: string;
  /** Cloud Vision calls allowed per UTC day (each costs about $0.0015 past the free 1,000 a month). */
  OCR_DAILY_LIMIT?: string;
  /** The language models' share of Workers AI neurons per UTC day (see `llmAllowed`). */
  LLM_DAILY_NEURONS?: string;
  /** Genius API client access token (free): its search matches lyrics text. */
  GENIUS_TOKEN?: string;
  /** Google Gemini API key (AI Studio): hears singing through music far better than Whisper,
   *  and translates Urdu, Hindi, Punjabi, Farsi and Arabic poetry well. */
  GEMINI_API_KEY?: string;
  /** Gemini model id (default below). */
  GEMINI_MODEL?: string;
  /** Used while the main model is over its quota (a free-tier key allows the newest model little). */
  GEMINI_FALLBACK_MODEL?: string;
  /** More models to try, in order, while the ones before are over their free quota
   *  (comma-separated; each model has its own daily allowance). Default below. */
  GEMINI_FALLBACK_MODELS?: string;
  /** "1" when the Gemini key's project has billing turned on. A free-tier key isn't used for
   *  listeners in the EEA, the UK or Switzerland (Google's terms allow only paid Gemini there),
   *  nor for clips of talk (people's own conversations), which Google may keep and review
   *  on the free tier. */
  GEMINI_PAID?: string;
  /** ElevenLabs API key (a secret): Scribe, its speech-to-text, hears talk far better than
   *  Whisper in the languages Whisper is weakest in (Urdu: 0.10 of words wrong, not 0.21). */
  ELEVENLABS_API_KEY?: string;
  /** Scribe model id (default below). */
  SCRIBE_MODEL?: string;
  /** The languages talk is heard in with Scribe, comma-separated two-letter codes, "auto"
   *  for a clip whose language isn't known yet, or "*" for all (the default). Whisper hears
   *  the rest. */
  SCRIBE_LANGUAGES?: string;
  /** Seconds of talk Scribe may hear per UTC day, so a stuck client can't run up the bill. */
  SCRIBE_DAILY_SECONDS?: string;
}

const DEFAULT_GEMINI_MODEL = "gemini-3.8-flash";
/** Each Gemini model has its own free daily allowance: while one is used up, the next is
 *  tried, so translations stay with Gemini (far better at Urdu, Hindi and Farsi poetry than
 *  the open model on Workers AI) for most of the day. A model this key can't use (404) is
 *  skipped for the day. */
const DEFAULT_GEMINI_FALLBACKS = "gemini-3.6-flash,gemini-3.5-flash,gemini-3.5-flash-lite,gemini-3.1-flash-lite";
/** Models over their quota, until when: skipped till then. A used-up daily allowance is
 *  shared with the Worker's other instances through KV (see `loadSharedQuota`); a per-minute
 *  limit, over in seconds, is only kept here. */
const geminiOverQuota = new Map<string, number>();

/** Google's terms allow only paid Gemini in apps used in the EEA, the UK and Switzerland. */
const PAID_GEMINI_ONLY = new Set([
  "AT", "BE", "BG", "HR", "CY", "CZ", "DK", "EE", "FI", "FR", "DE", "GR", "HU", "IE", "IT", "LV", "LT", "LU",
  "MT", "NL", "PL", "PT", "RO", "SK", "SI", "ES", "SE", "IS", "LI", "NO", "GB", "CH",
]);

/** Whether Gemini may answer this request: a key is set, and it's paid or the listener is
 *  somewhere Google's free tier is allowed (by the country Cloudflare sees the request from). */
function geminiFor(env: Env, request: Request): boolean {
  if (!env.GEMINI_API_KEY) return false;
  if (env.GEMINI_PAID === "1") return true;
  const country = String((request as { cf?: { country?: string } }).cf?.country ?? "").toUpperCase();
  return !PAID_GEMINI_ONLY.has(country);
}
/** Models that refused a thinking level: the one they take instead ("" for none). */
const geminiThinking = new Map<string, string>();

const DEFAULT_AI_MODEL = "@cf/meta/llama-3.3-70b-instruct-fp8-fast";
const CACHE_TTL = 60 * 60 * 24 * 90;
/** How long an answer from a fallback Gemini model is kept (see the cache write). */
const FALLBACK_CACHE_TTL = 60 * 60 * 24 * 3;

type Language = "ur" | "hi" | "pa" | "es" | "ar" | "fa" | "en" | "pt" | "tr" | "ko" | "fr" | "ru" | "uz" | "zh" | "ja" | "id";

const LANGUAGE_NAMES: Record<Language, string> = {
  ur: "Urdu", hi: "Hindi", pa: "Punjabi", es: "Spanish", ar: "Arabic", fa: "Farsi",
  en: "English", pt: "Portuguese", tr: "Turkish", ko: "Korean", fr: "French",
  ru: "Russian", uz: "Uzbek", zh: "Chinese", ja: "Japanese", id: "Indonesian",
};

interface TranslateRequest {
  song: { title: string; artist: string };
  source?: Language | null;
  target: Language;
  lines: string[];
  includePoetic?: boolean;
  includeNotes?: boolean;
  /** The lines just before these, for context only (live lines heard as the song plays). */
  context?: string[];
  /** The lines were written down from the singing (speech recognition over music), so a
   *  word here and there may be misheard. */
  heard?: boolean;
  /** The lines are speech written out live (a talk, a lecture, a sermon, a video), not
   *  song lyrics. */
  speech?: boolean;
}

const MAX_LINES = 150;
const MAX_LINE_CHARS = 300;

/** Captions of speech all in Latin letters (a talk's English captions, Urdu written in English
 *  letters): their "transliteration" would be the line again, which the apps don't show, and
 *  writing it out took about a third of the reply's time. */
function latinSpeech(req: TranslateRequest): boolean {
  return req.speech === true && req.lines.every((l) => !/[^\p{Script=Latin}\p{Script=Common}\p{Script=Inherited}]/u.test(l));
}

/** A reply schema without "transliteration" (see `latinSpeech`). */
// eslint-disable-next-line @typescript-eslint/no-explicit-any
function withoutTransliteration<T>(schema: T): T {
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  const copy = JSON.parse(JSON.stringify(schema)) as any;
  const items = copy.properties.lines.items;
  items.required = items.required.filter((k: string) => k !== "transliteration");
  delete items.properties.transliteration;
  return copy as T;
}

const OUTPUT_SCHEMA = {
  type: "object",
  additionalProperties: false,
  required: ["lines"],
  properties: {
    lines: {
      type: "array",
      items: {
        type: "object",
        additionalProperties: false,
        required: ["index", "meaning", "transliteration"],
        properties: {
          index: { type: "integer" },
          meaning: { type: "string" },
          transliteration: { type: "string" },
          poetic: { type: "string" },
          note: { type: "string" },
        },
      },
    },
  },
} as const;

/** Mirrors UndersongCore.TranslationPrompt so every client asks for the same thing. */
function systemPrompt(req: TranslateRequest): string {
  const from = req.source ? LANGUAGE_NAMES[req.source] : "the original language";
  const to = LANGUAGE_NAMES[req.target];
  if (req.speech) return speechPrompt(req, from, to);
  return [
    `You translate song lyrics from ${from} into ${to} for a karaoke app.`,
    "Song lyrics are full of poetry, slang, metaphor and double meanings. For each numbered line:",
    '- "meaning": a faithful, natural translation of what the line means (not word-for-word).',
    '- "transliteration": the original line in casual Latin letters as fans write it online ' +
      '(Urdu/Hindi: "dil", "mohabbat", "zindagi"; Farsi: "eshgh", "del"; Arabic: "habibi"). ' +
      "If the line is already in Latin letters, repeat it unchanged.",
    req.includePoetic ? '- "poetic": a looser version that keeps the feeling and could be sung.' : "",
    req.includeNotes
      ? '- "note": only when needed, one short sentence explaining an idiom, poetic reference ' +
        "(ghazal imagery, Sufi terms) or wordplay a literal translation would miss. Omit it otherwise."
      : "",
    req.heard
      ? "These lines were written down by speech recognition while the song played over loud music, " +
        "so some words may be misheard (a similar-sounding word, a split or merged word). Translate what the " +
        "singer most likely sang, using the song, the lines before and common lyrics in this language. " +
        'Give the corrected line in "transliteration". If a line is only noise or makes no sense at all, ' +
        'set "meaning" to an empty string rather than guessing.'
      : "",
    req.context?.length ? CONTEXT_RULE : "",
    inTarget(req.target),
    "Keep the same number of lines, in order, with the same index numbers. Never add lines.",
  ].filter(Boolean).join("\n");
}

/** The script each language's meaning is written in, where it isn't Latin letters. Asked a
 *  talk's English captions in Urdu, the open model answered most lines in Roman Urdu
 *  ("Humein dil mein Allah Ta'ala ka khauf…"), the way its transliteration examples are written. */
const TARGET_SCRIPT: Partial<Record<Language, string>> = {
  ur: "Urdu script (the Arabic letters Urdu is written in), never Roman Urdu",
  hi: "Devanagari, never Roman Hindi",
  pa: "Gurmukhi",
  ar: "Arabic script",
  fa: "Persian script",
  ru: "Cyrillic",
  ko: "Hangul",
  zh: "Chinese characters",
  ja: "Japanese script",
};

/** The listener can switch language mid-song: an open model, its guide's examples in English,
 *  answered Spanish requests in English. */
function inTarget(target: Language): string {
  const script = TARGET_SCRIPT[target];
  return `Write every "meaning" in ${LANGUAGE_NAMES[target]}, whatever language the lines, the examples or these instructions are in.` +
    (script ? ` Write it in ${script}: only "transliteration" is in Latin letters.` : "");
}

/** Live captions of speech: a talk, a lecture, a sermon, a video. Talks on Islam are a
 *  large share, and a wrong meaning there (an honorific read as a name, a sin turned into
 *  something else) is worse than none. */
function speechPrompt(req: TranslateRequest, from: string, to: string): string {
  return [
    `You translate live captions from ${from} into ${to}: speech (a talk, lecture, sermon, nasheed, recitation or video) ` +
      "written down by speech recognition as it was said. For each numbered line:",
    '- "meaning": a faithful, natural translation of everything that was said, every clause of it, leaving nothing out (not word-for-word).',
    latinSpeech(req)
      ? 'Leave out "transliteration": the lines are in Latin letters already.'
      : '- "transliteration": the line in casual Latin letters as people write it online (Roman Urdu: "us", "hua", "doodh", "jao"), ' +
        "with misheard words corrected and phrases of the deen in their usual spelling (alaihis salaam, sallallahu alaihi wasallam, " +
        "radiallahu anhu, Allah Ta'ala, InshaAllah). If the line is already in Latin letters, repeat it unchanged.",
    req.includeNotes
      ? '- "note": only when needed, one short sentence on a term or reference a listener would miss. Omit it otherwise.'
      : "",
    "Talks on Islam: keep Islamic terms and honorifics as the speaker uses them (Allah, the Prophet ﷺ, alayhis salam, " +
      "radiAllahu anhu, salah, Jannah), adding a short meaning in brackets only for a term a general listener wouldn't know. " +
      "A title or honorific (Nabi, alayhis salaam, Hazrat, Maulana, Sheikh) is never a person's name. " +
      "A Quranic verse or hadith quoted in Arabic: give its meaning as it is commonly translated. " +
      "A reference in brackets, such as (Quran 39:18), stands for an ayah shown on its own: keep it as it is, where it falls.",
    `Use ${to}'s own words for everyday things (days, places, family, prayer, work): never spell a word in ${to} letters ` +
      `when ${to} has a word for it, unless ${to} speakers say it that way too (phone, internet).` +
      (req.target === "ur" ? " In Urdu: Friday is جمعہ, mosque is مسجد, mats are چٹائیاں." : "") +
      ` Write correct, natural ${to} grammar.`,
    "Never add people, relationships or events the words don't state (who married whom, whose child it was, who did " +
      "what to whom). A line that starts mid-sentence: translate only what it says, and let the context lines tell you " +
      "who is being spoken of. About the Prophet ﷺ, his family and the Companions, be especially careful: when in doubt, " +
      "leave the meaning empty. Never make the Prophet ﷺ or a Companion the one who confesses, sins, is punished or is " +
      "questioned unless the words plainly say so: in Urdu, \"X ke saamne iqrar kiya\" means someone else confessed before X, " +
      "and a line that starts with the end of an honorific (\"...alaihi wasallam ne\") usually continues the previous line's sentence.",
    "Speech recognition mishears words (a similar-sounding word, a split or merged word, a half word at the clip's edges). " +
      "Translate what the speaker most likely said, using the lines before. If a line is only noise, or its meaning " +
      'can\'t be made out with confidence, set "meaning" to an empty string rather than guessing.',
    req.context?.length ? CONTEXT_RULE : "",
    inTarget(req.target),
    "Keep the same number of lines, in order, with the same index numbers. Never add lines.",
  ].filter(Boolean).join("\n");
}

function validate(body: unknown): TranslateRequest | string {
  if (!body || typeof body !== "object") return "Body must be JSON.";
  const b = body as Partial<TranslateRequest>;
  if (!b.target || !(b.target in LANGUAGE_NAMES)) return "Unknown target language.";
  if (b.source && !(b.source in LANGUAGE_NAMES)) return "Unknown source language.";
  if (!Array.isArray(b.lines) || b.lines.length === 0) return "lines must be a non-empty array.";
  if (b.lines.length > MAX_LINES) return `At most ${MAX_LINES} lines per request.`;
  if (b.lines.some((l) => typeof l !== "string" || l.length > MAX_LINE_CHARS)) return "Each line must be a short string.";
  return {
    song: { title: String(b.song?.title ?? "").slice(0, 200), artist: String(b.song?.artist ?? "").slice(0, 200) },
    source: b.source ?? null,
    target: b.target,
    lines: b.lines,
    includePoetic: !!b.includePoetic,
    includeNotes: b.includeNotes !== false,
    context: Array.isArray(b.context)
      ? b.context.filter((l): l is string => typeof l === "string" && l.trim().length > 0).slice(-6).map((l) => l.slice(0, MAX_LINE_CHARS))
      : undefined,
    heard: b.heard === true,
    speech: b.speech === true,
  };
}

const json = (data: unknown, status = 200) =>
  new Response(JSON.stringify(data), { status, headers: { "content-type": "application/json; charset=utf-8" } });

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url);
    if (url.pathname === "/health") return json({ ok: true });
    // Pro for the browser extensions (Stripe): see pro.ts. Stripe's webhook and the pages
    // Checkout returns to can't send the app token; the rest must.
    const pro = proRoute(url, request.method);
    if (pro) {
      if (!pro.open && env.APP_TOKEN && request.headers.get("X-Undersong-Token") !== env.APP_TOKEN) {
        return json({ error: "Unauthorized" }, 401);
      }
      return handlePro(request, url, env);
    }
    const isTranslate = url.pathname === "/v1/translate" && request.method === "POST";
    const isVideo = url.pathname === "/v1/video" && request.method === "GET";
    const isTranscribe = url.pathname === "/v1/transcribe" && request.method === "POST";
    const isIdentify = url.pathname === "/v1/identify" && request.method === "POST";
    const isMemory = url.pathname === "/v1/memory" && (request.method === "GET" || request.method === "POST");
    const isOCR = url.pathname === "/v1/ocr" && request.method === "POST";
    const isModels = url.pathname === "/v1/models" && request.method === "GET";
    const isFeedback = url.pathname === "/v1/feedback" && request.method === "POST";
    const isTestLog = url.pathname === "/v1/testlog" && (request.method === "GET" || request.method === "POST");
    const isSearch = url.pathname === "/v1/search" && request.method === "GET";
    const isVideoMap = url.pathname === "/v1/videomap" && (request.method === "GET" || request.method === "POST");
    if (!isVideoMap && !isSearch && !isTranslate && !isVideo && !isTranscribe && !isIdentify && !isMemory && !isOCR && !isModels && !isFeedback && !isTestLog) return json({ error: "Not found" }, 404);

    // TODO before launch: verify the caller with App Attest / DeviceCheck and rate-limit
    // per device (fair-use cap ~50 new songs a day), so the endpoint can't be abused.

    if (env.APP_TOKEN && request.headers.get("X-Undersong-Token") !== env.APP_TOKEN) {
      return json({ error: "Unauthorized" }, 401);
    }
    if (isVideo) return videoInfo(url, env);
    if (isSearch) return searchVideos(url, env);
    if (isVideoMap) return request.method === "POST" ? submitVideoMap(request, url, env) : videoMap(url, env);
    if (isTranscribe) return transcribe(request, url, env);
    if (isIdentify) return identifySong(request, env);
    if (isMemory) return memory(request, url, env);
    if (isOCR) return readCaptionImage(request, url, env);
    if (isModels) return geminiModels(env);
    if (isFeedback) return feedback(request, env);
    if (isTestLog) return testLog(request, url, env);

    const parsed = validate(await request.json().catch(() => null));
    if (typeof parsed === "string") return json({ error: parsed }, 400);

    const provider = env.PROVIDER === "anthropic" && env.ANTHROPIC_API_KEY ? "anthropic"
      : geminiFor(env, request) && env.PROVIDER !== "workers-ai-only" ? "gemini" : "workers-ai";
    const model = provider === "anthropic" ? env.CLAUDE_MODEL || "claude-opus-5-5"
      : provider === "gemini" ? env.GEMINI_MODEL || DEFAULT_GEMINI_MODEL : env.AI_MODEL || DEFAULT_AI_MODEL;
    const cacheKey = await hashKey(model, parsed);
    if (env.TRANSLATIONS) {
      const hit = await env.TRANSLATIONS.get(cacheKey);
      if (hit) return new Response(hit, { headers: { "content-type": "application/json; charset=utf-8", "x-undersong-cache": "hit" } });
    }

    let out: { lines: TranslatedLine[]; engine?: string; model?: string };
    let engine: string = provider;
    try {
      if (provider === "anthropic") {
        out = await translateWithClaude(env, model, parsed);
      } else if (provider === "gemini" && (out = await translateWithGemini(env, model, parsed).catch((e) => {
        console.error("gemini translate failed", String((e as Error)?.message ?? e).slice(0, 200));
        return { lines: [] as TranslatedLine[] };
      })).lines.length > 0) {
        // Gemini answered (the main model, or the next one with quota left).
      } else {
        engine = "workers-ai";
        const aiModel = env.AI_MODEL || DEFAULT_AI_MODEL;
        if (!env.AI) return json({ error: "Workers AI binding missing." }, 500);
        if (!(await llmAllowed(env))) {
          return json({ error: "Today's online translations are used up: translating on the phone instead." }, 429);
        }
        const run = await translateWithWorkersAI(env.AI, aiModel, parsed);
        out = { lines: run.lines };
        await recordNeurons(env, run.neurons);
      }
    } catch (err) {
      if (err instanceof HttpError) return json({ error: err.message }, err.status);
      if (err instanceof Anthropic.RateLimitError) return json({ error: "Busy, try again in a moment." }, 429);
      if (err instanceof Anthropic.APIError) return json({ error: "Translation service error." }, 502);
      if (err instanceof SyntaxError) return json({ error: "Bad translation reply." }, 502);
      const message = String((err as Error)?.message ?? err);
      // Workers AI reports a used-up daily allowance as error 4006.
      if (/4006|neuron|quota|limit/i.test(message)) return json({ error: "Today's free translations are used up. Try again tomorrow." }, 429);
      console.error("translate failed", message);
      return json({ error: "Translation service error." }, 502);
    }

    out.engine = engine;
    const body = JSON.stringify(out);
    // Only cache complete answers, so a partial reply gets another try next time.
    // A fallback engine's answer isn't kept under the main engine's key. Another Gemini
    // model's (the main one was over its quota) is kept for a few days only, so the song is
    // translated again by the main model once it has quota, and meanwhile costs none.
    if (env.TRANSLATIONS && engine === provider && out.lines.length >= parsed.lines.filter((l) => l.trim()).length) {
      const ttl = out.model && out.model !== model ? FALLBACK_CACHE_TTL : CACHE_TTL;
      await env.TRANSLATIONS.put(cacheKey, body, { expirationTtl: ttl });
    }
    return new Response(body, { headers: { "content-type": "application/json; charset=utf-8" } });
  },
};

interface TranslatedLine {
  index: number;
  meaning: string;
  transliteration?: string;
  poetic?: string;
  note?: string;
}

class HttpError extends Error {
  constructor(public status: number, message: string) { super(message); }
}

// MARK: - Daily Workers AI allowance

/**
 * Workers AI's free plan gives 10,000 neurons a day, shared by every model. Hearing the
 * singing (Whisper) matters most: without it a remix or mashup can't be lined up, while
 * translation falls back to Apple's on-device translation on the phone. So the language
 * models (translation, naming songs) stop once they have used their share of the day,
 * and the rest stays for Whisper. Their use is counted in KV per UTC day, only for those
 * calls (Whisper isn't counted, which keeps KV writes few).
 */
// On Workers Paid, neurons past the free 10,000 a day are billed ($0.011 per 1,000), so
// this is only a cost guard: 200,000 is about $2 a day at most.
const LLM_DAILY_NEURONS = 200_000;
/** Neurons per million tokens (input, output), from Workers AI's pricing. */
const NEURON_RATES: Record<string, [number, number]> = {
  "@cf/meta/llama-3.3-70b-instruct-fp8-fast": [26668, 204805],
  "@cf/meta/llama-4-scout-17b-16e-instruct": [24545, 77273],
  "@cf/mistralai/mistral-small-3.1-24b-instruct": [31876, 50488],
};

const budgetKey = () => "nb1:" + new Date().toISOString().slice(0, 10);

async function llmNeuronsUsed(env: Env): Promise<number> {
  if (!env.TRANSLATIONS) return 0;
  return Number((await env.TRANSLATIONS.get(budgetKey())) || 0);
}

async function llmAllowed(env: Env): Promise<boolean> {
  return (await llmNeuronsUsed(env)) < (Number(env.LLM_DAILY_NEURONS) || LLM_DAILY_NEURONS);
}

/** Neurons a language model call used: from its reported tokens, else about 4 characters a token. */
function neuronsFor(model: string, result: any, promptChars: number): number {
  const [inRate, outRate] = NEURON_RATES[model] || [30000, 200000];
  const usage = result?.usage;
  const raw = typeof result?.response === "string" ? result.response : JSON.stringify(result?.response ?? "");
  const input = typeof usage?.prompt_tokens === "number" ? usage.prompt_tokens : promptChars / 4;
  const output = typeof usage?.completion_tokens === "number" ? usage.completion_tokens : raw.length / 4;
  return (input * inRate + output * outRate) / 1_000_000;
}

async function recordNeurons(env: Env, neurons: number): Promise<void> {
  if (!env.TRANSLATIONS || !(neurons > 0)) return;
  const used = await llmNeuronsUsed(env);
  await env.TRANSLATIONS.put(budgetKey(), String(Math.round(used + neurons)), { expirationTtl: 60 * 60 * 48 });
}

async function hashKey(model: string, req: TranslateRequest): Promise<string> {
  const material = JSON.stringify([model, req.source, req.target, req.includePoetic, req.includeNotes, req.lines,
    ...(req.heard || req.context?.length ? [req.heard, req.context ?? []] : []), ...(req.speech ? ["speech", "s2"] : [])]);
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(material));
  // t2: answers into other languages than English kept before every prompt said to write
  // in the target language (some Spanish ones came back in English) aren't served again.
  // t3: nor ones into a language with its own script, kept before the prompt named it
  // (Urdu came back in Roman Urdu). s2 (in the material): nor speech translated before its
  // context lines were set apart and everyday words asked for in the target's own words.
  return (req.target === "en" ? "t1:" : TARGET_SCRIPT[req.target] ? "t3:" : "t2:") + [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

/** The lines said just before, set apart from the numbered ones: given as "context." lines
 *  among them, an open model translated them too, into the next line's meaning (a line's
 *  meaning came back with the line before's in it, in other words). */
const CONTEXT_RULE =
  'The lines under "Said just before" are only there to help you understand: never translate them, and never put ' +
  "their meaning into a numbered line's. Each numbered line's meaning is that line's words alone.";

function numbered(req: TranslateRequest, indices: number[]): string {
  const about = req.speech ? (req.song.title ? `Video: ${req.song.title}\n` : "") : `Song: ${req.song.title} by ${req.song.artist}\n`;
  const lines = indices.map((i) => `${i}. ${req.lines[i]}`).join("\n");
  if (!req.context?.length) return about + lines;
  return about + "Said just before (context only, not to translate):\n" + req.context.map((l) => `- ${l}`).join("\n") +
    "\n\nTranslate these lines:\n" + lines;
}

function clean(lines: TranslatedLine[], req: TranslateRequest): TranslatedLine[] {
  const seen = new Set<number>();
  return lines.filter((l) => {
    if (typeof l?.index !== "number" || l.index < 0 || l.index >= req.lines.length || seen.has(l.index)) return false;
    if (typeof l.meaning !== "string" || !l.meaning.trim()) return false;
    seen.add(l.index);
    return true;
  });
}

async function translateWithClaude(env: Env, model: string, req: TranslateRequest): Promise<{ lines: TranslatedLine[] }> {
  const client = new Anthropic({ apiKey: env.ANTHROPIC_API_KEY });
  const response = await client.beta.messages.create({
    model,
    max_tokens: 16000,
    // Users are waiting with the song playing: keep thinking light.
    output_config: { effort: "low", format: { type: "json_schema", schema: latinSpeech(req) ? withoutTransliteration(OUTPUT_SCHEMA) : OUTPUT_SCHEMA } },
    // If a line trips a safety classifier, let the API retry on a fallback model.
    betas: ["server-side-fallback-2026-07-01"],
    fallbacks: "default",
    system: systemPrompt(req),
    messages: [{ role: "user", content: numbered(req, req.lines.map((_, i) => i)) }],
  });
  if (response.stop_reason === "refusal") throw new HttpError(422, "This song couldn't be translated.");
  if (response.stop_reason === "max_tokens") throw new HttpError(413, "Song too long to translate in one go.");
  const text = response.content.flatMap((b) => (b.type === "text" ? [b.text] : [])).join("");
  const out = JSON.parse(text) as { lines: TranslatedLine[] };
  return { lines: clean(out.lines, req) };
}

// MARK: - Gemini

/** The models to try for `wanted`, in order: it, then the fallbacks. */
function geminiChain(env: Env, wanted: string): string[] {
  const listed = [env.GEMINI_FALLBACK_MODEL ?? "", ...(env.GEMINI_FALLBACK_MODELS ?? DEFAULT_GEMINI_FALLBACKS).split(",")]
    .map((m) => m.trim()).filter(Boolean);
  return [...new Set([wanted, ...listed])];
}

/** The next midnight in California, when Gemini's daily allowances start again. */
function nextPacificMidnight(now = Date.now()): number {
  const parts = new Intl.DateTimeFormat("en-US", {
    timeZone: "America/Los_Angeles", hourCycle: "h23", hour: "2-digit", minute: "2-digit", second: "2-digit",
  }).formatToParts(new Date(now));
  const get = (type: string) => Number(parts.find((p) => p.type === type)?.value ?? 0);
  const sinceMidnight = ((get("hour") % 24) * 3600 + get("minute") * 60 + get("second")) * 1000 + (now % 1000);
  return now - sinceMidnight + 86_400_000;
}

/** What a 429 says: a used-up daily allowance, or a per-minute limit and how long to wait.
 *  (Gemini's error lists the quota that was hit, like "GenerateRequestsPerDayPerProjectPerModel-FreeTier",
 *  and a retryDelay like "41s".) */
function quotaPause(body: unknown): { daily: boolean; retryMs: number } {
  const details: any[] = Array.isArray((body as any)?.error?.details) ? (body as any).error.details : [];
  const ids = details.flatMap((d) => (Array.isArray(d?.violations) ? d.violations.map((v: any) => String(v?.quotaId ?? "")) : []));
  const delay = details.find((d) => typeof d?.retryDelay === "string")?.retryDelay as string | undefined;
  const seconds = delay ? parseFloat(delay) : NaN;
  return { daily: ids.some((id) => /per ?day/i.test(id)), retryMs: Number.isFinite(seconds) ? Math.round(seconds * 1000) : 30_000 };
}

const SHARED_QUOTA_KEY = "gq1";
let sharedQuotaReadAt = 0;

/** The daily allowances other instances found used up (read at most once a minute). */
async function loadSharedQuota(env: Env): Promise<void> {
  if (!env.TRANSLATIONS || Date.now() - sharedQuotaReadAt < 60_000) return;
  sharedQuotaReadAt = Date.now();
  const raw = await env.TRANSLATIONS.get(SHARED_QUOTA_KEY).catch(() => null);
  if (!raw) return;
  try {
    for (const [model, until] of Object.entries(JSON.parse(raw) as Record<string, unknown>)) {
      if (typeof until === "number" && until > (geminiOverQuota.get(model) ?? 0)) geminiOverQuota.set(model, until);
    }
  } catch { /* a bad entry is let go */ }
}

/** Tells the other instances a model's daily allowance is used up (a few writes a day). */
async function shareDailyQuota(env: Env, model: string, until: number): Promise<void> {
  if (!env.TRANSLATIONS) return;
  const now = Date.now();
  let map: Record<string, number> = {};
  try { map = JSON.parse((await env.TRANSLATIONS.get(SHARED_QUOTA_KEY)) || "{}"); } catch { map = {}; }
  for (const key of Object.keys(map)) if (!(map[key] > now)) delete map[key];
  map[model] = until;
  const ttl = Math.max(60, Math.ceil((Math.max(...Object.values(map)) - now) / 1000));
  await env.TRANSLATIONS.put(SHARED_QUOTA_KEY, JSON.stringify(map), { expirationTtl: ttl }).catch(() => {});
}

/**
 * One generateContent call. Thinking is kept low (the song is playing); a model that
 * doesn't take that setting gets the call again without it.
 */
async function gemini(env: Env, wanted: string, system: string, parts: unknown[], schema: unknown, maxTokens: number,
                      timeoutMs: number, thinkingLevel = "low"): Promise<any> {
  return (await geminiAnswer(env, wanted, system, parts, schema, maxTokens, timeoutMs, thinkingLevel)).answer;
}

/**
 * `gemini`, with the model that answered: `wanted` when it has quota left, else the first
 * fallback that does. A per-minute limit with a short wait is waited out on the same model
 * (the better one) when there's time; a used-up day moves on to the next model.
 */
async function geminiAnswer(env: Env, wanted: string, system: string, parts: unknown[], schema: unknown, maxTokens: number,
                            timeoutMs: number, thinkingLevel = "low"): Promise<{ answer: any; model: string }> {
  const deadline = Date.now() + timeoutMs;
  const started = Date.now();
  await loadSharedQuota(env);
  const call = (model: string) => {
    // A model that refused the level asked for ("minimal" on gemini-3.8-flash) is asked with
    // the one it took from then on, without a wasted call each time.
    const level = geminiThinking.get(model) ?? thinkingLevel;
    // Default temperature: Gemini 3 models can loop (repeating a line until the answer is
    // cut off) when it's lowered.
    const generationConfig: Record<string, unknown> = {
      responseMimeType: "application/json", responseSchema: schema, maxOutputTokens: maxTokens,
    };
    if (level) generationConfig.thinkingConfig = { thinkingLevel: level };
    return fetch(`https://generativelanguage.googleapis.com/v1beta/models/${encodeURIComponent(model)}:generateContent`, {
      method: "POST",
      headers: { "content-type": "application/json", "x-goog-api-key": env.GEMINI_API_KEY!.trim() },
      body: JSON.stringify({ systemInstruction: { parts: [{ text: system }] }, contents: [{ role: "user", parts }], generationConfig }),
      // The song is playing: a slow answer is no use, Workers AI answers instead.
      signal: AbortSignal.timeout(Math.max(1000, deadline - Date.now())),
    });
  };
  let lastError: HttpError | null = null;
  for (const model of geminiChain(env, wanted)) {
    if ((geminiOverQuota.get(model) ?? 0) > Date.now()) continue;
    if (deadline - Date.now() < 1500) break;
    let r = await call(model);
    let pause = r.status === 429 ? quotaPause(await r.json().catch(() => null)) : null;
    // Over this minute's limit for a moment: the same model once more, when there's time.
    if (pause && !pause.daily && pause.retryMs <= 4000 && deadline - Date.now() > pause.retryMs + 3000) {
      await new Promise((done) => setTimeout(done, pause!.retryMs + 250));
      r = await call(model);
      pause = r.status === 429 ? quotaPause(await r.json().catch(() => null)) : null;
    }
    if (pause) {
      const until = pause.daily ? nextPacificMidnight() : Date.now() + Math.min(120_000, Math.max(5_000, pause.retryMs));
      geminiOverQuota.set(model, until);
      if (pause.daily) await shareDailyQuota(env, model, until);
      console.log(`gemini ${model} over its ${pause.daily ? "daily" : "per-minute"} quota: trying the next model`);
      lastError = new HttpError(429, `Gemini ${model} over quota`);
      continue;
    }
    // Retired for this key ("no longer available to new users") or unknown: for the day.
    if (r.status === 404) {
      geminiOverQuota.set(model, Date.now() + 24 * 3_600_000);
      console.log(`gemini ${model} not available to this key: trying the next model`);
      lastError = new HttpError(502, `Gemini ${model} not available`);
      continue;
    }
    // Busy for a moment: one more try while there's time, then the next model.
    if (r.status === 503 && deadline - Date.now() > 3000) {
      await new Promise((done) => setTimeout(done, 300));
      r = await call(model);
    }
    for (let tries = 0; r.status === 400 && tries < 2; tries++) {
      const why = await r.text();
      if (!/thinking/i.test(why)) throw new HttpError(502, `Gemini 400: ${why.slice(0, 160)}`);
      const level = geminiThinking.get(model) ?? thinkingLevel;
      geminiThinking.set(model, level === "minimal" ? "low" : "");
      r = await call(model);
    }
    if (r.status >= 500) {
      lastError = new HttpError(502, `Gemini ${model} ${r.status}`);
      continue;
    }
    if (!r.ok) throw new HttpError(r.status === 429 ? 429 : 502, `Gemini ${r.status}: ${(await r.text()).slice(0, 160)}`);
    const body = (await r.json()) as any;
    const candidate = body?.candidates?.[0];
    const text = (candidate?.content?.parts || []).map((p: any) => (typeof p?.text === "string" && !p.thought ? p.text : "")).join("");
    if (!text) throw new HttpError(502, `Gemini gave no answer (${candidate?.finishReason ?? body?.promptFeedback?.blockReason ?? "?"})`);
    // An answer cut off at the token limit is a model stuck repeating itself.
    if (candidate?.finishReason === "MAX_TOKENS") throw new HttpError(502, `Gemini answer cut off (${text.length} chars)`);
    console.log(`gemini ${model} answered in ${Date.now() - started} ms`);
    return { answer: JSON.parse(extractJSON(text)), model };
  }
  throw lastError ?? new HttpError(429, "Every Gemini model is over its quota");
}

/** GET /v1/models: the Gemini models this key can use (names only), to choose GEMINI_MODEL. */
async function geminiModels(env: Env): Promise<Response> {
  if (!env.GEMINI_API_KEY) return json({ error: "No Gemini key" }, 503);
  const r = await fetch("https://generativelanguage.googleapis.com/v1beta/models?pageSize=200", {
    headers: { "x-goog-api-key": env.GEMINI_API_KEY.trim() },
  });
  if (!r.ok) return json({ error: `Gemini ${r.status}` }, 502);
  const body = (await r.json()) as any;
  const models = (body?.models || [])
    .filter((m: any) => (m?.supportedGenerationMethods || []).includes("generateContent"))
    .map((m: any) => String(m.name || "").replace(/^models\//, ""));
  return json({ using: env.GEMINI_MODEL || DEFAULT_GEMINI_MODEL, models });
}

const GEMINI_TRANSLATION_SCHEMA = {
  type: "OBJECT",
  required: ["lines"],
  properties: {
    lines: {
      type: "ARRAY",
      items: {
        type: "OBJECT",
        required: ["index", "meaning", "transliteration"],
        properties: {
          index: { type: "INTEGER" },
          meaning: { type: "STRING" },
          transliteration: { type: "STRING" },
          poetic: { type: "STRING" },
          note: { type: "STRING" },
        },
      },
    },
  },
};

async function translateWithGemini(env: Env, model: string, req: TranslateRequest): Promise<{ lines: TranslatedLine[]; model: string }> {
  const indices = req.lines.map((_, i) => i).filter((i) => req.lines[i].trim());
  const { answer: out, model: answered } = await geminiAnswer(env, model, systemPrompt(req), [{ text: numbered(req, indices) }],
    latinSpeech(req) ? withoutTransliteration(GEMINI_TRANSLATION_SCHEMA) : GEMINI_TRANSLATION_SCHEMA, 8192,
    req.heard ? 10_000 : 25_000);
  return { lines: clean((out?.lines ?? []) as TranslatedLine[], req).sort((a, b) => a.index - b.index), model: answered };
}

const LANGUAGE_HINTS: Record<string, string> = {
  hi: "Hindi or Urdu (Hindustani), maybe with Punjabi or English mixed in. Write it in Devanagari",
  ur: "Urdu or Hindi (Hindustani). Write it in Devanagari",
  pa: "Punjabi. Write it in Gurmukhi",
  fa: "Farsi (Persian). Write it in Persian script",
  ar: "Arabic. Write it in Arabic script",
};

const GEMINI_HEARING_SCHEMA = {
  type: "OBJECT",
  required: ["lines"],
  properties: {
    language: { type: "STRING" },
    lines: {
      type: "ARRAY",
      items: {
        type: "OBJECT",
        required: ["text"],
        properties: { text: { type: "STRING" }, start: { type: "NUMBER" } },
      },
    },
  },
};

/** Writes down the sung words in a clip with Gemini, which follows a voice through a remix's beat. */
async function hearWithGemini(env: Env, audio: string, seconds: number, language: string, song: string,
                              vocabulary: string, before: string): Promise<{ text: string; language: string | null; segments: { t: string; s: number; e: number }[] }> {
  const hint = LANGUAGE_HINTS[language] ?? (language ? `language code "${language}"` : "");
  const system = [
    "You write down the lyrics being sung in a short clip of music, for live subtitles in a lyrics app.",
    "- Only the lead singing (and any rap). Ignore the beat, instruments, echoes and crowd noise.",
    "- Write exactly what is sung in the language it is sung in. Never translate. Never add words that aren't sung.",
    hint ? `- The song is probably in ${hint}; English words stay in English.` : "- Use each language's usual script.",
    "- One entry per sung line, each written once, with when it starts in seconds from the start of the clip.",
    "- A short clip holds only a few lines: never repeat a line unless it is really sung again.",
    "- The first and last words may be cut off by the clip's edges: leave out a half-heard word.",
    "- If nothing is sung (only music, humming or silence), return no lines.",
  ].join("\n");
  const user = [
    `This clip is ${seconds.toFixed(1)} s long.`,
    song ? `It is from: ${song}.` : "",
    vocabulary ? `Words this song uses (only write them if you hear them): ${vocabulary}` : "",
    before ? `The line sung just before this clip: ${before}` : "",
  ].filter(Boolean).join("\n");
  const model = env.GEMINI_MODEL || DEFAULT_GEMINI_MODEL;
  const out = await gemini(env, model, system, [{ text: user }, { inline_data: { mime_type: "audio/wav", data: audio } }], GEMINI_HEARING_SCHEMA,
    1024, 9_000, "minimal");
  const segments: { t: string; s: number; e: number }[] = [];
  for (const line of Array.isArray(out?.lines) ? out.lines : []) {
    const t = typeof line?.text === "string" ? line.text.trim() : "";
    if (!t || isWhisperHallucination(t)) continue;
    const s = typeof line.start === "number" && line.start >= 0 && line.start <= seconds ? line.start : NaN;
    // A line repeated back to back is the model looping, not singing.
    if (segments.length && segments[segments.length - 1].t === t) continue;
    segments.push({ t, s, e: NaN });
  }
  // Times are optional: spread lines without them over the clip, in order.
  segments.forEach((seg, i) => {
    if (Number.isNaN(seg.s)) seg.s = (seconds * i) / segments.length;
  });
  // Each line lasts until the next one starts.
  segments.forEach((seg, i) => {
    const next = segments[i + 1]?.s;
    seg.e = next !== undefined && next > seg.s ? next : seconds;
  });
  return { text: segments.map((x) => x.t).join(" "), language: typeof out?.language === "string" ? out.language : language || null, segments };
}

/** Extra guidance for open models, which need more steering than Claude on song poetry. */
const OPEN_MODEL_GUIDE = [
  "Guidance for South Asian (Hindi, Urdu, Punjabi) lyrics, which are often written in Roman letters:",
  "- Read romanised words by sound: 'naa'/'na' = not, 'ho' = be/is, 'kal' = tomorrow (or yesterday), " +
    "'dil' = heart, 'jaan' = beloved/life, 'sanam' = beloved, 'yaar' = friend/love, 'khuda'/'rab' = God, " +
    "'ishq'/'pyaar'/'mohabbat' = love, 'zindagi' = life, 'saans' = breath, 'aankhein' = eyes, 'raat' = night.",
  "- Translate the idea, not each word. Example: 'Kal ho naa ho' = 'Tomorrow may never come'. " +
    "'Main hoon na' = 'I am here for you'. 'Tujhe dekha to ye jaana sanam' = 'When I saw you, my love, I understood'.",
  "- Keep it natural and warm, as a fan would say it in the target language (the examples above are in English " +
    "only to show the idea). Do not explain, do not add quotation marks.",
  "- A line that is only a sound ('oh', 'aa', 'la la') stays as it is.",
  'Reply with JSON only: {"lines":[{"index":0,"meaning":"...","transliteration":"..."}]}',
].join("\n");

/** Open models, translating live captions of speech. */
const OPEN_SPEECH_GUIDE = [
  "- Translate the idea, not each word, in plain natural English (or the target language) as a listener would say it.",
  "- Urdu and Hindi speech: 'farmaya' = said (respectfully, of the Prophet ﷺ or a scholar), 'Huzoor' in a talk on the deen " +
    "usually means the Prophet ﷺ, 'Allah Ta'ala' = Allah, 'sawab' = reward, 'gunah' = sin.",
  "- Do not explain, do not add quotation marks.",
  'Reply with JSON only: {"lines":[{"index":0,"meaning":"...","transliteration":"..."}]}',
].join("\n");

const OPEN_LATIN_SPEECH_GUIDE = OPEN_SPEECH_GUIDE.replace(',"transliteration":"..."', "");

const AI_SCHEMA = {
  type: "object",
  required: ["lines"],
  properties: {
    lines: {
      type: "array",
      items: {
        type: "object",
        required: ["index", "meaning"],
        properties: {
          index: { type: "integer" },
          meaning: { type: "string" },
          transliteration: { type: "string" },
          note: { type: "string" },
        },
      },
    },
  },
};

async function translateWithWorkersAI(ai: Ai, model: string, req: TranslateRequest): Promise<{ lines: TranslatedLine[]; neurons: number }> {
  // Open models stay accurate on shorter batches, and the batches run in parallel.
  const indices = req.lines.map((_, i) => i).filter((i) => req.lines[i].trim());
  const batches: number[][] = [];
  for (let i = 0; i < indices.length; i += 16) batches.push(indices.slice(i, i + 16));

  const system = systemPrompt(req) + "\n" + (req.speech ? (latinSpeech(req) ? OPEN_LATIN_SPEECH_GUIDE : OPEN_SPEECH_GUIDE) : OPEN_MODEL_GUIDE);
  let neurons = 0;
  const runBatch = async (batch: number[]): Promise<TranslatedLine[]> => {
    const user = numbered(req, batch);
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    const result = (await (ai as any).run(model, {
      messages: [
        { role: "system", content: system },
        { role: "user", content: user },
      ],
      response_format: { type: "json_schema", json_schema: latinSpeech(req) ? withoutTransliteration(AI_SCHEMA) : AI_SCHEMA },
      max_tokens: 2048,
      temperature: 0.2,
    })) as { response?: unknown };
    neurons += neuronsFor(model, result, system.length + user.length);
    const raw = result?.response;
    const parsed = typeof raw === "string" ? JSON.parse(extractJSON(raw)) : raw;
    const lines = (parsed as { lines?: TranslatedLine[] })?.lines ?? [];
    return lines.filter((l) => batch.includes(l.index));
  };

  const settled = await Promise.allSettled(batches.map(runBatch));
  const lines = settled.flatMap((r) => (r.status === "fulfilled" ? r.value : []));
  if (lines.length === 0) {
    const failure = settled.find((r) => r.status === "rejected") as PromiseRejectedResult | undefined;
    if (failure) throw failure.reason;
  }
  return { lines: clean(lines, req).sort((a, b) => a.index - b.index), neurons };
}

/** Some models wrap JSON in prose or code fences. */
function extractJSON(text: string): string {
  const start = text.indexOf("{");
  const end = text.lastIndexOf("}");
  return start >= 0 && end > start ? text.slice(start, end + 1) : text;
}

// MARK: - Mashup song lists (YouTube Data API v3)

const VIDEO_CACHE_TTL = 60 * 60 * 24 * 30;

/**
 * GET /v1/search?q=<words>  or  ?id=<videoId>
 * Videos to play in the app's own YouTube player: id, title, channel, length and a
 * thumbnail, from the official YouTube Data API. A search costs 100 of the day's 10,000
 * quota units, so answers are cached for a day; a pasted link (?id=) costs 1.
 */
async function searchVideos(url: URL, env: Env): Promise<Response> {
  if (!env.YOUTUBE_API_KEY) return json({ error: "YouTube lookups aren't configured" }, 503);
  const q = (url.searchParams.get("q") || "").trim().replace(/\s+/g, " ").slice(0, 120);
  const byId = (url.searchParams.get("id") || "").trim();
  if (byId && !/^[A-Za-z0-9_-]{11}$/.test(byId)) return json({ error: "Bad video id" }, 400);
  if (!byId && q.length < 2) return json({ error: "Give q or id" }, 400);
  const cacheKey = byId ? "ys1:id:" + byId : "ys1:q:" + q.toLowerCase();
  if (env.TRANSLATIONS) {
    const hit = await env.TRANSLATIONS.get(cacheKey);
    if (hit) return new Response(hit, { headers: { "content-type": "application/json; charset=utf-8", "x-undersong-cache": "hit" } });
  }
  const api = async (path: string, params: Record<string, string>) => {
    const u = new URL("https://www.googleapis.com/youtube/v3/" + path);
    for (const [k, v] of Object.entries(params)) u.searchParams.set(k, v);
    u.searchParams.set("key", env.YOUTUBE_API_KEY!);
    const r = await fetch(u.toString());
    if (!r.ok) throw new HttpError(r.status === 403 ? 429 : 502, `YouTube API ${r.status}`);
    return (await r.json()) as any;
  };
  try {
    let ids = byId ? [byId] : [];
    if (!byId) {
      const found = await api("search", { part: "id", type: "video", videoEmbeddable: "true", maxResults: "10", q });
      ids = (found.items || []).map((i: any) => i.id?.videoId).filter(Boolean);
    }
    if (ids.length === 0) return json({ videos: [] });
    const details = await api("videos", { part: "snippet,contentDetails,status", id: ids.join(",") });
    const videos = (details.items || [])
      // Only videos the uploader lets other apps play, and not ones made for kids
      // (YouTube's rules for embedded players).
      .filter((v: any) => v.status?.embeddable !== false && v.status?.madeForKids !== true)
      .map((v: any) => ({
        id: v.id as string,
        title: (v.snippet?.title || "") as string,
        channel: (v.snippet?.channelTitle || "") as string,
        duration: isoSeconds(v.contentDetails?.duration || ""),
        thumbnail: (v.snippet?.thumbnails?.medium?.url || v.snippet?.thumbnails?.default?.url || "") as string,
      }));
    const body = JSON.stringify({ videos });
    if (env.TRANSLATIONS) await env.TRANSLATIONS.put(cacheKey, body, { expirationTtl: 60 * 60 * 24 });
    return new Response(body, { headers: { "content-type": "application/json; charset=utf-8" } });
  } catch (e) {
    const status = e instanceof HttpError ? e.status : 502;
    return json({ error: e instanceof Error ? e.message : "YouTube search failed" }, status);
  }
}

/**
 * GET /v1/video?q=<title>  or  ?id=<videoId>
 * Returns the video's title and description (where uploaders list a mashup's songs with
 * timestamps; YouTube's chapters come from those same timestamps). Uses the official API:
 * search.list (100 quota units) only when no id is given, then videos.list (1 unit).
 * Results are cached in KV, so popular mashups cost nothing after the first lookup.
 */
async function videoInfo(url: URL, env: Env): Promise<Response> {
  if (!env.YOUTUBE_API_KEY) return json({ error: "YouTube lookups aren't configured" }, 503);
  let id = (url.searchParams.get("id") || "").trim();
  const q = (url.searchParams.get("q") || "").trim().slice(0, 200);
  if (id && !/^[A-Za-z0-9_-]{11}$/.test(id)) return json({ error: "Bad video id" }, 400);
  if (!id && q.length < 3) return json({ error: "Give q or id" }, 400);

  const searchKey = "yq1:" + q.toLowerCase();
  if (!id && env.TRANSLATIONS) id = (await env.TRANSLATIONS.get(searchKey)) || "";

  const api = async (path: string, params: Record<string, string>) => {
    const u = new URL("https://www.googleapis.com/youtube/v3/" + path);
    for (const [k, v] of Object.entries(params)) u.searchParams.set(k, v);
    u.searchParams.set("key", env.YOUTUBE_API_KEY!);
    const r = await fetch(u.toString());
    if (!r.ok) throw new HttpError(r.status === 403 ? 429 : 502, `YouTube API ${r.status}`);
    return (await r.json()) as any;
  };

  try {
    let candidates: string[] = id ? [id] : [];
    if (!id) {
      const found = await api("search", { part: "id", type: "video", maxResults: "3", q });
      candidates = (found.items || []).map((i: any) => i.id?.videoId).filter(Boolean);
      if (candidates.length === 0) return json({ error: "No video found" }, 404);
    }
    // fresh=1: the phone wants the description as YouTube has it (to read lyrics an
    // uploader pasted there), which the cached copy leaves out.
    const fresh = url.searchParams.get("fresh") === "1";
    const cached = env.TRANSLATIONS && candidates.length === 1 && !fresh ? await env.TRANSLATIONS.get("yv5:" + candidates[0]) : null;
    if (cached) return json(JSON.parse(cached));

    const details = await api("videos", { part: "snippet,contentDetails", id: candidates.join(",") });
    const videos = (details.items || []).map((v: any) => ({
      id: v.id as string,
      title: (v.snippet?.title || "") as string,
      description: (v.snippet?.description || "") as string,
      duration: isoSeconds(v.contentDetails?.duration || ""),
      // The uploader added captions (YouTube's own automatic ones don't count here).
      captions: v.contentDetails?.caption === "true",
    }));
    // Prefer the first result whose description has at least two timestamps.
    const timed = (d: string) => (d.match(/\b\d{1,2}:\d{2}\b/g) || []).length >= 2;
    let best = videos.find((v: any) => timed(v.description)) || videos[0];
    if (!best) return json({ error: "No video found" }, 404);
    // Many mashups list their songs in a pinned or top comment instead (1 unit).
    if (!timed(best.description)) {
      try {
        // The comment listing the most times is the song list ("Song: (0:22 - 1:05), (6:44 - 7:06)").
        const threads = await api("commentThreads", { part: "snippet", videoId: best.id, order: "relevance", maxResults: "20", textFormat: "plainText" });
        const stamps = (d: string) => (d.match(/\b\d{1,2}:\d{2}\b/g) || []).length;
        const listed = (threads.items || [])
          .map((t: any) => (t.snippet?.topLevelComment?.snippet?.textDisplay || "") as string)
          .filter((text: string) => timed(text))
          .sort((a: string, b: string) => stamps(b) - stamps(a))[0];
        console.log(`video ${best.id}: ${(threads.items || []).length} comments checked, ${listed ? stamps(listed) + " times in the best" : "none with a song list"}`);
        if (listed) best = { ...best, description: best.description + "\n\n" + listed };
      } catch (e) {
        // Comments turned off: the description is all there is.
        console.log(`video ${best.id}: comments unavailable (${e instanceof Error ? e.message : e})`);
      }
    }
    if (env.TRANSLATIONS) {
      // Undersong never keeps lyric text: the cached copy has any lyrics in the
      // description taken out (song lists and credits stay), and says so.
      const kept = withoutLyrics(best.description);
      const stored = { ...best, description: kept.text, lyricsOmitted: kept.removed || undefined };
      await env.TRANSLATIONS.put("yv5:" + best.id, JSON.stringify(stored), { expirationTtl: VIDEO_CACHE_TTL });
      if (q) await env.TRANSLATIONS.put(searchKey, best.id, { expirationTtl: VIDEO_CACHE_TTL });
    }
    return json(best);
  } catch (e) {
    const status = e instanceof HttpError ? e.status : 502;
    return json({ error: e instanceof Error ? e.message : "YouTube lookup failed" }, status);
  }
}

/**
 * A description without its lyrics: runs of eight or more short lines with no links,
 * hashtags, credits ("Singer: …") or timestamps are taken out. The same idea as the
 * app's DescriptionLyrics, kept loose: removing a little too much only costs a lookup.
 */
export function withoutLyrics(description: string): { text: string; removed: boolean } {
  const lines = description.replace(/\r/g, "").split("\n");
  const lyricLike = (raw: string) => {
    const line = raw.trim();
    if (line.length < 3 || line.length > 90) return false;
    if (/https?:\/\/|www\.|#|@|©|℗/i.test(line)) return false;
    if (/\b\d{1,2}:\d{2}\b/.test(line)) return false;
    if (/^[\p{L} .\/&']{2,28}\s*[:：\-–—|]\s*\S/u.test(line)) return false;
    const letters = (line.match(/\p{L}/gu) || []).length;
    return letters >= 3 && letters / line.length > 0.6;
  };
  const drop = new Set<number>();
  let start = -1, sung = 0, blanks = 0;
  const close = (end: number) => {
    if (start >= 0 && sung >= 8) for (let i = start; i < end; i++) drop.add(i);
    start = -1; sung = 0; blanks = 0;
  };
  lines.forEach((line, i) => {
    if (!line.trim()) {
      blanks++;
      if (blanks >= 3) close(i);
      return;
    }
    if (lyricLike(line)) {
      if (start < 0) start = i;
      sung++; blanks = 0;
    } else close(i);
  });
  close(lines.length);
  if (drop.size === 0) return { text: description, removed: false };
  return { text: lines.filter((_, i) => !drop.has(i)).join("\n"), removed: true };
}

function isoSeconds(iso: string): number {
  const m = iso.match(/PT(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?/);
  return m ? Number(m[1] || 0) * 3600 + Number(m[2] || 0) * 60 + Number(m[3] || 0) : 0;
}

// MARK: - Talk (ElevenLabs Scribe)

const DEFAULT_SCRIBE_MODEL = "scribe_v3";
/** Measured on whole sentences, Scribe got more words right than Whisper in every language
 *  tried: ur 0.10 of words wrong (Whisper 0.21), hi 0.05 (0.21), pa 0.04 (0.53), fa 0.09
 *  (0.39), ar 0.06 (0.12), es 0.02 (0.04), en 0.03 (0.07), tr 0.05, in about a second. */
const DEFAULT_SCRIBE_LANGUAGES = "*";
const DEFAULT_SCRIBE_DAILY_SECONDS = 7200;
/** Scribe names languages in three letters; the app knows them by two. */
const SCRIBE_LANGUAGE_CODES: Record<string, string> = {
  urd: "ur", hin: "hi", pan: "pa", fas: "fa", pes: "fa", per: "fa", ara: "ar", arb: "ar", eng: "en", spa: "es",
  tur: "tr", por: "pt", kor: "ko", fra: "fr", fre: "fr", rus: "ru", uzb: "uz", uzn: "uz", cmn: "zh", zho: "zh",
  chi: "zh", jpn: "ja", ind: "id",
};

function scribeHears(env: Env, language: string): boolean {
  const wanted = (env.SCRIBE_LANGUAGES ?? DEFAULT_SCRIBE_LANGUAGES).split(",").map((x) => x.trim().toLowerCase());
  return wanted.includes("*") || wanted.includes(language || "auto");
}

/** Seconds Scribe heard today: kept in KV a couple of minutes of talk at a time (KV takes a
 *  limited number of writes a day), and read from it at most once a minute. */
let scribeUnsaved = 0;
let scribeKnown: { day: string; used: number; at: number } | null = null;

async function scribeSecondsUsed(env: Env, day: string): Promise<number> {
  if (scribeKnown?.day === day && Date.now() - scribeKnown.at < 60_000) return scribeKnown.used + scribeUnsaved;
  const stored = env.TRANSLATIONS ? Number((await env.TRANSLATIONS.get("scribe1:" + day)) || 0)
    : scribeKnown?.day === day ? scribeKnown.used : 0;
  scribeKnown = { day, used: stored, at: Date.now() };
  return stored + scribeUnsaved;
}

async function recordScribeSeconds(env: Env, day: string, seconds: number): Promise<void> {
  scribeUnsaved += seconds;
  if (scribeUnsaved < 120) return;
  const add = scribeUnsaved;
  scribeUnsaved = 0;
  const stored = env.TRANSLATIONS ? Number((await env.TRANSLATIONS.get("scribe1:" + day)) || 0)
    : scribeKnown?.day === day ? scribeKnown.used : 0;
  if (env.TRANSLATIONS) await env.TRANSLATIONS.put("scribe1:" + day, String(Math.round(stored + add)), { expirationTtl: 60 * 60 * 48 });
  scribeKnown = { day, used: stored + add, at: Date.now() };
}

/** More of the text's letters are Devanagari than Arabic-script ones. */
function writtenInDevanagari(text: string): boolean {
  let devanagari = 0, arabic = 0;
  for (const c of text) {
    const u = c.codePointAt(0)!;
    if (u >= 0x0900 && u <= 0x097f) devanagari++;
    else if ((u >= 0x0600 && u <= 0x06ff) || (u >= 0x0750 && u <= 0x077f)) arabic++;
  }
  return devanagari > arabic;
}

const URDU_LETTERS_SCHEMA = {
  type: "OBJECT",
  required: ["words"],
  properties: { words: { type: "ARRAY", items: { type: "STRING" } } },
};

/** Hindustani heard as Urdu but written in Devanagari, word for word in Urdu letters with
 *  Urdu's own spelling (text only: a second or so). Nil unless every word comes back, in
 *  Urdu letters, in the same order. */
async function urduLetters(env: Env, words: string[]): Promise<string[] | null> {
  const system = [
    "You rewrite Urdu that was written in Devanagari into Urdu script, word for word, for live captions.",
    "- Use standard Urdu spelling: Arabic and Persian words as Urdu writes them (ع ح ق ص ض ط ظ ث ذ ژ), ے ی ہ ھ ں as Urdu uses them.",
    "- Never translate, add, drop, merge or split words. Answer with exactly as many words as given, in the same order.",
    "- A word already in another script (an English word in Latin letters) stays as it is.",
  ].join("\n");
  const out = await gemini(env, env.GEMINI_MODEL || DEFAULT_GEMINI_MODEL, system, [{ text: JSON.stringify(words) }],
    URDU_LETTERS_SCHEMA, 1024, 3500, "minimal");
  const result: string[] = Array.isArray(out?.words) ? out.words.map((w: unknown) => String(w ?? "").trim()) : [];
  return result.length === words.length && result.every((w) => w && !writtenInDevanagari(w)) ? result : null;
}

/** Writes down what's said in a clip with Scribe, each word with its time in the clip. */
async function hearWithScribe(env: Env, bytes: Uint8Array<ArrayBuffer>, language: string, context = 0): Promise<{
  text: string; language: string | null; languageProbability: number | null;
  words: { w: string; s: number; e: number }[]; segments: { t: string; s: number; e: number }[];
}> {
  const form = new FormData();
  form.append("model_id", env.SCRIBE_MODEL || DEFAULT_SCRIBE_MODEL);
  form.append("file", new Blob([bytes], { type: "audio/wav" }), "clip.wav");
  if (language) form.append("language_code", language);
  form.append("tag_audio_events", "false");
  // A slow answer is let go: Whisper hears the clip instead, while it's still news.
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 8_000);
  let r: Response;
  try {
    r = await fetch("https://api.elevenlabs.io/v1/speech-to-text", {
      method: "POST",
      headers: { "xi-api-key": env.ELEVENLABS_API_KEY!.trim() },
      body: form,
      signal: controller.signal,
    });
  } finally {
    clearTimeout(timer);
  }
  if (!r.ok) throw new Error(`Scribe HTTP ${r.status}: ${(await r.text()).slice(0, 200)}`);
  const out: any = await r.json();
  let entries: any[] = Array.isArray(out?.words) ? out.words : [];
  // The clip began with the end of the one before, for context: what was said in that
  // lead-in was shown with it already.
  let text = String(out?.text || "").trim();
  if (context > 0) {
    const first = entries.findIndex((w) => (!w?.type || w.type === "word") && typeof w?.start === "number" && w.start >= context - 0.1);
    entries = first < 0 ? [] : entries.slice(first);
    text = entries.map((w) => (typeof w?.text === "string" ? w.text : "")).join("").trim();
  }
  const words: { w: string; s: number; e: number }[] = [];
  for (const w of entries) {
    if (w?.type && w.type !== "word") continue;
    const t = typeof w?.text === "string" ? w.text.trim() : "";
    if (!t || typeof w.start !== "number") continue;
    words.push({ w: t, s: w.start, e: typeof w.end === "number" ? w.end : w.start });
  }
  if (isWhisperHallucination(text)) {
    text = "";
    words.length = 0;
  }
  const code = typeof out?.language_code === "string" ? out.language_code.toLowerCase() : "";
  const heard = SCRIBE_LANGUAGE_CODES[code] ?? (code.length === 2 ? code : language || null);
  const probability = out?.language_probability;
  const segments = text && words.length ? [{ t: text, s: words[0].s, e: words[words.length - 1].e }] : [];
  return { text, language: heard, languageProbability: typeof probability === "number" ? probability : null, words, segments };
}

// MARK: - Sung words (Whisper on Workers AI)

const WHISPER_MODEL = "@cf/openai/whisper-large-v3-turbo";
const MAX_CLIP_BYTES = 600_000; // ~15 s of 16 kHz mono 16-bit WAV

/**
 * POST /v1/transcribe?language=hi   body: a short WAV clip (audio/wav)
 * Returns { text, language } for the singing in the clip. Only used when the listener
 * turned on "Recognise singing online"; the audio is transcribed and never stored.
 */
async function transcribe(request: Request, url: URL, env: Env): Promise<Response> {
  if (!env.AI) return json({ error: "Workers AI isn't bound" }, 503);
  const bytes = new Uint8Array(await request.arrayBuffer());
  if (bytes.length < 1000) return json({ error: "Clip too short" }, 400);
  if (bytes.length > MAX_CLIP_BYTES) return json({ error: "Clip too long" }, 413);
  const language = (url.searchParams.get("language") || "").slice(0, 5);
  // Talk clips can start with the last seconds of the clip before, so the words at the cut
  // are heard in context: the words said in that lead-in are left out of the answer.
  const context = Math.min(5, Math.max(0, Number(url.searchParams.get("context")) || 0));
  const talk = url.searchParams.get("kind") === "talk";
  // Gemini for this listener (not on a free key in the EEA, the UK or Switzerland). Its free
  // tier may keep what it's sent to improve Google's products, so clips of talk (people's own
  // conversations) only go to a paid key; a song's singing, and text, may go to either.
  const geminiOK = geminiFor(env, request);
  const geminiHearsThis = geminiOK && (!talk || env.GEMINI_PAID === "1");
  // Why Scribe didn't answer a talk clip, for the app's log.
  let scribeSkipped: string | undefined;
  // Talk (captions) in a language Scribe hears better, while today's allowance lasts.
  if (env.ELEVENLABS_API_KEY && url.searchParams.get("kind") === "talk" && url.searchParams.get("engine") !== "whisper"
      && scribeHears(env, language)) {
    const day = new Date().toISOString().slice(0, 10);
    const allowed = Number(env.SCRIBE_DAILY_SECONDS) || DEFAULT_SCRIBE_DAILY_SECONDS;
    if ((await scribeSecondsUsed(env, day)) < allowed) {
      try {
        const heard = await hearWithScribe(env, bytes, language, context);
        await recordScribeSeconds(env, day, Math.max(0, (bytes.length - 44) / 32000));
        // Scribe writes a short clip of Urdu in Devanagari now and then, though asked for
        // Urdu. Its words are still the best heard: written again in Urdu letters, word for
        // word (Whisper, hearing those clips instead, got a fifth of Urdu's words wrong where
        // Scribe got a tenth). Whisper hears the clip only when that fails.
        if ((language === "ur" || heard.language === "ur") && writtenInDevanagari(heard.text)) {
          const urdu = geminiOK && heard.words.length
            ? await urduLetters(env, heard.words.map((w) => w.w)).catch((e) => {
                console.error("urdu letters failed", e instanceof Error ? e.message.slice(0, 200) : e);
                return null;
              })
            : null;
          if (urdu) {
            const words = heard.words.map((w, i) => ({ ...w, w: urdu[i] }));
            const text = urdu.join(" ");
            const segments = heard.segments.length ? [{ ...heard.segments[0], t: text }] : [];
            return json({ ...heard, text, words, segments, language: "ur", dropped: 0, engine: "scribe", rewritten: "urdu-letters" });
          }
          console.log("scribe wrote Urdu in Devanagari: Whisper hears this clip");
          scribeSkipped = "devanagari";
        } else {
          return json({ ...heard, dropped: 0, engine: "scribe" });
        }
      } catch (e) {
        console.error("scribe hearing failed", e instanceof Error ? e.message.slice(0, 200) : e);
        scribeSkipped = e instanceof Error && /abort/i.test(e.name + e.message) ? "slow" : "error";
      }
    } else {
      scribeSkipped = "daily-allowance";
    }
  }
  let binary = "";
  for (let i = 0; i < bytes.length; i += 0x8000) binary += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
  // Gemini first when it's set up: it follows a voice through a heavy beat, where Whisper
  // hears single words or makes things up. Whisper is the fallback.
  // (Not for a clip with a lead-in: Gemini gives no word times to leave it out by.)
  if (geminiHearsThis && url.searchParams.get("engine") !== "whisper" && context === 0) {
    try {
      const seconds = Math.max(0, (bytes.length - 44) / 32000);
      const heard = await hearWithGemini(env, btoa(binary), seconds, language,
        (url.searchParams.get("song") || "").slice(0, 200).trim(),
        (url.searchParams.get("prompt") || "").slice(0, 400).trim(),
        (url.searchParams.get("before") || "").slice(0, 300).trim());
      return json({ ...heard, words: [], dropped: 0, engine: "gemini", ...(scribeSkipped ? { scribeSkipped } : {}) });
    } catch (e) {
      console.error("gemini hearing failed", e instanceof Error ? e.message.slice(0, 200) : e);
    }
  }
  try {
    // No vad_filter: its voice detector is made for speech, and over a remix's beat it cut the
    // singing down to single words. Made-up phrases are filtered below instead.
    const input: Record<string, unknown> = { audio: btoa(binary), task: "transcribe" };
    if (/^[a-z]{2}$/.test(language)) input.language = language;
    // The words the song is expected to have (when the app already knows it): through a remix's
    // beat, Whisper hears faint singing far better when it knows the vocabulary.
    // Talk: what was said just before, as Whisper's own long-form transcription does (it
    // conditions each window on the text before it). Names, terms and the language's spelling
    // carry over from line to line instead of being guessed afresh in every short clip.
    const said = talk ? (url.searchParams.get("before") || "").slice(-200).trim() : "";
    const prompt = (url.searchParams.get("prompt") || "").slice(0, 400).trim() || said;
    if (prompt) input.initial_prompt = prompt;
    const out = (await env.AI.run(WHISPER_MODEL as any, input as any)) as any;
    // When each word (or at least each phrase) was sung, in seconds into the clip: the app
    // lines the lyrics up with these, so they matter for sync.
    const words: { w: string; s: number; e: number }[] = [];
    const segments: { t: string; s: number; e: number }[] = [];
    let dropped = 0;
    for (const seg of Array.isArray(out?.segments) ? out.segments : []) {
      // Whisper makes up video sign-offs over music, echo or silence ("ご視聴ありがとうございました",
      // "Thanks for watching"): they aren't singing, and they name the wrong song.
      if (typeof seg?.text === "string" && (isWhisperHallucination(seg.text) ||
          (typeof seg.no_speech_prob === "number" && seg.no_speech_prob > 0.6 && (seg.avg_logprob ?? 0) < -0.7))) {
        dropped++;
        continue;
      }
      if (typeof seg?.start === "number" && typeof seg?.text === "string" && seg.text.trim()) {
        segments.push({ t: seg.text.trim(), s: seg.start, e: typeof seg.end === "number" ? seg.end : seg.start });
      }
      for (const w of Array.isArray(seg?.words) ? seg.words : []) {
        if (typeof w?.word === "string" && w.word.trim() && typeof w.start === "number") {
          words.push({ w: w.word.trim(), s: w.start, e: typeof w.end === "number" ? w.end : w.start });
        }
      }
    }
    // When segments were dropped, the text is what's left of them.
    let text = String(out?.text || "").trim();
    if (dropped) text = segments.map((x) => x.t).join(" ");
    else if (isWhisperHallucination(text)) text = "";
    const probability = out?.transcription_info?.language_probability;
    let kept = { text, words, segments };
    if (context > 0) kept = afterLeadIn(text, words, segments, context);
    // Over silence or noise, Whisper can say the line before back: that wasn't said in this
    // clip. (Checked after the lead-in is left out, where the line before really is heard.)
    if (said && echoesPrompt(kept.text, said)) {
      kept = { text: "", words: [], segments: [] };
      dropped++;
    }
    return json({ ...kept, language: out?.transcription_info?.language || language || null,
      languageProbability: typeof probability === "number" ? probability : null, dropped, engine: "whisper",
      ...(scribeSkipped ? { scribeSkipped } : {}) });
  } catch (e) {
    const message = e instanceof Error ? e.message : "Transcription failed";
    return json({ error: message }, /4006|quota|neurons/i.test(message) ? 429 : 502);
  }
}

/** Whisper's answer without the words said in a talk clip's lead-in (the end of the clip
 *  before, sent again for context): by word times, else by segment times. */
function afterLeadIn(text: string, words: { w: string; s: number; e: number }[], segments: { t: string; s: number; e: number }[],
                     context: number): { text: string; words: { w: string; s: number; e: number }[]; segments: { t: string; s: number; e: number }[] } {
  const joiner = /[\u3040-\u30ff\u3400-\u9fff]/.test(text) ? "" : " ";
  if (words.length) {
    const kept = words.filter((w) => w.s >= context - 0.1);
    const t = kept.map((w) => w.w).join(joiner).trim();
    return { text: t, words: kept, segments: t ? [{ t, s: kept[0].s, e: kept[kept.length - 1].e }] : [] };
  }
  const kept = segments.filter((x) => x.s >= context - 0.3);
  return { text: kept.map((x) => x.t).join(joiner).trim(), words: [], segments: kept };
}

/** Whether Whisper's answer is the line it was given, said back: all of it (or all but a word
 *  at its ends, for a longer answer) a run of that line's words in their order. */
function echoesPrompt(text: string, prompt: string): boolean {
  const norm = (x: string) => x.toLowerCase().replace(/[\p{P}\p{S}]/gu, " ").split(/\s+/).filter(Boolean);
  const heard = norm(text);
  if (heard.length < 3) return false;
  const given = ` ${norm(prompt).join(" ")} `;
  // A short answer must be all the line's; a longer one may drift a word at an end.
  const least = heard.length <= 5 ? heard.length : Math.ceil(heard.length * 0.8);
  for (let n = heard.length; n >= least; n--) {
    for (let i = 0; i + n <= heard.length; i++) {
      if (given.includes(` ${heard.slice(i, i + n).join(" ")} `)) return true;
    }
  }
  return false;
}

/** Phrases Whisper invents on music without words: YouTube sign-offs, subtitle credits. */
const WHISPER_HALLUCINATIONS = [
  /ご視聴ありがとうございました/, /ご覧いただきありがとうございます/, /チャンネル登録/, /お疲れ様でした/,
  /thank(s| you) (so much )?for watching/i, /please (like and )?subscribe/i, /subscribe to (my|the|our) channel/i,
  /subtitles? (by|from)/i, /amara\.org/i, /transcri(bed|ption) by/i, /字幕/, /請不吝點贊/, /订阅/, /訂閱/,
  /спасибо за просмотр/i, /продолжение следует/i, /редактор субтитров/i, /субтитры/i,
  /sous-titr/i, /untertitel/i, /cc by-sa/i, /www\.\w+\.(com|org)/i,
  /देखने के लिए धन्यवाद/, /सब्सक्राइब/, /ਸਬਸਕ੍ਰਾਈਬ/, /سبسکرائب/,
];

function isWhisperHallucination(text: string): boolean {
  const t = text.trim();
  return t.length > 0 && WHISPER_HALLUCINATIONS.some((r) => r.test(t));
}

// MARK: - Reading captions (Google Cloud Vision)

const MAX_CAPTION_IMAGE_BYTES = 400_000;

/**
 * POST /v1/ocr?hints=hi,ur   body: a JPEG of the caption strip of the video (image/jpeg)
 * Returns { lines } read from it. The iPhone's own text reader can't read Devanagari,
 * Urdu or Gurmukhi captions; Google's can. Only the caption strip is sent, only while a
 * video's captions are on screen and the phone couldn't read them, and it isn't kept.
 */
async function readCaptionImage(request: Request, url: URL, env: Env): Promise<Response> {
  if (!env.GOOGLE_VISION_KEY && !env.AI) return json({ error: "Caption reading isn't configured" }, 503);
  const bytes = new Uint8Array(await request.arrayBuffer());
  if (bytes.length < 500) return json({ error: "Image too small" }, 400);
  if (bytes.length > MAX_CAPTION_IMAGE_BYTES) return json({ error: "Image too large" }, 413);
  // A daily cap, so a stuck client can't run up the bill.
  const limit = Number(env.OCR_DAILY_LIMIT) || 1000;
  const countKey = "ocr1:" + new Date().toISOString().slice(0, 10);
  const used = env.TRANSLATIONS ? Number((await env.TRANSLATIONS.get(countKey)) || 0) : 0;
  if (used >= limit) return json({ error: "Today's caption reading is used up" }, 429);
  const hints = (url.searchParams.get("hints") || "hi,ur,pa,en").split(",").map((h) => h.trim()).filter((h) => /^[a-z]{2}$/.test(h)).slice(0, 5);
  let binary = "";
  for (let i = 0; i < bytes.length; i += 0x8000) binary += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
  const image = btoa(binary);
  // ?engine=ai skips Google (for testing the fallback).
  if (!env.GOOGLE_VISION_KEY || url.searchParams.get("engine") === "ai") return readCaptionWithWorkersAI(image, hints, env, used + 1, null);
  // A pasted key can carry a stray space or newline; Google then refuses it.
  const key = env.GOOGLE_VISION_KEY.trim();
  const r = await fetch("https://vision.googleapis.com/v1/images:annotate?key=" + encodeURIComponent(key), {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({
      requests: [{ image: { content: image }, features: [{ type: "TEXT_DETECTION" }], imageContext: { languageHints: hints } }],
    }),
  });
  if (env.TRANSLATIONS) await env.TRANSLATIONS.put(countKey, String(used + 1), { expirationTtl: 60 * 60 * 48 });
  if (!r.ok) {
    // Google's own reason ("API not enabled", "billing required"…), never the key.
    const err = ((await r.json().catch(() => null)) as any)?.error;
    const mask = (v: unknown) => String(v ?? "").replaceAll(env.GOOGLE_VISION_KEY!, "…").slice(0, 300);
    const reason = mask(err?.message);
    // Google's machine reason (SERVICE_DISABLED, BILLING_DISABLED, API_KEY_SERVICE_BLOCKED…) and the
    // project the key belongs to, so a wrong key or an unlinked billing account can be told apart.
    const details = (Array.isArray(err?.details) ? err.details : [])
      .filter((d: any) => d?.reason || d?.metadata)
      .map((d: any) => ({ reason: mask(d.reason), service: mask(d.metadata?.service), project: mask(d.metadata?.consumer ?? d.metadata?.containerInfo) }));
    console.log(`ocr: Cloud Vision ${r.status}: ${reason} ${JSON.stringify(details)}`);
    // The key's shape only (never the key): Google keys are 39 characters starting "AIza".
    const keyShape = { length: key.length, google: /^AIza[0-9A-Za-z_-]{35}$/.test(key), trimmed: key !== env.GOOGLE_VISION_KEY };
    const google = { error: `Cloud Vision ${r.status}`, status: mask(err?.status), reason, details, keyShape };
    // Google refused: read it with Workers AI's vision model instead, so captions still work.
    if (env.AI) return readCaptionWithWorkersAI(image, hints, env, used + 1, google);
    return json(google, r.status === 429 ? 429 : 502);
  }
  const data = (await r.json()) as any;
  const text = String(data?.responses?.[0]?.fullTextAnnotation?.text || "");
  const lines = text.split("\n").map((l) => l.trim()).filter((l) => l.length >= 2).slice(0, 6);
  return json({ lines, used: used + 1, engine: "google" });
}

const CAPTION_VISION_MODEL = "@cf/meta/llama-4-scout-17b-16e-instruct";

const SCRIPT_NAMES: Record<string, string> = {
  hi: "Hindi (Devanagari)", ur: "Urdu (Perso-Arabic)", pa: "Punjabi (Gurmukhi)", bn: "Bengali", ta: "Tamil", te: "Telugu",
  ru: "Russian (Cyrillic)", zh: "Chinese", ja: "Japanese", ar: "Arabic", ko: "Korean",
};

/**
 * Reads the caption strip with Workers AI's vision model: the fallback when Google's text
 * reader isn't available. It's told to copy only what's in the picture, never to complete
 * or recall lyrics, and its lines are capped so a made-up verse can't come back.
 */
async function readCaptionWithWorkersAI(image: string, hints: string[], env: Env, used: number, google: unknown): Promise<Response> {
  if (!env.AI) return json({ error: "Workers AI isn't bound", google }, 502);
  if (!(await llmAllowed(env))) return json({ error: "Today's caption reading is used up", google }, 429);
  const scripts = hints.map((h) => SCRIPT_NAMES[h]).filter(Boolean).join(", ");
  const prompt =
    "This picture is the caption strip of a music video. Copy the caption text exactly as written, " +
    "in its original script" + (scripts ? ` (likely ${scripts}, or English)` : "") + ", one caption line per output line. " +
    "Copy only characters you can see. Don't translate, transliterate, correct, complete or add anything. " +
    "If there's no readable caption, reply with nothing at all.";
  let result: any;
  try {
    result = await env.AI.run(CAPTION_VISION_MODEL as any, {
      messages: [{ role: "user", content: [
        { type: "text", text: prompt },
        { type: "image_url", image_url: { url: "data:image/jpeg;base64," + image } },
      ] }],
      max_tokens: 160,
      temperature: 0,
    } as any);
  } catch (e) {
    console.log(`ocr: Workers AI failed: ${String(e).slice(0, 200)}`);
    return json({ error: "Workers AI couldn't read it", google }, 502);
  }
  // An image is roughly 1,600 prompt tokens if the model doesn't report usage.
  await recordNeurons(env, neuronsFor(CAPTION_VISION_MODEL, result, 6400 + prompt.length));
  const text = typeof result?.response === "string" ? result.response : "";
  const lines = text.split("\n")
    .map((l: string) => l.replace(/^[-*•\d.)\s"“]+|["”]+$/g, "").trim())
    .filter((l: string) => l.length >= 2 && l.length <= 90 && !/^(there is|there's|no (readable )?caption|the (caption|image|text))/i.test(l))
    .slice(0, 3);
  return json({ lines, used, engine: "workers-ai", ...(google ? { google } : {}) });
}

// MARK: - Naming a song from sung words

const IDENTIFY_SCHEMA = {
  type: "object",
  properties: {
    songs: {
      type: "array",
      items: {
        type: "object",
        properties: { title: { type: "string" }, artist: { type: "string" }, film: { type: "string" } },
        required: ["title"],
      },
    },
  },
  required: ["songs"],
};

/**
 * POST /v1/identify  { text, language }
 * Lyrics databases can't search by a song's words, so ask the model which songs have
 * these lines. It may guess wrong: the app checks every suggestion against the real
 * lyrics before showing anything.
 */
async function identifySong(request: Request, env: Env): Promise<Response> {
  if (!env.AI) return json({ error: "Workers AI isn't bound" }, 503);
  const body = (await request.json().catch(() => null)) as { text?: unknown; language?: unknown } | null;
  const text = typeof body?.text === "string" ? body.text.trim().slice(0, 600) : "";
  if (text.split(/\s+/).length < 4) return json({ error: "Need a few sung words" }, 400);
  const language = typeof body?.language === "string" ? body.language.slice(0, 20) : "";
  const cacheKey = "id3:" + text.toLowerCase().replace(/\s+/g, " ");
  if (env.TRANSLATIONS) {
    const hit = await env.TRANSLATIONS.get(cacheKey);
    if (hit) return json(JSON.parse(hit));
  }
  try {
    // Three free models in parallel: each knows songs the others miss. Plus Genius search.
    // Past the language models' share of the day, Genius alone (it costs no neurons).
    const useModels = await llmAllowed(env);
    const spent = { neurons: 0 };
    const ask = (model: string, source: string) =>
      useModels ? askModel(model, text, language, env, source, true, spent) : Promise.resolve([] as Suggestion[]);
    const [first, second, third, fromGenius] = await Promise.all([
      ask(env.AI_MODEL || DEFAULT_AI_MODEL, "ai"),
      ask(SECOND_IDENTIFY_MODEL, "ai2"),
      ask(THIRD_IDENTIFY_MODEL, "ai3"),
      geniusSearch(text, env),
    ]);
    if (!useModels) console.log("identify: the language models' share of today's neurons is used: Genius only");
    await recordNeurons(env, spent.neurons);
    const seen = new Set<string>();
    const tops = [first, second, third].map((l) => l.slice(0, 1)).flat();
    const songs = [...tops, ...first, ...second, ...third, ...fromGenius].filter((s) => {
      const k = s.title.toLowerCase().replace(/[^a-z0-9]/g, "");
      return k && !seen.has(k) && (seen.add(k), true);
    }).slice(0, 8);
    const out = { songs };
    if (env.TRANSLATIONS && songs.length) await env.TRANSLATIONS.put(cacheKey, JSON.stringify(out), { expirationTtl: CACHE_TTL });
    return json(out);
  } catch (e) {
    const message = e instanceof Error ? e.message : "Identify failed";
    return json({ error: message }, /4006|quota|neurons/i.test(message) ? 429 : 502);
  }
}

const SECOND_IDENTIFY_MODEL = "@cf/meta/llama-4-scout-17b-16e-instruct";
const THIRD_IDENTIFY_MODEL = "@cf/mistralai/mistral-small-3.1-24b-instruct";

type Suggestion = { title: string; artist: string; film: string; source: string };

/** Gives up on a slow model after `ms`, so one model can't hold up the answer. */
function withTimeout<T>(p: Promise<T>, ms: number, what: string): Promise<T> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  const timeout = new Promise<T>((_, reject) => { timer = setTimeout(() => reject(new Error(`${what} timed out`)), ms); });
  p.catch(() => {}); // a late failure after the timeout isn't anyone's error
  return Promise.race([p, timeout]).finally(() => clearTimeout(timer));
}

async function askModel(model: string, text: string, language: string, env: Env, source: string, structured = true,
                        spent: { neurons: number } = { neurons: 0 }): Promise<Suggestion[]> {
  try {
    const result = (await withTimeout(env.AI!.run(model as any, {
      messages: [
        {
          role: "system",
          content:
            "You identify songs from a few lines of their lyrics, as heard by speech recognition (so words may be misheard or spelled loosely). " +
            "Reply with up to 3 real songs whose lyrics most likely contain these lines, best guess first: the song's usual short title (as it is commonly written in English letters, without the film or singers in it), the main singers, and the film or album. " +
            "Often a phrase from the lines is itself the song's title or its hook. Give your best guesses even when unsure: every guess is checked against the real lyrics, so a wrong guess costs nothing, but an empty list loses the song. " +
            "Leave the list empty only when the text isn't song lyrics at all." +
            (structured ? "" : ' Reply with JSON only: {"songs":[{"title":"…","artist":"…","film":"…"}]}'),
        },
        { role: "user", content: `Language: ${language || "unknown"}\nHeard lines: ${text}` },
      ],
      ...(structured ? { response_format: { type: "json_schema", json_schema: IDENTIFY_SCHEMA } } : {}),
      max_tokens: 300,
      temperature: 0,
    } as any), structured ? 9000 : 6000, model)) as { response?: unknown };
    spent.neurons += neuronsFor(model, result, 900 + text.length);
    const raw = result?.response;
    const parsed = typeof raw === "string" ? JSON.parse(extractJSON(raw)) : raw;
    const list = (parsed as { songs?: unknown[] })?.songs;
    if (!Array.isArray(list)) throw new Error(`no song list in ${String(typeof raw === "string" ? raw : JSON.stringify(raw)).slice(0, 120)}`);
    if (structured && list.length === 0) console.log(`identify: ${model} returned no songs`);
    return list
      .filter((s: any) => s && typeof s.title === "string" && s.title.trim())
      .slice(0, 3)
      .map((s: any) => ({
        title: shortTitle(String(s.title)),
        artist: String(s.artist || "").trim(),
        film: String(s.film || "").trim(),
        source,
      }))
      .filter((s: Suggestion) => s.title.length >= 2 && s.title.length <= 60);
  } catch (e) {
    console.log(`identify: ${model}${structured ? "" : " (plain)"} failed: ${e instanceof Error ? e.message : e}`);
    // Some models reject or ignore the JSON schema: ask once more for plain JSON.
    const timedOut = e instanceof Error && /timed out/.test(e.message);
    return structured && !timedOut ? askModel(model, text, language, env, source, false, spent) : [];
  }
}

/** "Koi Ladki Hai (from Dil To Pagal Hai)" → "Koi Ladki Hai". */
function shortTitle(title: string): string {
  return title.replace(/\s*[(\[].*$/, "").replace(/\s+-\s+.*$/, "").trim() || title.trim();
}

async function geniusSearch(text: string, env: Env): Promise<Suggestion[]> {
  if (!env.GENIUS_TOKEN) return [];
  try {
    const u = new URL("https://api.genius.com/search");
    u.searchParams.set("q", text.split(/\s+/).slice(0, 12).join(" "));
    const r = await fetch(u.toString(), { headers: { Authorization: `Bearer ${env.GENIUS_TOKEN}` } });
    if (!r.ok) return [];
    const data = (await r.json()) as any;
    const out: Suggestion[] = [];
    for (const h of data?.response?.hits || []) {
      if (h?.type !== "song" || !h?.result?.title) continue;
      let title = String(h.result.title);
      let artist = String(h.result.primary_artist?.name || "");
      // Genius's own transliteration pages: "Udit Narayan - Koi Ladki Hai (Romanized)".
      if (/^genius\b/i.test(artist)) {
        if (!/romani[sz]ed/i.test(title)) continue; // translations etc.
        const m = title.match(/^(.+?)\s+[-–]\s+(.+)$/);
        if (!m) continue;
        artist = m[1].trim();
        title = m[2];
      }
      title = title.replace(/\s*\((?:romani[sz]ed|english translation)\)\s*/gi, " ").trim();
      // Only Latin or Indic/Arabic script: Japanese, Korean etc. pages are noise here.
      if (/[^\p{Script=Latin}\p{Script=Devanagari}\p{Script=Gurmukhi}\p{Script=Arabic}\p{N}\p{P}\p{Zs}\p{S}\p{M}]/u.test(title + artist)) continue;
      out.push({ title, artist, film: "", source: "genius" });
      if (out.length >= 3) break;
    }
    return out;
  } catch {
    return [];
  }
}

// MARK: Video timing maps

/**
 * GET /v1/videomap?id=<YouTube video id>
 *   -> { recordID, title, artist, rate, cues: [[videoSeconds, lyricSeconds], ...] } or 404
 *
 * Where a video (a remix, a slowed upload, a mashup part) is in its song's LRCLIB lyrics,
 * worked out once and kept for everyone: cue times in the video against line times in that
 * LRCLIB record (-1: the video's own beat, nothing from the lyrics sung). Only numbers and
 * the record's id, never lyric text. Maps are checked before they're stored (written with
 * wrangler from the test Mac for now), so this endpoint only reads.
 */
async function videoMap(url: URL, env: Env): Promise<Response> {
  if (!env.TRANSLATIONS) return json({ error: "Map store not set up." }, 503);
  const id = url.searchParams.get("id") ?? "";
  if (!/^[A-Za-z0-9_-]{11}$/.test(id)) return json({ error: "id must be a YouTube video id." }, 400);
  const map = await env.TRANSLATIONS.get("vm1:" + id, "json");
  if (!map) return json({ error: "No map for this video." }, 404);
  return json(map);
}

interface VideoMapBody { recordID: number; title: string; artist: string; rate: number; cues: [number, number][] }

function validVideoMap(b: any): VideoMapBody | string {
  if (!b || typeof b !== "object") return "Expected a JSON object.";
  const num = (v: unknown, lo: number, hi: number) => typeof v === "number" && Number.isFinite(v) && v >= lo && v <= hi;
  if (!(Number.isInteger(b.recordID) && b.recordID > 0)) return "Bad recordID.";
  if (typeof b.title !== "string" || !b.title.trim() || b.title.length > 300) return "Bad title.";
  if (typeof b.artist !== "string" || b.artist.length > 300) return "Bad artist.";
  if (!num(b.rate, 0.6, 1.5)) return "Bad rate.";
  if (!Array.isArray(b.cues) || b.cues.length < 3 || b.cues.length > 400) return "Expected 3 to 400 cues.";
  for (const c of b.cues) {
    if (!Array.isArray(c) || c.length !== 2 || !num(c[0], 0, 36000) || !(c[1] === -1 || num(c[1], 0, 7200))) return "Bad cue.";
  }
  const cues = [...b.cues].sort((x: number[], y: number[]) => x[0] - y[0]) as [number, number][];
  return { recordID: b.recordID, title: b.title.trim(), artist: b.artist.trim(), rate: b.rate, cues };
}

/** Where `map` puts the lyrics at `video` seconds (null in a beat or before the first cue). */
function mapLyricTime(map: VideoMapBody, video: number): number | null {
  let cue: [number, number] | undefined;
  for (const c of map.cues) { if (c[0] <= video) cue = c; else break; }
  if (!cue || cue[1] < 0) return null;
  return cue[1] + (video - cue[0]) * map.rate;
}

/** Share of the seconds two maps both place where they agree within 1 s. */
function mapsAgree(a: VideoMapBody, b: VideoMapBody): number {
  if (a.recordID !== b.recordID) return 0;
  const end = Math.max(a.cues[a.cues.length - 1][0], b.cues[b.cues.length - 1][0]);
  let both = 0, same = 0;
  for (let t = 0; t <= end; t += 1) {
    const x = mapLyricTime(a, t), y = mapLyricTime(b, t);
    if (x === null && y === null) continue;
    both++;
    if (x !== null && y !== null && Math.abs(x - y) <= 1) same++;
  }
  return both ? same / both : 0;
}

/** A short one-way key for `value`, keyed with the app's secret so it can't be reversed by guessing. */
async function shortKey(env: Env, kind: string, value: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(`${env.APP_TOKEN ?? ""}|${kind}|${value}`));
  return [...new Uint8Array(digest)].slice(0, 6).map((b) => b.toString(16).padStart(2, "0")).join("");
}

/** Submissions one network can send in a day (a family on one Wi-Fi times a lot less). */
const VIDEOMAP_DAILY_LIMIT = 30;

interface MapSubmission { map: VideoMapBody; at: number; by?: string; net?: string }

/**
 * POST /v1/videomap?id=<YouTube id>  { recordID, title, artist, rate, cues: [[videoSec, lyricSec], …] }
 * Header X-Undersong-Install: the phone's random install id.
 *
 * A listener timed this video by hand (tapping each line as it starts). Kept as one of the
 * video's last few submissions, one per phone; once two from different phones on different
 * networks agree on at least 80% of the song, the newer one becomes the map everyone gets.
 * So a slip, a prank or one phone sending the same junk twice never reaches anyone else.
 * Stored: times, the copy's id, its title and artist, and two short one-way keys (of the
 * install id and the network) used only to tell submitters apart. Never lyric text or audio.
 */
async function submitVideoMap(request: Request, url: URL, env: Env): Promise<Response> {
  if (!env.TRANSLATIONS) return json({ error: "Map store not set up." }, 503);
  const id = url.searchParams.get("id") ?? "";
  if (!/^[A-Za-z0-9_-]{11}$/.test(id)) return json({ error: "id must be a YouTube video id." }, 400);
  // Builds before the install id: their network stands in for the phone.
  const install = request.headers.get("X-Undersong-Install") ?? "";
  if (install && !/^[A-Fa-f0-9-]{36}$/.test(install)) return json({ error: "Bad install id." }, 400);
  const parsed = validVideoMap(await request.json().catch(() => null));
  if (typeof parsed === "string") return json({ error: parsed }, 400);
  // Taps a split second apart, again and again: mashing the button, not timing.
  const gaps = parsed.cues.slice(1).map((c, i) => c[0] - parsed.cues[i][0]);
  if (gaps.filter((g) => g < 0.3).length > gaps.length * 0.3) return json({ error: "Taps too close together." }, 400);

  const net = await shortKey(env, "net", request.headers.get("CF-Connecting-IP") ?? "");
  const by = install ? await shortKey(env, "install", install) : "n" + net;
  const day = new Date().toISOString().slice(0, 10);
  const limitKey = `vmr1:${net}:${day}`;
  const sent = Number((await env.TRANSLATIONS.get(limitKey)) ?? 0);
  if (sent >= VIDEOMAP_DAILY_LIMIT) return json({ error: "Too many timings today." }, 429);
  await env.TRANSLATIONS.put(limitKey, String(sent + 1), { expirationTtl: 60 * 60 * 48 });

  const key = "vmc1:" + id;
  // One submission per phone: timing the video again replaces that phone's earlier one.
  const stored = ((await env.TRANSLATIONS.get(key, "json")) as MapSubmission[] | null ?? []).filter((s) => s.by !== by);
  const others = stored.filter((s) => s.by && s.net && s.net !== net);
  const agreeing = others.filter((s) => mapsAgree(s.map, parsed) >= 0.8).length;
  stored.push({ map: parsed, at: Date.now(), by, net });
  await env.TRANSLATIONS.put(key, JSON.stringify(stored.slice(-8)), { expirationTtl: 60 * 60 * 24 * 365 });
  if (agreeing >= 1) await env.TRANSLATIONS.put("vm1:" + id, JSON.stringify(parsed));
  return json({ ok: true, published: agreeing >= 1 });
}

// MARK: Shared memory

/**
 * POST /v1/feedback  { rating: "up"|"down", issues?: string[], note?: string, song: { title, artist,
 *   recordID?, source? }, videoTitle?, memoryKey?, mashup?, appVersion? }
 *
 * A listener's thumbs up or down at the end of a song, and on a thumbs down what went
 * wrong. Kept for 180 days to see what to fix, with nothing about who sent it, no audio
 * and no lyric text (the note is what the listener typed, cut to 500 characters).
 * "Wrong song" or "wrong lyrics" also takes a vote off that song in the shared memory
 * for the video, so other listeners aren't shown it again.
 */
const FEEDBACK_ISSUES = new Set(["wrong_song", "wrong_lyrics", "too_early", "too_late", "out_of_sync",
  "wrong_transliteration", "wrong_translation", "missed_mashup_switch", "slow_to_find", "other"]);
const FEEDBACK_TTL = 60 * 60 * 24 * 180;

// MARK: - Test builds' decision logs

const TESTLOG_TTL = 14 * 24 * 3600;

/**
 * Test (DEBUG) builds send the app's decision log for each run, so problems can be found
 * without the phone tethered to a Mac. App Store builds don't contain the sender. The app
 * strips lyric text before sending (see TestLog.swift); this keeps only short lines, and
 * drops anything that still looks like lyrics (non-Latin script runs, quoted text).
 * GET ?since=<ms> returns the stored runs, newest last.
 */
async function testLog(request: Request, url: URL, env: Env): Promise<Response> {
  if (!env.TRANSLATIONS) return json({ error: "No storage." }, 500);
  if (request.method === "GET") {
    const since = Number(url.searchParams.get("since") ?? 0) || 0;
    const listed = await env.TRANSLATIONS.list({ prefix: "tl1:", limit: 1000 });
    const keys = listed.keys.map((k) => k.name).filter((k) => Number(k.split(":")[1]) >= since).sort().slice(-200);
    const runs = await Promise.all(keys.map((k) => env.TRANSLATIONS!.get(k, "json")));
    return json({ runs: runs.filter(Boolean) });
  }
  const b: any = await request.json().catch(() => null);
  if (!b || !Array.isArray(b.lines)) return json({ error: "lines must be a list." }, 400);
  const clean = (line: string) => line
    .replace(/"[^"]*"/g, '"…"')
    .replace(/[^\u0000-\u024F\u2000-\u27FF\s]+/g, "·")
    .slice(0, 400);
  const lines = b.lines.filter((l: unknown) => typeof l === "string").slice(0, 3000).map(clean);
  const str = (v: unknown, max: number) => (typeof v === "string" ? v.slice(0, max) : undefined);
  const entry = { run: str(b.run, 60), part: Number.isInteger(b.part) ? b.part : 0, app: str(b.app, 40), device: str(b.device, 60), at: Date.now(), lines };
  await env.TRANSLATIONS.put(`tl1:${entry.at}:${crypto.randomUUID().slice(0, 8)}`, JSON.stringify(entry), { expirationTtl: TESTLOG_TTL });
  return json({ ok: true, lines: lines.length });
}

async function feedback(request: Request, env: Env): Promise<Response> {
  const b: any = await request.json().catch(() => null);
  if (!b || (b.rating !== "up" && b.rating !== "down")) return json({ error: "rating must be up or down." }, 400);
  const str = (v: unknown, max: number) => (typeof v === "string" ? v.trim().slice(0, max) : undefined);
  const issues: string[] = Array.isArray(b.issues) ? b.issues.filter((i: unknown) => typeof i === "string" && FEEDBACK_ISSUES.has(i)).slice(0, 10) : [];
  const song = b.song && typeof b.song === "object" ? b.song : {};
  const entry = {
    rating: b.rating as string,
    issues,
    note: str(b.note, 500),
    song: {
      title: str(song.title, 300) ?? "",
      artist: str(song.artist, 300) ?? "",
      recordID: Number.isInteger(song.recordID) && song.recordID > 0 ? song.recordID : undefined,
      source: str(song.source, 80),
    },
    videoTitle: str(b.videoTitle, 300),
    mashup: b.mashup === true,
    appVersion: str(b.appVersion, 40),
    at: Date.now(),
  };
  console.log(`feedback ${entry.rating}${issues.length ? " " + issues.join(",") : ""}: ${entry.song.title}${entry.videoTitle ? " / " + entry.videoTitle : ""}`);
  if (!env.TRANSLATIONS) return json({ ok: true, stored: false });
  await env.TRANSLATIONS.put(`fb1:${entry.at}:${crypto.randomUUID().slice(0, 8)}`, JSON.stringify(entry), { expirationTtl: FEEDBACK_TTL });

  const memoryKey = str(b.memoryKey, 200);
  if (entry.rating === "down" && memoryKey && /^[ts]:/.test(memoryKey) && (issues.includes("wrong_song") || issues.includes("wrong_lyrics"))) {
    const storeKey = "m1:" + memoryKey;
    const stored: MemoryCandidate[] = (await env.TRANSLATIONS.get(storeKey, "json")) ?? [];
    const wrong = (c: MemoryCandidate) => c.title.toLowerCase() === entry.song.title.toLowerCase()
      && (entry.song.recordID == null || c.recordID === entry.song.recordID);
    const kept = stored.map((c) => (wrong(c) ? { ...c, votes: c.votes - 1 } : c)).filter((c) => c.votes > 0);
    if (kept.length !== stored.length || kept.some((c, i) => c.votes !== stored[i]?.votes)) {
      if (kept.length) await env.TRANSLATIONS.put(storeKey, JSON.stringify(kept), { expirationTtl: MEMORY_TTL });
      else await env.TRANSLATIONS.delete(storeKey);
    }
  }
  return json({ ok: true });
}

/**
 * GET  /v1/memory?key=t:<video title> | s:<song key>
 *   -> { title, artist, isrc?, duration?, recordID?, versionOffset, videoLength?, rate? } or 404
 * POST /v1/memory?key=…  (same body): one listener confirming what worked.
 *
 * What a listener's phone confirmed for a video or song: which song it is, which LRCLIB
 * record's lyrics fit, and how their timing lines up. Only that pointer and the timing are
 * kept, never lyric text, audio, or anything about who sent it. Each confirmation is a
 * vote; the reading most listeners agree on is the one served.
 */
interface MemoryEntry {
  title: string;
  artist: string;
  isrc?: string;
  duration?: number;
  recordID?: number;
  versionOffset: number;
  videoLength?: number;
  /** A video's speed against the lyrics' recording (a slowed upload ≈ 0.85). */
  rate?: number;
}
interface MemoryCandidate extends MemoryEntry { votes: number; updated: number }

const MEMORY_TTL = 60 * 60 * 24 * 365;

function validMemory(b: any): MemoryEntry | string {
  if (!b || typeof b !== "object") return "Expected a JSON object.";
  const str = (v: unknown, max: number) => typeof v === "string" && v.trim().length > 0 && v.length <= max;
  const num = (v: unknown, lo: number, hi: number) => typeof v === "number" && Number.isFinite(v) && v >= lo && v <= hi;
  // Songs found from a video's title often have no artist ("Teri Meri Prem Kahani").
  if (!str(b.title, 300) || typeof b.artist !== "string" || b.artist.length > 300) return "title is required, and artist must be text.";
  if (!num(b.versionOffset, -600, 600)) return "versionOffset must be a number of seconds.";
  if (b.isrc != null && !str(b.isrc, 20)) return "Bad isrc.";
  if (b.duration != null && !num(b.duration, 1, 7200)) return "Bad duration.";
  if (b.videoLength != null && !num(b.videoLength, 1, 36000)) return "Bad videoLength.";
  if (b.recordID != null && !(Number.isInteger(b.recordID) && b.recordID > 0)) return "Bad recordID.";
  if (b.rate != null && !num(b.rate, 0.6, 1.5)) return "Bad rate.";
  return {
    title: b.title.trim(), artist: b.artist.trim(),
    isrc: b.isrc ?? undefined, duration: b.duration ?? undefined,
    recordID: b.recordID ?? undefined, versionOffset: b.versionOffset, videoLength: b.videoLength ?? undefined,
    rate: b.rate ?? undefined,
  };
}

const sameSong = (a: MemoryEntry, b: MemoryEntry) =>
  a.recordID === b.recordID && a.title.toLowerCase() === b.title.toLowerCase() && a.artist.toLowerCase() === b.artist.toLowerCase();

async function memory(request: Request, url: URL, env: Env): Promise<Response> {
  if (!env.TRANSLATIONS) return json({ error: "Memory store not set up." }, 503);
  const key = url.searchParams.get("key") ?? "";
  if (!/^[ts]:/.test(key) || key.length > 200) return json({ error: "key must start with t: or s:." }, 400);
  const storeKey = "m1:" + key;
  const stored: MemoryCandidate[] = (await env.TRANSLATIONS.get(storeKey, "json")) ?? [];

  if (request.method === "GET") {
    const best = [...stored].sort((a, b) => b.votes - a.votes || b.updated - a.updated)[0];
    if (!best) return json({ error: "Not remembered." }, 404);
    const { votes, updated, ...entry } = best;
    return json({ ...entry, votes });
  }

  const parsed = validMemory(await request.json().catch(() => null));
  if (typeof parsed === "string") return json({ error: parsed }, 400);
  const match = stored.find((c) => sameSong(c, parsed) && Math.abs(c.versionOffset - parsed.versionOffset) <= 1.5);
  if (match) {
    // Average the timing over everyone who confirmed it.
    match.versionOffset = (match.versionOffset * match.votes + parsed.versionOffset) / (match.votes + 1);
    match.votes += 1;
    match.updated = Date.now();
    match.videoLength = parsed.videoLength ?? match.videoLength;
    match.rate = parsed.rate ?? match.rate;
  } else {
    stored.push({ ...parsed, votes: 1, updated: Date.now() });
  }
  // Keep the few readings most agreed on.
  stored.sort((a, b) => b.votes - a.votes || b.updated - a.updated);
  await env.TRANSLATIONS.put(storeKey, JSON.stringify(stored.slice(0, 4)), { expirationTtl: MEMORY_TTL });
  return json({ ok: true });
}
