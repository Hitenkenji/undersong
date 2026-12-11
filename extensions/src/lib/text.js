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

  /** Words a line can't end on without leaving its clause open (as UndersongCore's
   *  CaptionBreaks.openWords): translated as it came, "…of it and would not" gets an ending
   *  made up, and the next line loses its start. */
  const OPEN_WORDS = new Set([
    "and", "or", "but", "nor", "if", "which", "who", "whom", "whose", "where", "when", "because", "as", "than",
    "the", "a", "an", "of", "to", "for", "from", "with", "into", "upon", "by",
    "at", "about", "between", "during", "among", "towards", "toward", "against", "every", "each", "these", "those", "his",
    "we", "they", "he", "she", "i", "my", "our", "your", "their", "its",
    "would", "should", "must", "shall", "not", "very",
    "aur", "agar", "lekin", "magar", "kyunki", "taake", "phir", "kya",
    "maine", "humne", "hamne", "aapne", "tumne", "usne", "unhone", "isne", "inhone",
    "اور", "کہ", "اگر", "لیکن", "مگر", "کیونکہ", "تاکہ", "یا", "جو", "جب", "پھر",
    "और", "कि", "अगर", "लेकिन", "मगर", "क्योंकि", "ताकि", "या", "जो", "जब", "फिर", "क्या",
    "मैंने", "हमने", "आपने", "तुमने", "उसने", "उन्होंने", "इसने", "इन्होंने",
  ]);

  /**
   * How many of a sentence's last words, cut for length, go to the next one instead: the
   * start of a sentence it ends on ("…focus on it. The Quran says"), or else the words that
   * leave it open ("…of it and would not"). Leaves at least `minWords`.
   */
  function carryOver(words, minWords = 3) {
    const last = String(words[words.length - 1] || "");
    if (!last || /[,;:،]$/.test(last) || SENTENCE_END.test(last)) return 0;
    for (let i = words.length - 2; i >= 0; i--) {
      if (!SENTENCE_END.test(words[i]) || /^(mr|mrs|ms|dr|st|sr|jr|vs|etc|no|prof)\.$/i.test(words[i])) continue;
      if (words.length - (i + 1) <= 5 && i + 1 >= minWords) return words.length - (i + 1);
      break;
    }
    const open = openEnd(words);
    return open && words.length - open >= minWords ? open : 0;
  }

  /** How many of the last words (up to three) leave the clause open ("…of it and would not"). */
  function openEnd(words) {
    let n = 0;
    for (let i = words.length - 1; i >= 0 && n < 3; i--) {
      const w = String(words[i]);
      if (/[,;:،]$/.test(w) || SENTENCE_END.test(w)) break;
      if (!OPEN_WORDS.has(w.toLowerCase().replace(/[^\p{L}\p{N}\p{M}']/gu, ""))) break;
      n++;
    }
    return n;
  }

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
      else if (cur.words >= maxWords) {
        // Cut for length: the start of the next sentence, or words that leave this one open,
        // go to the next.
        const all = cur.text.split(" ");
        const open = carryOver(all, minWords);
        if (open) {
          const end = cur.end;
          cur.text = all.slice(0, -open).join(" ");
          push();
          cur = { time: f.time, end, text: all.slice(-open).join(" "), words: open };
        } else push();
      }
    }
    push();
    return out.map(({ time, end, text }) => ({ time, end, text }));
  }

  // ---------- Checking a translation (as UndersongCore's TranslationCheck does in the apps) ----------

  /** The script family each target language is written in; Latin when it isn't listed. */
  const TARGET_FAMILY = { ur: "arabic", ar: "arabic", fa: "arabic", hi: "devanagari", pa: "gurmukhi", ru: "cyrillic", ko: "hangul", ja: "cjk", zh: "cjk" };

  /** The script family of one letter, or null (digits, punctuation, marks). */
  function family(u) {
    if ((u >= 0x41 && u <= 0x5a) || (u >= 0x61 && u <= 0x7a) || u === 0xaa || u === 0xb5 || u === 0xba || (u >= 0xc0 && u <= 0x2ff)
      || (u >= 0x1e00 && u <= 0x1eff) || (u >= 0xff21 && u <= 0xff3a) || (u >= 0xff41 && u <= 0xff5a)) return "latin";
    if ((u >= 0x600 && u <= 0x6ff) || (u >= 0x750 && u <= 0x77f) || (u >= 0x8a0 && u <= 0x8ff) || (u >= 0xfb50 && u <= 0xfdff) || (u >= 0xfe70 && u <= 0xfeff)) return "arabic";
    if (u >= 0x900 && u <= 0x97f) return "devanagari";
    if (u >= 0xa00 && u <= 0xa7f) return "gurmukhi";
    if ((u >= 0xac00 && u <= 0xd7af) || (u >= 0x1100 && u <= 0x11ff) || (u >= 0x3130 && u <= 0x318f)) return "hangul";
    if (u >= 0x400 && u <= 0x4ff) return "cyrillic";
    if ((u >= 0x3040 && u <= 0x30ff) || (u >= 0x31f0 && u <= 0x31ff) || (u >= 0xff66 && u <= 0xff9d) || (u >= 0x4e00 && u <= 0x9fff) || (u >= 0x3400 && u <= 0x4dbf) || (u >= 0xf900 && u <= 0xfaff)) return "cjk";
    return null;
  }

  const SCRIPT_FAMILY = { han: "cjk", kana: "cjk", unknown: "latin" };
  const words = (text) => String(text || "").split(/\s+/).filter(Boolean);

  /** The words of a meaning with letters of a script it shouldn't have: not the target's, the
   *  line's own, Latin (a name, "(Quran 39:18)") or Arabic (ﷺ, a quoted ayah). The open model
   *  now and then slips into another language mid-word ("ایسے لوگ нагر انعام پاتے ہیں"). */
  function strayWords(meaning, source, target) {
    const own = script(source);
    const allowed = new Set(["latin", "arabic", TARGET_FAMILY[target] || "latin", SCRIPT_FAMILY[own] || own]);
    if (target === "uz") allowed.add("cyrillic");
    // In a meaning written in other letters, English the line doesn't have, alone or inside a
    // word ("کسی Daniels خاتب" for "a wise Khateeb", "کھیلtamashi"): a name or a word kept
    // from the line is at home. And letters of a script none of the languages is written in.
    const said = TARGET_FAMILY[target] ? String(source || "").toLowerCase().split(/[^\p{L}]+/u).filter(Boolean) : null;
    const unsaid = (run) => {
      const w = run.toLowerCase();
      return said !== null && w.length >= 2
        && !said.some((k) => k === w || (Math.min(k.length, w.length) >= 4 && (k.startsWith(w) || w.startsWith(k))));
    };
    return words(meaning).filter((word) => {
      const runs = [];
      let run = "";
      for (const c of word) {
        const f = family(c.codePointAt(0));
        const letter = /\p{L}/u.test(c);
        if (f === null && letter) return true;
        if (f !== null && !allowed.has(f)) return true;
        if (f === "latin" && letter) run += c;
        else if (run) { runs.push(run); run = ""; }
      }
      if (run) runs.push(run);
      return runs.some(unsaid);
    });
  }

  /** The meaning without its words in a stray script, when what's left is most of it; null otherwise. */
  function withoutStrayWords(meaning, source, target) {
    const all = words(meaning);
    const stray = new Set(strayWords(meaning, source, target));
    const kept = all.filter((w) => !stray.has(w));
    return stray.size && (all.length - kept.length) * 5 <= all.length ? kept.join(" ") : null;
  }

  /**
   * What's wrong with a line's meaning, or null: "romanised" (in English letters, for a language
   * written in its own), "strayScript" (see strayWords), "overlong" (far longer than its line:
   * the lines given as context translated with it) or "tooShort" (part of it left out).
   */
  function translationProblem(meaning, source, target, hadContext) {
    const text = String(meaning || "");
    if (TARGET_FAMILY[target] && words(text).length >= 2 && script(text) === "latin") return "romanised";
    if (strayWords(text, source, target).length) return "strayScript";
    if (hadContext && text.length > String(source || "").length * 3 + 40) return "overlong";
    // Far shorter than its line: part of it left out. (Chinese and Japanese say in a few
    // characters what takes a sentence in letters.)
    const shortest = TARGET_FAMILY[target] === "cjk" ? 0.15 : TARGET_FAMILY[target] === "hangul" ? 0.25 : 0.4;
    if (words(source).length >= 8 && text.length < String(source).length * shortest) return "tooShort";
    // Or a few words for a long line (six for twenty): its letters alone passed, the words
    // kept being long ones. Not where words go unspaced (Chinese, Japanese, Thai…).
    const unspaced = ["ja", "zh", "th", "lo", "km", "my"].includes(String(target || "").split("-")[0]) || script(source) === "han" || script(source) === "kana";
    if (!unspaced && words(source).length >= 12 && words(text).length < words(source).length * 0.35) return "tooShort";
    return null;
  }

  /** A line in pieces to translate one at a time, when its meaning keeps coming back too
   *  short (as UndersongCore's TranslationCheck.pieces): its sentences (up to three), or, for
   *  one long sentence, its halves at the comma nearest the middle. */
  function pieces(line) {
    const all = words(line);
    const ends = (w) => /[.?!۔؟।]$/.test(w);
    const parts = [[]];
    all.forEach((w, k) => {
      parts[parts.length - 1].push(w);
      if (ends(w) && k < all.length - 1) parts.push([]);
    });
    const merged = [];
    for (const p of parts) {
      const last = merged[merged.length - 1];
      if (last && (last.length < 3 || p.length < 3)) merged[merged.length - 1] = last.concat(p);
      else merged.push(p);
    }
    while (merged.length > 3) {
      let k = 0;
      for (let i = 1; i < merged.length - 1; i++) if (merged[i].length + merged[i + 1].length < merged[k].length + merged[k + 1].length) k = i;
      merged.splice(k, 2, merged[k].concat(merged[k + 1]));
    }
    if (merged.length === 1 && all.length >= 8) {
      const middle = Math.floor(all.length / 2);
      let cut = -1;
      all.forEach((w, k) => {
        if (k >= 2 && k < all.length - 3 && /[,،;]$/.test(w) && (cut < 0 || Math.abs(k - middle) < Math.abs(cut - middle))) cut = k;
      });
      if (cut >= 0) return [all.slice(0, cut + 1).join(" "), all.slice(cut + 1).join(" ")];
    }
    return merged.map((p) => p.join(" "));
  }

  /** Runs of four letters (a space between words counts as one), without marks, case or
   *  punctuation: what two wordings of the same words share. */
  function runs(text) {
    const plain = String(text || "").normalize("NFKD").replace(/\p{Mn}/gu, "").normalize("NFKC").toLowerCase();
    const letters = [];
    for (const c of plain) {
      if (/[\p{L}\p{N}\p{M}]/u.test(c)) letters.push(c);
      else if (letters.length && letters[letters.length - 1] !== " ") letters.push(" ");
    }
    if (letters[letters.length - 1] === " ") letters.pop();
    const out = new Set();
    for (let i = 0; i + 4 <= letters.length; i++) out.add(letters.slice(i, i + 4).join(""));
    return out;
  }

  const shared = (a, b) => { let n = 0; for (const r of a) if (b.has(r)) n++; return n; };

  /**
   * A talk line's meaning that carries an earlier line's meaning again, though the line doesn't
   * say that line's words again: the model, given the lines before as context, translated one
   * of them too. `earlier` is [{ source, meaning }]; the index of the line it repeats, or null.
   */
  function repeatsEarlier(meaning, source, earlier) {
    const mine = runs(meaning);
    if (!mine.size) return null;
    const heard = runs(source);
    for (let k = 0; k < earlier.length; k++) {
      const theirs = runs(earlier[k].meaning);
      // A short meaning ("Yes.", "اللہ اکبر") can rightly come again.
      if (theirs.size < 16 || shared(theirs, mine) / theirs.size < 0.5) continue;
      // The line says those words again itself: its meaning rightly does too.
      const said = runs(earlier[k].source);
      if (said.size && shared(said, heard) / said.size >= 0.3) continue;
      return k;
    }
    return null;
  }

  globalThis.TextKit = {
    RTL, isRTL: (t) => RTL.test(t || ""), script, languageFromScript, parseTitle, normalize, similarity, containment, sentences,
    strayWords, withoutStrayWords, translationProblem, repeatsEarlier, openEnd, carryOver, pieces,
  };
})();
