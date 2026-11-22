/**
 * Undersong translation API (Cloudflare Worker).
 *
 * POST /v1/translate  { song, source?, target, lines[], includePoetic?, includeNotes? }
 *   -> { lines: [{ index, meaning, transliteration?, poetic?, note? }] }
 *
 * Per the free lyrics strategy this service translates and forgets: it never stores
 * lyric text or translations. The iPhone app caches results on the device.
 */
import Anthropic from "@anthropic-ai/sdk";

export interface Env {
  ANTHROPIC_API_KEY: string;
  /** Shared secret the app sends as X-Undersong-Token, so the URL alone can't spend credits. */
  APP_TOKEN?: string;
}

type Language = "ur" | "hi" | "pa" | "es" | "ar" | "fa" | "en" | "pt" | "tr" | "ko" | "fr";

const LANGUAGE_NAMES: Record<Language, string> = {
  ur: "Urdu", hi: "Hindi", pa: "Punjabi", es: "Spanish", ar: "Arabic", fa: "Farsi",
  en: "English", pt: "Portuguese", tr: "Turkish", ko: "Korean", fr: "French",
};

interface TranslateRequest {
  song: { title: string; artist: string };
  source?: Language | null;
  target: Language;
  lines: string[];
  includePoetic?: boolean;
  includeNotes?: boolean;
}

const MAX_LINES = 150;
const MAX_LINE_CHARS = 300;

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
  };
}

const json = (data: unknown, status = 200) =>
  new Response(JSON.stringify(data), { status, headers: { "content-type": "application/json; charset=utf-8" } });

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url);
    if (url.pathname === "/health") return json({ ok: true });
    if (url.pathname !== "/v1/translate" || request.method !== "POST") return json({ error: "Not found" }, 404);

    // TODO before launch: verify the caller with App Attest / DeviceCheck and rate-limit
    // per device (fair-use cap ~50 new songs a day), so the endpoint can't be abused.

    if (env.APP_TOKEN && request.headers.get("X-Undersong-Token") !== env.APP_TOKEN) {
      return json({ error: "Unauthorized" }, 401);
    }

    const parsed = validate(await request.json().catch(() => null));
    if (typeof parsed === "string") return json({ error: parsed }, 400);

    const client = new Anthropic({ apiKey: env.ANTHROPIC_API_KEY });
    const user = `Song: ${parsed.song.title} by ${parsed.song.artist}\n` +
      parsed.lines.map((l, i) => `${i}. ${l}`).join("\n");

    try {
      const response = await client.beta.messages.create({
        model: "claude-opus-5-5",
        max_tokens: 16000,
        // Users are waiting with the song playing: keep thinking light.
        output_config: { effort: "low", format: { type: "json_schema", schema: OUTPUT_SCHEMA } },
        // If a line trips a safety classifier, let the API retry on a fallback model.
        betas: ["server-side-fallback-2026-07-01"],
        fallbacks: "default",
        system: systemPrompt(parsed),
        messages: [{ role: "user", content: user }],
      });

      if (response.stop_reason === "refusal") return json({ error: "This song couldn't be translated." }, 422);
      if (response.stop_reason === "max_tokens") return json({ error: "Song too long to translate in one go." }, 413);

      const text = response.content.flatMap((b) => (b.type === "text" ? [b.text] : [])).join("");
      const out = JSON.parse(text) as { lines: Array<{ index: number }> };
      out.lines = out.lines.filter((l) => l.index >= 0 && l.index < parsed.lines.length);
      return json(out);
    } catch (err) {
      if (err instanceof Anthropic.RateLimitError) return json({ error: "Busy, try again in a moment." }, 429);
      if (err instanceof Anthropic.APIError) return json({ error: "Translation service error." }, 502);
      if (err instanceof SyntaxError) return json({ error: "Bad translation reply." }, 502);
      throw err;
    }
  },
};
