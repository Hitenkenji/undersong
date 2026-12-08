// LRC lyrics (mirrors UndersongCore.LRCParser): [{ time: seconds | null, text }].
globalThis.LRC = {
  parse(text) {
    const out = [];
    let offset = 0;
    for (const raw of String(text || "").split(/\r?\n/)) {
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

  /** Index of the line playing at `t` seconds (-1 before the first). Lines are in time order. */
  indexAt(lines, t) {
    let lo = 0, hi = lines.length - 1, idx = -1;
    while (lo <= hi) {
      const mid = (lo + hi) >> 1;
      if (lines[mid].time !== null && lines[mid].time <= t) { idx = mid; lo = mid + 1; } else hi = mid - 1;
    }
    return idx;
  },
};
