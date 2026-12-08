// Text helpers shared by the overlay and the background: song titles, matching what was heard
// against lyrics, and turning caption fragments into whole sentences.
(() => {
  const RTL = /[֐-ࣿיִ-﷿ﹰ-﻿]/;

  /** The writing system most of the text's letters are in. */
  function script(text) {
    const counts = { arabic: 0, devanagari: 0, gurmukhi: 0, cyrillic: 0, hangul: 0, han: 0, kana: 0, latin: 0 };
    for (const c of text || "") {
      const u = c.codePointAt(0);
      if (u >= 0x0600 && u <= 0x06ff || u >= 0x0750 && u <= 0x077f || u >= 0xfb50 && u <= 0xfeff) counts.arabic++;
      else if (u >= 0x0900 && u <= 0x097f) counts.devanagari++;
      else if (u >= 0x0a00 && u <= 0x0a7f) counts.gurmukhi++;
      else if (u >= 0x0400 && u <= 0x04ff) counts.cyrillic++;
      else if (u >= 0xac00 && u <= 0xd7af) counts.hangul++;
      else if (u >= 0x3040 && u <= 0x30ff) counts.kana++;
      else if (u >= 0x4e00 && u <= 0x9fff) counts.han++;
      else if (/[A-Za-zÀ-ɏ]/.test(c)) counts.latin++;
    }
    let best = "latin", n = 0;
    for (const [k, v] of Object.entries(counts)) if (v > n) { best = k; n = v; }
    return n ? best : "unknown";
  }

  /** A language guess from the script alone, for the listener's hint (null when unsure). */
  function languageFromScript(text) {
    switch (script(text)) {
      case "devanagari": return "hi";
      case "gurmukhi": return "pa";
      case "hangul": return "ko";
      case "kana": return "ja";
      case "han": return "zh";
      case "cyrillic": return "ru";
      case "arabic": {
        // Letters only one of the three uses: Urdu's ٹ ڈ ڑ ں ے ہ ھ, Arabic's ة ي ك (Urdu and
        // Farsi write ی ک), Farsi's ژ and its ه. Text with none of them could be either.
        if (/[ٹڈڑںےہھ]/.test(text)) return "ur";
        if (/[ةيكى]/.test(text)) return "ar";
        if (/[ژه]/.test(text)) return "fa";
        return null;
      }
      default: return null;
    }
  }

  const VERSION_WORDS = {
    slowed: /\bslow(ed)?\b|\bslowed\s*(\+|and|&)\s*reverb|\blofi\b|\blo-fi\b/i,
    sped: /\bsped\s*up\b|\bspeed\s*up\b|\bnightcore\b|\bfast(er)?\s*version\b/i,
    reverb: /\breverb\b/i,
    remix: /\bremix\b|\bmix\b|\bedit\b|\bflip\b|\bbootleg\b|\bvip\b/i,
    mashup: /\bmash\s*-?up\b|\bmedley\b|\bjukebox\b|\bnon[\s-]?stop\b/i,
    live: /\blive\b|\bunplugged\b|\bconcert\b|\bcoke studio\b/i,
    cover: /\bcover\b|\bfemale version\b|\bmale version\b/i,
    vocals: /\bvocals?\s*only\b|\bacapella\b|\ba\s*cappella\b|\bno music\b/i,
  };

  /** "Artist - Song (Official Video) | Slowed + Reverb" → { title, artist, version }. */
  function parseTitle(raw, channel = "") {
    let title = String(raw || "").replace(/\s+/g, " ").trim();
    const version = {};
    for (const [k, re] of Object.entries(VERSION_WORDS)) if (re.test(title)) version[k] = true;
    title = title
      .replace(/\s*[\(\[【]([^\)\]】]*)[\)\]】]/g, (m, inner) =>
        /official|lyric|audio|video|hd|4k|hq|visuali[sz]er|music|full song|ost|from|prod|ft\.?|feat/i.test(inner) ? " " : m)
      .replace(/\s*[|｜]\s*.*$/, "")
      .replace(/#\S+/g, "")
      .replace(/\b(official|lyrical|lyrics?)\s+(music\s+)?(video|audio)\b/gi, "")
      .replace(/\s*[-–—]\s*$/, "")
      .replace(/\s+/g, " ")
      .trim();
    let artist = String(channel || "").replace(/\s*-\s*Topic$/, "").replace(/VEVO$/i, "").trim();
    const dash = title.match(/^(.+?)\s+[-–—]\s+(.+)$/);
    if (dash) {
      artist = dash[1].trim();
      title = dash[2].trim();
    }
    // "Song ft. Someone": the lookup goes better with the song's own name.
    title = title.replace(/\s+(ft\.?|feat\.?|featuring)\s+.*$/i, "").replace(/["“”]/g, "").trim();
    for (const k of ["slowed", "sped", "reverb", "remix", "mashup", "live", "cover", "vocals"]) {
      if (version[k]) title = title.replace(VERSION_WORDS[k], "").replace(/\s*[\(\[]\s*[\)\]]/g, "");
    }
    title = title.replace(/\s*[+&]\s*$/, "").replace(/\s+/g, " ").trim();
    return { title, artist, version };
  }

  /** Letters only, lower case, without accents or vowel marks: for comparing words heard
   *  with lyric text. */
  function normalize(text) {
    return String(text || "")
      .normalize("NFKD")
      .replace(/[̀-ًͯ-ٰٟۖ-ۭऀ-ः़्]/g, "")
      .toLowerCase()
      .replace(/[^\p{L}\p{N}\s]/gu, " ")
      .replace(/\s+/g, " ")
      .trim();
  }

  function trigrams(text) {
    const s = ` ${normalize(text)} `;
    const out = new Map();
    for (let i = 0; i < s.length - 2; i++) {
      const g = s.slice(i, i + 3);
      out.set(g, (out.get(g) || 0) + 1);
    }
    return out;
  }

  /** How alike two bits of text are, 0…1 (Dice over letter trigrams): forgiving of the
   *  misheard and split words speech recognition makes. */
  function similarity(a, b) {
    const x = trigrams(a), y = trigrams(b);
    let both = 0, nx = 0, ny = 0;
    for (const v of x.values()) nx += v;
    for (const v of y.values()) ny += v;
    for (const [g, v] of x) both += Math.min(v, y.get(g) || 0);
    return nx + ny ? (2 * both) / (nx + ny) : 0;
  }

  /** How much of `heard` is in `text` (0…1): a clip can hold the end of one line and the start
   *  of the next, so this is measured against each line and its neighbours together. */
  function containment(heard, text) {
    const x = trigrams(heard), y = trigrams(text);
    let both = 0, nx = 0;
    for (const [g, v] of x) { nx += v; both += Math.min(v, y.get(g) || 0); }
    return nx ? both / nx : 0;
  }

  const SENTENCE_END = /[.!?।۔؟。！？]["'”’)\]]*$/;

  /**
   * Caption fragments ([{ time, end?, text }], in order) joined into sentences a translator
   * can work with: a fragment ending in a full stop ends one, so does a pause of over
   * `gap` seconds, and a sentence never grows past `maxWords`.
   */
  function sentences(fragments, { gap = 1.6, maxWords = 22, minWords = 3 } = {}) {
    const out = [];
    let cur = null;
    const push = () => { if (cur && cur.text.trim()) out.push(cur); cur = null; };
    for (let i = 0; i < fragments.length; i++) {
      const f = fragments[i];
      const text = String(f.text || "").replace(/\s+/g, " ").trim();
      if (!text) continue;
      const prevEnd = cur ? cur.end ?? cur.time : null;
      if (cur && prevEnd !== null && f.time - prevEnd > gap && cur.words >= minWords) push();
      if (!cur) cur = { time: f.time, end: f.end ?? f.time, text: "", words: 0 };
      cur.text = cur.text ? `${cur.text} ${text}` : text;
      cur.words = cur.text.split(" ").length;
      // Without an end time, a piece lasts until the next, or as long as saying it takes
      // (about 2.5 words a second), whichever is sooner: a longer wait is a pause.
      const said = f.time + Math.max(1, text.split(" ").length * 0.45);
      cur.end = f.end ?? Math.min(fragments[i + 1]?.time ?? said, said);
      if (SENTENCE_END.test(text) && cur.words >= minWords) push();
      else if (cur.words >= maxWords) push();
    }
    push();
    return out.map(({ time, end, text }) => ({ time, end, text }));
  }

  globalThis.TextKit = { RTL, isRTL: (t) => RTL.test(t || ""), script, languageFromScript, parseTitle, normalize, similarity, containment, sentences };
})();
