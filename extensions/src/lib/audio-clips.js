// Sound to short WAV clips for the listener (POST /v1/transcribe): 16 kHz mono 16-bit, like the
// iPhone app's CloudSinging. Used by the overlay (a page's own <video>) and, in Chrome, by the
// offscreen page that hears the whole tab.
(() => {
  const RATE = 16000;

  /** Mono Float32 at the device's rate in, Int16 at 16 kHz out (a box filter: plenty for voice). */
  class Resampler {
    constructor(inRate) {
      this.ratio = inRate / RATE;
      this.pos = 0;
      this.acc = 0;
      this.n = 0;
    }
    push(input) {
      const out = new Int16Array(Math.ceil(input.length / this.ratio) + 2);
      let k = 0;
      for (let i = 0; i < input.length; i++) {
        this.acc += input[i];
        this.n++;
        this.pos += 1;
        if (this.pos >= this.ratio) {
          const v = Math.max(-1, Math.min(1, this.acc / this.n));
          out[k++] = v < 0 ? v * 0x8000 : v * 0x7fff;
          this.pos -= this.ratio;
          this.acc = 0;
          this.n = 0;
        }
      }
      return out.subarray(0, k);
    }
  }

  function wav(samples) {
    const bytes = new Uint8Array(44 + samples.length * 2);
    const v = new DataView(bytes.buffer);
    const str = (o, s) => { for (let i = 0; i < s.length; i++) bytes[o + i] = s.charCodeAt(i); };
    str(0, "RIFF"); v.setUint32(4, 36 + samples.length * 2, true); str(8, "WAVE");
    str(12, "fmt "); v.setUint32(16, 16, true); v.setUint16(20, 1, true); v.setUint16(22, 1, true);
    v.setUint32(24, RATE, true); v.setUint32(28, RATE * 2, true); v.setUint16(32, 2, true); v.setUint16(34, 16, true);
    str(36, "data"); v.setUint32(40, samples.length * 2, true);
    for (let i = 0; i < samples.length; i++) v.setInt16(44 + i * 2, samples[i], true);
    return bytes;
  }

  function base64(bytes) {
    let s = "";
    for (let i = 0; i < bytes.length; i += 0x8000) s += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
    return btoa(s);
  }

  function rms(samples, from = 0, to = samples.length) {
    let sum = 0;
    for (let i = from; i < to; i++) sum += (samples[i] / 32768) ** 2;
    return to > from ? Math.sqrt(sum / (to - from)) : 0;
  }

  /**
   * Gathers 16 kHz samples and hands out clips of about `seconds`, cut at the quietest moment
   * of their last second and a half so a word isn't split. With `leadIn`, each clip starts with
   * the end of the one before, so words at the cut are heard in context (the API leaves out
   * what's said in the lead-in). Clips that are nearly silent are dropped.
   */
  class Clipper {
    constructor({ seconds = 8, leadIn = 0, minRms = 0.006, onClip }) {
      this.seconds = seconds;
      this.leadIn = leadIn;
      this.minRms = minRms;
      this.onClip = onClip;
      this.reset();
    }
    reset() {
      this.chunks = [];
      this.length = 0;
      this.tail = null;
    }
    push(samples, wallNow = Date.now()) {
      if (!samples.length) return;
      this.chunks.push(samples);
      this.length += samples.length;
      while (this.length >= this.seconds * RATE) this.cut(wallNow);
    }
    cut(wallNow) {
      const all = new Int16Array(this.length);
      let o = 0;
      for (const c of this.chunks) { all.set(c, o); o += c.length; }
      const want = Math.min(all.length, Math.round(this.seconds * RATE));
      const frame = Math.round(0.03 * RATE);
      let at = want, quietest = Infinity;
      for (let s = Math.max(frame, want - Math.round(1.5 * RATE)); s + frame <= want; s += frame) {
        const r = rms(all, s, s + frame);
        if (r < quietest) { quietest = r; at = s + frame; }
      }
      const fresh = all.subarray(0, at);
      const rest = all.slice(at);
      this.chunks = rest.length ? [rest] : [];
      this.length = rest.length;
      const level = rms(fresh);
      const lead = level >= this.minRms && this.tail ? this.tail : new Int16Array(0);
      this.tail = this.leadIn > 0 ? fresh.slice(Math.max(0, fresh.length - Math.round(this.leadIn * RATE))) : null;
      if (level < this.minRms) return;
      const clip = new Int16Array(lead.length + fresh.length);
      clip.set(lead, 0);
      clip.set(fresh, lead.length);
      this.onClip({
        wav: wav(clip),
        leadIn: lead.length / RATE,
        seconds: fresh.length / RATE,
        endWall: wallNow - (rest.length / RATE) * 1000,
        level,
      });
    }
  }

  /** Feeds a Web Audio node's sound into a Clipper (a ScriptProcessor: AudioWorklet modules
   *  can't be loaded on pages whose security policy blocks extension scripts). */
  function tapNode(ctx, node, clipper) {
    const resampler = new Resampler(ctx.sampleRate);
    const proc = ctx.createScriptProcessor(4096, 2, 1);
    const silent = ctx.createGain();
    silent.gain.value = 0;
    let digitalSilence = 0;
    proc.onaudioprocess = (e) => {
      const a = e.inputBuffer.getChannelData(0);
      const b = e.inputBuffer.numberOfChannels > 1 ? e.inputBuffer.getChannelData(1) : a;
      const mono = new Float32Array(a.length);
      let any = false;
      for (let i = 0; i < a.length; i++) { mono[i] = (a[i] + b[i]) / 2; if (mono[i] !== 0) any = true; }
      digitalSilence = any ? 0 : digitalSilence + a.length / ctx.sampleRate;
      clipper.push(resampler.push(mono));
    };
    node.connect(proc);
    proc.connect(silent);
    silent.connect(ctx.destination);
    return {
      /** Seconds in a row of exact zeros: the browser isn't letting the sound through. */
      get digitalSilence() { return digitalSilence; },
      stop() { try { node.disconnect(proc); proc.disconnect(); silent.disconnect(); } catch {} },
    };
  }

  globalThis.AudioClips = { RATE, Resampler, Clipper, wav, base64, rms, tapNode };
})();
