(async () => {
  const $ = (id) => document.getElementById(id);
  const talk = APP.mode === "talk";
  const p = APP.pricing;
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
    $("trial-note").textContent = `Your ${p.trialDays}-day free trial has started: everything is unlocked. After it, ${p.freePerDay} new ${p.freePerDay === 1 ? APP.unit.one : APP.unit.many} a day stay${p.freePerDay === 1 ? "s" : ""} free.`;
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
  async function paintPlan() {
    const st = await send({ type: "plan.status" });
    const words = planWords(st);
    $("plan-kind").textContent = words.kind;
    $("plan-text").textContent = words.text;
    $("monthly").textContent = p.monthly;
    $("yearly").textContent = p.yearly;
    $("yearly-sub").textContent = `a year: about ${p.yearlyPerMonth} a month`;
    const saving = Math.round((1 - parseFloat(p.yearly.slice(1)) / (12 * parseFloat(p.monthly.slice(1)))) * 100);
    $("save").textContent = `Save ${saving}%`;
    $("plan-rules").textContent = `Pro is unlimited on every site. Free: ${p.freePerDay} new ${p.freePerDay === 1 ? APP.unit.one : APP.unit.many} a day (it counts after 30 seconds on screen, and replays that day are free). New here? The first ${p.trialDays} days are free.`;
    $("plans").hidden = st?.kind === "pro";
    $("pro").hidden = st?.kind === "pro";
    $("pro").textContent = st?.kind === "trial" ? "Keep Pro after the trial" : "Go Pro";
  }
  $("pro").addEventListener("click", () => send({ type: "openPro" }));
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
