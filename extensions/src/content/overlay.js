// The floating card: drawn in a shadow root (no page styles get in or out), dragged anywhere,
// resized from its corner, with adjustable transparency, text size and layers. It only draws;
// main.js decides what it says.
(() => {
  const ICONS = {
    undersong: `<svg viewBox="0 0 24 24" fill="none"><defs><linearGradient id="g" x1="0" x2="1"><stop stop-color="#ffa83d"/><stop offset="1" stop-color="#f25c85"/></linearGradient></defs><g stroke="url(#g)" stroke-width="2.2" stroke-linecap="round"><path d="M9 3.5l.9 1.6M6.4 5.4l1.3 1.3M4.6 8l1.7.8M4 11h2M4.6 14l1.7-.8M6.4 16.6l1.3-1.3M9 18.5l.9-1.6"/></g><circle cx="14.5" cy="11" r="2.3" fill="url(#g)"/></svg>`,
    capiche: `<svg viewBox="0 0 24 24"><defs><linearGradient id="g" x1="0" x2="1"><stop stop-color="#ffa83d"/><stop offset="1" stop-color="#f25c85"/></linearGradient></defs><path d="M6 4h12a4 4 0 0 1 4 4v5a4 4 0 0 1-4 4h-7l-5 4 .8-4.2A4 4 0 0 1 2 13V8a4 4 0 0 1 4-4z" fill="url(#g)"/><g stroke="#1a1230" stroke-width="1.6" stroke-linecap="round"><path d="M7 9.5v2M9.5 8v5M12 9v3M14.5 7.8v5.4M17 9.5v2"/></g></svg>`,
  };
  const svg = (d) => `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">${d}</svg>`;
  const GLYPHS = {
    lock: svg('<rect x="5" y="11" width="14" height="9" rx="2"/><path d="M8 11V8a4 4 0 0 1 8 0v3"/>'),
    gear: svg('<path d="M4 7h10M18 7h2M4 17h4M12 17h8"/><circle cx="16" cy="7" r="2"/><circle cx="10" cy="17" r="2"/>'),
    min: svg('<path d="M6 12h12"/>'),
    close: svg('<path d="M7 7l10 10M17 7L7 17"/>'),
  };

  const SCRIPT_CLASS = { arabic: "arabic", devanagari: "devanagari", gurmukhi: "gurmukhi" };
  const fontClass = (text) => {
    const s = TextKit.script(text);
    if (s === "arabic") return TextKit.languageFromScript(text) === "ur" ? "urdu" : "arabic";
    return SCRIPT_CLASS[s] || "";
  };

  function create({ onClose, onAction, onSettings }) {
    const host = document.createElement("div");
    host.id = `${APP.id}-overlay-host`;
    host.setAttribute("data-extension", APP.id);
    const root = host.attachShadow({ mode: "open" });
    // A constructed style sheet isn't subject to the page's security policy. Firefox can't
    // hand one from a content script to the page's shadow root, but doesn't hold its content
    // scripts' <style> to the page's policy either.
    try {
      if (APP.browser === "firefox") throw new Error("use <style>");
      const sheet = new CSSStyleSheet();
      sheet.replaceSync(OVERLAY_CSS);
      root.adoptedStyleSheets = [sheet];
    } catch {
      const style = document.createElement("style");
      style.textContent = OVERLAY_CSS;
      root.appendChild(style);
    }
    const talk = APP.mode === "talk";
    const languageOptions = LANGUAGES.map((l) => `<option value="${l.code}">${l.native === l.name ? l.name : `${l.name} · ${l.native}`}</option>`).join("");
    // Parsed apart from the page (all of it is the extension's own markup), then brought in.
    const markup = `
      <div class="card" role="dialog" aria-label="${APP.name}">
        <header class="bar">
          <span class="logo">${ICONS[APP.id]}</span>
          <div class="titles"><div class="name">${APP.name}</div><div class="sub"></div></div>
          <span class="mini"></span>
          <span class="badge"></span>
          <button class="icon lock" title="Let clicks through to the page">${GLYPHS.lock}</button>
          <button class="icon gear" title="Settings">${GLYPHS.gear}</button>
          <button class="icon min-btn" title="Minimise">${GLYPHS.min}</button>
          <button class="icon close" title="Close (${APP.shortcut})">${GLYPHS.close}</button>
        </header>
        <main class="body" aria-live="polite">
          <div class="line original"></div>
          <div class="line translit"></div>
          <div class="line translation"></div>
          <div class="note"></div>
          <div class="next"></div>
          <div class="status"><span class="spin" hidden></span><span class="text"></span><button class="pill action" hidden></button></div>
        </main>
        <section class="panel" hidden>
          <label class="row"><span>See-through</span><input class="opacity" type="range" min="0" max="100"></label>
          <label class="row"><span>Text size</span><input class="scale" type="range" min="80" max="160" step="5"></label>
          <div class="row"><span>Show</span><div class="chips">
            <button class="chip" data-layer="original">${talk ? "As said" : "Original"}</button>
            <button class="chip" data-layer="karaoke">${talk ? "Latin letters" : "Karaoke"}</button>
            <button class="chip" data-layer="translation">Translation</button>
          </div></div>
          <label class="row"><span>Translate into</span><select class="target">${languageOptions}</select></label>
          ${talk ? `<label class="row"><span>Spoken in</span><select class="spoken"><option value="auto">Detect it</option>${languageOptions}</select></label>` : ""}
          <div class="row"><span>Look</span><div class="chips">
            <button class="chip" data-theme="glass">Glass</button><button class="chip" data-theme="night">Night</button><button class="chip" data-theme="daylight">Daylight</button>
          </div></div>
          <div class="row"><span>Sound</span><div class="chips"><button class="chip" data-toggle="listen">Hear the ${talk ? "video" : "song"} when there are no captions</button></div></div>
          <div class="plan"><span class="text"></span><button class="pill pro" hidden>Go Pro</button></div>
        </section>
        <div class="grip" title="Resize"></div>
      </div>`;
    const parsed = new DOMParser().parseFromString(markup, "text/html");
    root.appendChild(document.importNode(parsed.body.firstElementChild, true));
    const $ = (s) => root.querySelector(s);
    const card = $(".card");

    let view = { x: null, y: null, w: 400, opacity: 0.82, min: false, locked: false };
    let settings = { ...DEFAULT_SETTINGS };
    const saveView = () => ext.storage.local.set({ [`overlay`]: view });

    function place() {
      card.style.width = view.min ? "" : `${Math.min(view.w, innerWidth - 16)}px`;
      if (view.x === null) return;
      const r = card.getBoundingClientRect();
      const x = Math.max(4, Math.min(view.x, innerWidth - Math.min(r.width, 120) - 4));
      const y = Math.max(4, Math.min(view.y, innerHeight - 44));
      Object.assign(card.style, { left: `${x}px`, top: `${y}px`, right: "auto", bottom: "auto" });
      card.classList.add("moved");
    }

    function applyView() {
      host.style.setProperty("--alpha", String(view.opacity));
      card.style.setProperty("--alpha", String(view.opacity));
      $(".opacity").value = String(Math.round((1 - view.opacity) * 100));
      card.classList.toggle("min", view.min);
      card.classList.toggle("locked", view.locked);
      $(".lock").classList.toggle("on", view.locked);
      place();
    }

    function applySettings(s) {
      settings = { ...DEFAULT_SETTINGS, ...s };
      card.classList.remove("glass", "night", "daylight");
      card.classList.add(settings.theme);
      card.style.setProperty("--scale", String(settings.textScale));
      $(".scale").value = String(Math.round(settings.textScale * 100));
      $(".target").value = settings.target || defaultTargetLanguage();
      if ($(".spoken")) $(".spoken").value = settings.spoken || "auto";
      for (const chip of root.querySelectorAll("[data-layer]")) chip.classList.toggle("on", !!settings[chip.dataset.layer]);
      for (const chip of root.querySelectorAll("[data-theme]")) chip.classList.toggle("on", settings.theme === chip.dataset.theme);
      for (const chip of root.querySelectorAll("[data-toggle]")) chip.classList.toggle("on", !!settings[chip.dataset.toggle]);
      $(".original").hidden = !settings.original;
      $(".translit").hidden = !settings.karaoke;
      $(".translation").hidden = !settings.translation;
    }
    const change = (patch) => onSettings?.({ ...settings, ...patch });

    // ---------- Moving and resizing ----------
    let drag = null;
    card.addEventListener("pointerdown", (e) => {
      if (e.button !== 0 || e.target.closest("button, input, select, label, .panel")) return;
      if (view.locked && !e.target.closest(".bar")) return;
      const r = card.getBoundingClientRect();
      const resizing = !!e.target.closest(".grip");
      drag = { resizing, dx: e.clientX - r.left, dy: e.clientY - r.top, w: r.width, x0: e.clientX, moved: false };
      card.setPointerCapture(e.pointerId);
      e.preventDefault();
    });
    card.addEventListener("pointermove", (e) => {
      if (!drag) return;
      if (!drag.moved && Math.abs(e.clientX - drag.x0) < 3) return;
      drag.moved = true;
      card.classList.add("dragging");
      if (drag.resizing) {
        view.w = Math.max(240, Math.min(innerWidth - 16, drag.w + (e.clientX - drag.x0)));
        if (view.x === null) {
          const r = card.getBoundingClientRect();
          view.x = r.left; view.y = r.top;
        }
      } else {
        view.x = e.clientX - drag.dx;
        view.y = e.clientY - drag.dy;
      }
      place();
    });
    const endDrag = () => {
      if (!drag) return;
      const moved = drag.moved;
      drag = null;
      card.classList.remove("dragging");
      if (!moved) return;
      // Settle against a nearby edge.
      const r = card.getBoundingClientRect();
      if (r.left < 20) view.x = 8;
      if (innerWidth - r.right < 20) view.x = innerWidth - r.width - 8;
      if (r.top < 20) view.y = 8;
      if (innerHeight - r.bottom < 20) view.y = innerHeight - r.height - 8;
      place();
      saveView();
    };
    card.addEventListener("pointerup", endDrag);
    card.addEventListener("pointercancel", endDrag);
    addEventListener("resize", () => place());

    // ---------- Controls ----------
    $(".close").addEventListener("click", () => onClose?.());
    $(".min-btn").addEventListener("click", () => { view.min = !view.min; applyView(); saveView(); });
    $(".mini").addEventListener("click", () => { view.min = false; applyView(); saveView(); });
    $(".lock").addEventListener("click", () => { view.locked = !view.locked; applyView(); saveView(); });
    $(".gear").addEventListener("click", () => { $(".panel").hidden = !$(".panel").hidden; $(".gear").classList.toggle("on", !$(".panel").hidden); });
    $(".opacity").addEventListener("input", (e) => { view.opacity = 1 - e.target.value / 100; applyView(); });
    $(".opacity").addEventListener("change", saveView);
    $(".scale").addEventListener("change", (e) => change({ textScale: e.target.value / 100 }));
    $(".scale").addEventListener("input", (e) => card.style.setProperty("--scale", String(e.target.value / 100)));
    $(".target").addEventListener("change", (e) => change({ target: e.target.value }));
    $(".spoken")?.addEventListener("change", (e) => change({ spoken: e.target.value }));
    for (const chip of root.querySelectorAll("[data-layer]")) chip.addEventListener("click", () => change({ [chip.dataset.layer]: !settings[chip.dataset.layer] }));
    for (const chip of root.querySelectorAll("[data-theme]")) chip.addEventListener("click", () => change({ theme: chip.dataset.theme }));
    for (const chip of root.querySelectorAll("[data-toggle]")) chip.addEventListener("click", () => change({ [chip.dataset.toggle]: !settings[chip.dataset.toggle] }));
    $(".action").addEventListener("click", () => onAction?.($(".action").dataset.kind));
    $(".pro").addEventListener("click", () => onAction?.("pro"));
    // Keys pressed in the card's own controls stay there (YouTube would take them as shortcuts).
    for (const type of ["keydown", "keyup", "keypress"]) root.addEventListener(type, (e) => e.stopPropagation());

    // Fullscreen video: the card goes into the fullscreen element, or it would be hidden.
    const follow = () => {
      const fs = document.fullscreenElement || document.webkitFullscreenElement;
      const parent = fs && fs.tagName !== "VIDEO" ? fs : document.documentElement;
      if (host.isConnected && host.parentNode !== parent) parent.appendChild(host);
      place();
    };
    document.addEventListener("fullscreenchange", follow);
    document.addEventListener("webkitfullscreenchange", follow);

    // ---------- What it shows ----------
    let lastOriginal = null;
    function setLine({ original = "", translit = "", translation = "", note = "", next = "", progress = null } = {}) {
      const o = $(".original"), t = $(".translit"), tr = $(".translation");
      if (original !== lastOriginal) {
        lastOriginal = original;
        o.textContent = original;
        o.className = `line original ${fontClass(original)}`;
        o.dir = TextKit.isRTL(original) ? "rtl" : "ltr";
        for (const el of [o, t, tr]) { el.classList.remove("change"); void el.offsetWidth; el.classList.add("change"); }
        $(".mini").textContent = translation || original;
      }
      const showTranslit = translit && TextKit.normalize(translit) !== TextKit.normalize(original) ? translit : "";
      if (t.textContent !== showTranslit) t.textContent = showTranslit;
      if (tr.textContent !== translation) {
        tr.textContent = translation;
        tr.className = `line translation ${fontClass(translation)}`;
        tr.dir = TextKit.isRTL(translation) ? "rtl" : "ltr";
        $(".mini").textContent = translation || original;
      }
      $(".note").textContent = note;
      const n = $(".next");
      if (n.textContent !== next) { n.textContent = next; n.dir = TextKit.isRTL(next) ? "rtl" : "ltr"; }
      const sweep = progress !== null;
      for (const el of [o, t]) {
        el.classList.toggle("sweep", sweep);
        el.classList.toggle("plain", !sweep);
        if (sweep) el.style.setProperty("--p", `${Math.round(progress * 1000) / 10}%`);
      }
      o.hidden = !settings.original;
      t.hidden = !settings.karaoke;
      tr.hidden = !settings.translation;
    }

    /** Changes only what's given: { subtitle?, badge?, live? }. */
    function setHeader({ subtitle, badge, live = false } = {}) {
      if (subtitle !== undefined) $(".sub").textContent = subtitle;
      if (badge !== undefined) {
        $(".badge").textContent = badge;
        $(".badge").classList.toggle("live", live);
      }
    }

    function setStatus(text = "", { busy = false, action = null } = {}) {
      $(".status .text").textContent = text;
      $(".spin").hidden = !busy;
      const a = $(".action");
      a.hidden = !action;
      if (action) { a.textContent = action.label; a.dataset.kind = action.kind; a.classList.toggle("quiet", !!action.quiet); }
      $(".status").hidden = !text && !action;
    }

    function setPlan(st) {
      if (!st) return;
      const unit = APP.unit;
      const text =
        st.kind === "pro" ? `${APP.name} Pro: unlimited ${unit.many}.`
        : st.kind === "trial" ? `Free trial: ${st.trialDaysLeft} day${st.trialDaysLeft === 1 ? "" : "s"} left, everything unlocked.`
        : APP.pricing.freePerDay !== 1
          ? (st.freeLeft > 0 ? `Free: ${APP.pricing.freePerDay} new ${unit.many} a day, ${st.freeLeft} left today.`
            : `Free: today's ${unit.many} are used. More at midnight.`)
        : st.freeLeft > 0 ? `Free: 1 new ${unit.one} a day. Today's is still yours.`
        : `Free: today's ${unit.one} is used. A new one at midnight.`;
      const listen = st.kind === "free" && st.listen?.limit ? ` Listening: ${Math.ceil(st.listen.left / 60)} of ${Math.round(st.listen.limit / 60)} min left today.` : "";
      $(".plan .text").textContent = text + listen;
      // A Stripe trial turns into the plan by itself: nothing to buy.
      $(".pro").hidden = st.kind === "pro" || !!st.subscribed;
      if (st.kind === "free" && st.trialOffer > 0 && APP.browser !== "safari") $(".pro").textContent = "Try Pro free";
    }

    return {
      host,
      root,
      show() {
        if (!host.isConnected) (document.fullscreenElement && document.fullscreenElement.tagName !== "VIDEO" ? document.fullscreenElement : document.documentElement).appendChild(host);
        applyView();
      },
      hide() { host.remove(); },
      get shown() { return host.isConnected; },
      loadView(v) { if (v) view = { ...view, ...v }; applyView(); },
      applySettings,
      setLine,
      setHeader,
      setStatus,
      setPlan,
    };
  }

  globalThis.Overlay = { create };
})();
