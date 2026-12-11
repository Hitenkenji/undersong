// Free tier, trial and Pro for the browser extensions: the same rules as the iPhone app
// (UndersongCore.UsagePolicy). Runs in the background so every tab sees one count.
//
// * A 3-day free trial of everything starts when the extension is installed.
// * Free: 3 new songs (UnderSong) or 1 video (Capiche) a day (APP.pricing.freePerDay).
//   Replays that day are free.
//   It's counted only after 30 s on screen, so a wrong song never uses up the day.
// * Pro (monthly or yearly) and the trial: unlimited, with a fair-use cap of 50 new a day.
(() => {
  const KEY = "plan";
  const DAY = 24 * 60 * 60 * 1000;
  const FAIR_USE = 50;

  const startOfDay = (t) => { const d = new Date(t); d.setHours(0, 0, 0, 0); return d.getTime(); };

  async function load() {
    const { [KEY]: plan } = await ext.storage.local.get(KEY);
    return plan || {};
  }
  async function save(plan) { await ext.storage.local.set({ [KEY]: plan }); }

  async function ensureTrial(now = Date.now()) {
    const plan = await load();
    if (!plan.installedAt) {
      plan.installedAt = now;
      plan.trialEndsAt = now + APP.pricing.trialDays * DAY;
      plan.uses = [];
      await save(plan);
    }
    return plan;
  }

  /** Safari inside UnderSong's iPhone, iPad or Mac app: the app's own subscription counts. */
  let native = { at: 0, pro: false };
  async function nativePro() {
    if (APP.browser !== "safari" || !ext.runtime.sendNativeMessage) return false;
    if (Date.now() - native.at < 60_000) return native.pro;
    let pro = false;
    try {
      const reply = await Promise.race([
        ext.runtime.sendNativeMessage("application.id", { action: "status" }),
        new Promise((r) => setTimeout(() => r(null), 1500)),
      ]);
      pro = reply?.isPro === true;
    } catch {}
    native = { at: Date.now(), pro };
    return pro;
  }

  async function status(now = Date.now()) {
    const plan = await ensureTrial(now);
    const today = (plan.uses || []).filter((u) => u.at >= startOfDay(now));
    const resetsAt = startOfDay(now) + DAY;
    let kind = "free";
    if (APP.tester || (plan.pro && (!plan.pro.until || plan.pro.until > now)) || (await nativePro())) kind = "pro";
    else if (plan.trialEndsAt > now) kind = "trial";
    return {
      kind,
      plan: plan.pro?.plan || null,
      trialEndsAt: plan.trialEndsAt,
      trialDaysLeft: Math.max(0, Math.ceil((plan.trialEndsAt - now) / DAY)),
      usedToday: today.length,
      freeLeft: kind === "free" ? Math.max(0, APP.pricing.freePerDay - today.length) : null,
      resetsAt,
    };
  }

  /** May `key` be shown? { allowed, replay, status }. */
  async function decide(key, now = Date.now()) {
    const plan = await ensureTrial(now);
    const st = await status(now);
    const today = (plan.uses || []).filter((u) => u.at >= startOfDay(now));
    if (today.some((u) => u.key === key)) return { allowed: true, replay: true, status: st };
    if (st.kind === "free") return { allowed: today.length < APP.pricing.freePerDay, replay: false, status: st };
    return { allowed: today.length < FAIR_USE, replay: false, status: st };
  }

  /** Records `key` as used today (after it's been on screen for 30 s). */
  async function count(key, now = Date.now()) {
    const plan = await ensureTrial(now);
    const uses = (plan.uses || []).filter((u) => u.at > now - 7 * DAY);
    if (!uses.some((u) => u.key === key && u.at >= startOfDay(now))) uses.push({ key, at: now });
    plan.uses = uses;
    await save(plan);
    return status(now);
  }

  /** Pro from the payment provider (see extensions/README.md, "Selling Pro"). */
  async function setPro(pro) {
    const plan = await ensureTrial();
    plan.pro = pro;
    await save(plan);
    return status();
  }

  globalThis.Plan = { ensureTrial, status, decide, count, setPro, COUNT_AFTER: 30 };
})();
