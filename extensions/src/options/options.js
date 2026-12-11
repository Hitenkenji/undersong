(async () => {
  const $ = (id) => document.getElementById(id);
  const talk = APP.mode === "talk";
  const p = APP.pricing;
  const freeUnits = p.freePerDay === 1 ? APP.unit.one : APP.unit.many;
  let settings = await loadSettings();

  const flash = () => { $("saved").classList.add("show"); clearTimeout(flash.t); flash.t = setTimeout(() => $("saved").classList.remove("show"), 1200); };
  const save = async (patch) => { settings = await saveSettings(patch); paint(); flash(); };

  // ---------- Welcome (first install) ----------
  if (location.hash === "#welcome") {
    $("welcome").hidden = false;
    $("welcome-text").textContent = talk
      ? "Live translated captions for talks, lectures and videos, over the page you're watching."
      : "Every song's lyrics, translated and spelled out for singing along, floating over the page you're on.";
    $("step1").textContent = talk
      ? "Open a talk or lecture on YouTube or any video site. The card opens by itself, or click the Capiche Live button."
      : "Play a song on YouTube, Spotify, SoundCloud or any music site. The card opens by itself, or click the UnderSong button.";
    $("trial-note").textContent = p.installTrialDays
      ? `Your ${p.installTrialDays}-day free trial has started: everything is unlocked. After it, ${p.freePerDay} new ${freeUnits} a day ${p.freePerDay === 1 ? "stays" : "stay"} free.`
      : APP.browser === "safari"
        ? `${p.freePerDay} new ${freeUnits} a day ${p.freePerDay === 1 ? "is" : "are"} free. Pro, unlimited, comes with the ${APP.name} app.`
        : `${p.freePerDay} new ${freeUnits} a day ${p.freePerDay === 1 ? "is" : "are"} free. Pro is unlimited, and starts with a ${p.trialDays}-day free trial.`;
  }

  // ---------- Settings ----------
  fillLanguages($("target"));
  $("target").addEventListener("change", (e) => save({ target: e.target.value }));
  if (talk) {
    $("spoken-row").hidden = false;
    fillLanguages($("spoken"));
    $("spoken").addEventListener("change", (e) => save({ spoken: e.target.value }));
  } else {
    $("lyrics-row").hidden = false;
  }
  $("layer-original").textContent = talk ? "As said" : "Original";
  $("layer-karaoke").textContent = talk ? "Latin letters" : "Karaoke";
  $("auto-hint").textContent = talk ? "On YouTube and other video sites, once a video plays." : "On YouTube (music videos), Spotify and other music sites, once a song plays.";
  for (const chip of document.querySelectorAll("[data-layer]")) chip.addEventListener("click", () => save({ [chip.dataset.layer]: !settings[chip.dataset.layer] }));
  for (const chip of document.querySelectorAll("[data-theme]")) chip.addEventListener("click", () => save({ theme: chip.dataset.theme }));
  $("scale").addEventListener("change", (e) => save({ textScale: e.target.value / 100 }));
  for (const id of ["autoStart", "communityLyrics", "listen"]) $(id).addEventListener("change", (e) => save({ [id]: e.target.checked }));

  function paint() {
    $("target").value = settings.target || defaultTargetLanguage();
    if (talk) $("spoken").value = settings.spoken || "auto";
    for (const chip of document.querySelectorAll("[data-layer]")) chip.classList.toggle("on", !!settings[chip.dataset.layer]);
    for (const chip of document.querySelectorAll("[data-theme]")) chip.classList.toggle("on", settings.theme === chip.dataset.theme);
    $("scale").value = String(Math.round(settings.textScale * 100));
    for (const id of ["autoStart", "communityLyrics", "listen"]) $(id).checked = !!settings[id];
  }
  paint();

  // ---------- Plan ----------
  // Pro is sold with Stripe's checkout (backend/src/pro.ts), except in Safari, where the
  // App Store sells it in the app.
  const sells = APP.browser !== "safari";
  let chosen = "yearly"; // as in the app: yearly first, the best value
  let watching = null;
  const state = (text) => { $("plan-state").textContent = text || ""; };

  for (const card of document.querySelectorAll("[data-plan]")) {
    card.addEventListener("click", () => { chosen = card.dataset.plan; paintPlan(); });
  }

  /** Listening to the sound (when there are no captions or lyrics) has its own allowance. */
  function listenRule(kind) {
    if (kind === "pro") return p.proListenHoursPerMonth ? `, with up to ${p.proListenHoursPerMonth} hours a month of listening to videos with no captions${talk ? "" : " or lyrics"} (fair use)` : "";
    return p.freeListenMinutesPerDay ? `, and ${p.freeListenMinutesPerDay} minutes a day of listening to videos with no captions` : "";
  }

  async function paintPlan(st) {
    st = st || (await send({ type: "plan.status" }));
    if (!st) return;
    const words = planWords(st);
    $("plan-kind").textContent = words.kind;
    $("plan-text").textContent = words.text;
    const l = priceLabels(st.prices);
    $("monthly").textContent = l.monthly;
    $("yearly").textContent = l.yearly;
    $("yearly-sub").textContent = `a year: about ${l.perMonth} a month`;
    $("save").textContent = `Save ${l.saving}%`;
    for (const card of document.querySelectorAll("[data-plan]")) {
      const on = card.dataset.plan === chosen;
      card.classList.toggle("on", on);
      card.setAttribute("aria-checked", String(on));
    }
    const has = st.kind === "pro" || st.subscribed;
    const offer = st.trialOffer || 0;
    const price = chosen === "monthly" ? `${l.monthly} a month` : `${l.yearly} a year`;
    $("buy").hidden = has;
    $("plans").hidden = !sells;
    $("pro").hidden = !sells;
    $("plan-rules").textContent = sells
      ? `Pro is unlimited on every site${listenRule("pro")}. Free: ${p.freePerDay} new ${freeUnits} a day (it counts after 30 seconds on screen, and replays that day are free)${listenRule("free")}.`
      : `In Safari, Pro comes with the ${APP.name} app on your iPhone, iPad or Mac: subscribe in the app and it unlocks here too. Free: ${p.freePerDay} new ${freeUnits} a day.`;
    $("pro").textContent = offer ? `Start ${offer}-day free trial` : `Subscribe: ${price}`;
    $("fine-print").textContent = !sells ? "" : offer
      ? `${offer} days free, then ${price}. Renews automatically: cancel any time in these settings, and you won't be charged if you cancel before the trial ends. Payment is handled by Stripe.`
      : `${price}, renews automatically. Cancel any time in these settings. Payment is handled by Stripe.`;
    $("manage").hidden = !(st.subscribed && st.key);
    $("pro-key").textContent = st.key || "";
    $("key-hint").textContent = `To unlock ${APP.name} Pro in your other browsers, enter it there (up to 10).`;
    $("portal-row").hidden = !sells;
    $("code-entry").hidden = has;
    if (has && watching) { clearInterval(watching); watching = null; state(st.kind === "trial" ? "Your free trial has started. Enjoy!" : "Pro is unlocked. Thank you!"); }
  }

  // After the checkout opens, look for the subscription every few seconds (up to 30 minutes).
  function watch() {
    clearInterval(watching);
    const until = Date.now() + 30 * 60_000;
    watching = setInterval(async () => {
      if (Date.now() > until) { clearInterval(watching); watching = null; return; }
      paintPlan(await send({ type: "pro.refresh" }));
    }, 4000);
  }

  $("pro").addEventListener("click", async () => {
    $("pro").disabled = true;
    state("Opening Stripe's checkout…");
    const reply = await send({ type: "pro.checkout", plan: chosen });
    $("pro").disabled = false;
    if (!reply || reply.error) { state(reply?.error || "Couldn't open the checkout."); return; }
    if (reply.already) { state("This browser has Pro already."); paintPlan(); return; }
    state("Finish in the checkout tab. This page unlocks Pro by itself once you've paid.");
    watch();
  });

  $("portal").addEventListener("click", async () => {
    $("portal").disabled = true;
    const reply = await send({ type: "pro.portal" });
    $("portal").disabled = false;
    state(reply?.error || "");
  });

  $("copy-key").addEventListener("click", async () => {
    await navigator.clipboard.writeText($("pro-key").textContent).catch(() => {});
    $("copy-key").textContent = "Copied";
    setTimeout(() => { $("copy-key").textContent = "Copy"; }, 1500);
  });

  $("code-use").addEventListener("click", async () => {
    const code = $("code").value.trim();
    if (!code) return;
    $("code-use").disabled = true;
    state("Checking the code…");
    const reply = await send({ type: "pro.link", key: code });
    $("code-use").disabled = false;
    if (!reply || reply.error) { state(reply?.error || "Couldn't check the code."); return; }
    state(reply.kind === "free" ? "That code's subscription has ended." : "Pro is unlocked in this browser.");
    paintPlan(reply);
  });

  // Back from Stripe's pages (checkout, or changes to the subscription): look again.
  document.addEventListener("visibilitychange", async () => {
    if (document.visibilityState === "visible") paintPlan(await send({ type: "pro.refresh" }));
  });
  // This country's prices (India, Pakistan and others have their own), then the plan.
  send({ type: "pro.prices" }).then((st) => { if (st && !st.error) paintPlan(st); });
  paintPlan();

  // ---------- Server ----------
  const { server } = await ext.storage.local.get("server");
  $("server-base").value = server?.base || "";
  $("server-token").value = server?.token || "";
  $("server-state").textContent = server?.base ? "" : APP.apiBase ? `Using ${new URL(APP.apiBase).host}` : "No server set yet.";
  $("server-save").addEventListener("click", async () => {
    const base = $("server-base").value.trim().replace(/\/+$/, "");
    const token = $("server-token").value.trim();
    if (base) {
      let origin;
      try { origin = new URL(base).origin; } catch { $("server-state").textContent = "That address doesn't look right."; return; }
      // A server other than the built-in one needs the browser's permission to reach it.
      const granted = await ext.permissions.request({ origins: [`${origin}/*`] }).catch(() => false);
      if (!granted) { $("server-state").textContent = "The browser didn't allow reaching that address."; return; }
    }
    await ext.storage.local.set({ server: base ? { base, token } : null });
    $("server-state").textContent = "Checking…";
    const check = await send({ type: "server.check" });
    $("server-state").textContent = check?.ok ? "Connected." : `Not reachable: ${check?.error || "no answer"}`;
  });

  $("privacy").addEventListener("click", (e) => { e.preventDefault(); ext.tabs.create({ url: APP.privacyUrl }); });
  $("shortcut").textContent = APP.shortcut;
  ext.storage.onChanged.addListener((changes) => { if (changes.settings) { settings = { ...DEFAULT_SETTINGS, ...changes.settings.newValue }; paint(); } if (changes.plan) paintPlan(); });
})();
