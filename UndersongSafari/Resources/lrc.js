// Minimal LRC parser shared by the content script (mirrors UndersongCore.LRCParser).
// Returns [{ time: seconds | null, text }].
globalThis.UndersongLRC = {
  parse(text) {
    const out = [];
    let offset = 0;
    for (const raw of text.split(/\r?\n/)) {
      let line = raw.trim();
      if (!line) continue;
      const meta = line.match(/^\[([a-z]+):(.*)\]$/i);
      if (meta) {
        if (meta[1].toLowerCase() === "offset") offset = (parseFloat(meta[2]) || 0) / 1000;
        continue;
      }
      const times = [];
      let m;
      while ((m = line.match(/^\[(\d+):(\d+(?:\.\d+)?)(?::(\d+))?\]/))) {
        times.push(parseInt(m[1], 10) * 60 + parseFloat(m[2]) + (m[3] ? parseFloat("0." + m[3]) : 0));
        line = line.slice(m[0].length);
      }
      const body = line.replace(/<\d+:\d+(?:\.\d+)?>/g, "").trim();
      if (!times.length) out.push({ time: null, text: body });
      for (const t of times) out.push({ time: Math.max(0, t - offset), text: body });
    }
    const synced = out.some((l) => l.time !== null);
    return synced ? out.filter((l) => l.time !== null).sort((a, b) => a.time - b.time) : out.filter((l) => l.text);
  },

  /** Index of the line playing at `t` seconds. */
  indexAt(lines, t) {
    let idx = -1;
    for (let i = 0; i < lines.length; i++) {
      if (lines[i].time !== null && lines[i].time <= t) idx = i;
      else if (lines[i].time !== null) break;
    }
    return idx;
  },
};
