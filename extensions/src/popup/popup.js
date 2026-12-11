(async () => {
  const $ = (id) => document.getElementById(id);
  const talk = APP.mode === "talk";
  const [tab] = await ext.tabs.query({ active: true, currentWindow: true });
  const tabId = tab?.id;

  // ---------- This tab ----------
  async function refresh() {
    const state = tabId !== undefined ? await ext.tabs.sendMessage(tabId, { type: "state" }).catch(() => null) : null;
    const on = !!state?.enabled;
    $("dot").classList.toggle("on", on);
    $("where").textContent = on ? "Showing on this tab" : "Not showing on this tab";
    $("toggle").textContent = on ? "Hide the overlay" : "Show the overlay";
    $("title").hidden = !state?.title;
    $("title").textContent = state?.title || "";
    const source = { lyrics: "Lyrics", transcript: "Captions", track: "Captions", captions: "Live captions", audio: "From the sound" }[state?.source];
    if (source) $("title").textContent += ` · ${source}`;

    const audio = await send({ type: "tabAudio.state", tabId });
    $("listen").hidden = !audio?.supported || !on || !(state?.needsAudio || audio?.on || state?.source === "lyrics" || state?.source === "audio");
    $("listen").textContent = audio?.on ? "Stop listening to this tab" : "Listen to this tab";
    $("listen").dataset.on = audio?.on ? "1" : "";
    $("hint").textContent = state?.needsAudio && audio?.supported
      ? `This player keeps its sound to itself: "Listen to this tab" lets ${APP.name} hear it.`
      : !state ? `Works on any page with a video or song. Shortcut: ${APP.shortcut}.` : "";
  }

  $("toggle").addEventListener("click", async () => {
    if (tabId === undefined) return;
    const reply = await send({ type: "toggle", tabId });
    if (reply?.error) { $("hint").textContent = reply.error; return; }
    setTimeout(refresh, 150);
  });
  $("listen").addEventListener("click", async () => {
    const reply = await send({ type: $("listen").dataset.on ? "tabAudio.stop" : "tabAudio.start", tabId });
    if (reply?.error) $("hint").textContent = `Couldn't listen to this tab: ${reply.error}`;
    setTimeout(refresh, 200);
  });

  // ---------- Settings ----------
  const settings = await loadSettings();
  fillLanguages($("target"));
  $("target").value = settings.target || defaultTargetLanguage();
  $("target").addEventListener("change", (e) => saveSettings({ target: e.target.value }));
  if (talk) {
    $("spoken-row").hidden = false;
    fillLanguages($("spoken"));
    $("spoken").value = settings.spoken || "auto";
    $("spoken").addEventListener("change", (e) => saveSettings({ spoken: e.target.value }));
    $("karaoke-label").textContent = "Latin-letter spelling";
  }
  $("karaoke").checked = !!settings.karaoke;
  $("karaoke").addEventListener("change", (e) => saveSettings({ karaoke: e.target.checked }));

  // ---------- Plan ----------
  send({ type: "pro.prices" }); // this country's prices, for next time
  const words = planWords(await send({ type: "plan.status" }));
  $("plan-kind").textContent = words.kind;
  $("plan-text").textContent = words.text;
  $("pro").hidden = !words.button;
  $("pro").textContent = words.button;
  $("pro").addEventListener("click", () => send({ type: "openPro" }));

  $("settings").addEventListener("click", () => { ext.runtime.openOptionsPage(); window.close(); });
  $("privacy").addEventListener("click", (e) => { e.preventDefault(); ext.tabs.create({ url: APP.privacyUrl }); });
  $("shortcut").textContent = `Shortcut: ${APP.shortcut}`;
  refresh();
})();
