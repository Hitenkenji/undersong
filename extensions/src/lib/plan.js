// Free tier, trial and Pro for the browser extensions: the same rules as the iPhone app
// (UndersongCore.UsagePolicy). Runs in the background so every tab sees one count.
//
// * Free: 3 new songs (UnderSong) or 1 video (Capiche) a day (APP.pricing.freePerDay).
//   Replays that day are free.
//   It's counted only after 30 s on screen, so a wrong song never uses up the day.
// * Pro, monthly or yearly, bought with Stripe (backend/src/pro.ts). As in the app, a first
//   subscription starts with a 3-day free trial. Pro and the trial: unlimited, with a fair-use
//   cap of 50 new a day.
// * In Safari inside the iPhone, iPad or Mac app, the app's own (App Store) subscription counts.
// * A Pro code from another browser unlocks this one too.
// * Listening to the sound (a video with no captions, a song with no lyrics) costs the most to
//   run, so it has its own allowance: Pro and the trial get proListenHoursPerMonth (fair use);
//   Capiche's free tier gets freeListenMinutesPerDay on top of its video a day. Captions and
//   lyrics never count, nor do the short clips that check lyrics' timing.
(() => {
  const KEY = "plan";
  const DAY = 24 * 60 * 60 * 1000;
  const FAIR_USE = 50;
  /** Pro stays on this long past the paid period while Stripe retries a card (as the server does). */
  const GRACE = 3 * DAY;
  /** How often Pro is checked with the server while it looks fine. */
  const RECHECK = 6 * 60 * 60 * 1000;

  const startOfDay = (t) => { const d = new Date(t); d.setHours(0, 0, 0, 0); return d.getTime(); };
  const monthOf = (t) => { const d = new Date(t); return `${d.getFullYear()}-${d.getMonth() + 1}`; };
  const startOfNextMonth = (t) => { const d = new Date(t); return new Date(d.getFullYear(), d.getMonth() + 1, 1).getTime(); };

  /** Seconds of sound heard today and this month, and what's left of the allowance for `kind`. */
  function listening(plan, kind, now) {
    const l = plan.listen || {};
    const today = l.day === startOfDay(now) ? l.today || 0 : 0;
    const month = l.month === monthOf(now) ? l.monthTotal || 0 : 0;
    const paid = kind !== "free";
    const limit = paid ? (APP.pricing.proListenHoursPerMonth || 0) * 3600 : (APP.pricing.freeListenMinutesPerDay || 0) * 60;
    const used = paid ? month : today;
    return {
      per: paid ? "month" : "day",
      limit: limit || null,
      used: Math.round(used),
      left: limit ? Math.max(0, Math.round(limit - used)) : null,
      resetsAt: paid ? startOfNextMonth(now) : startOfDay(now) + DAY,
      today,
      month,
    };
  }

  async function load() {
    const { [KEY]: plan } = await ext.storage.local.get(KEY);
    return plan || {};
  }
  async function save(plan) { await ext.storage.local.set({ [KEY]: plan }); }

  /** Sets up a new install: its private id (paying links it to the subscription) and, if this
   *  build has one, a no-card trial. Named for the trial it used to start; safe to call often. */
  async function ensureTrial(now = Date.now()) {
    const plan = await load();
    let changed = false;
    if (!plan.installedAt) {
      plan.installedAt = now;
      plan.trialEndsAt = now + (APP.pricing.installTrialDays || 0) * DAY;
      plan.uses = [];
      changed = true;
    }
    if (!plan.install) {
      plan.install = crypto.randomUUID();
      changed = true;
    }
    if (changed) await save(plan);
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

  /** Is this stored subscription Pro now? The same rule as the server's isPro. */
  function subscribed(pro, now) {
    if (!pro || !["active", "trialing", "past_due"].includes(pro.status)) return false;
    return !pro.until || now <= pro.until + GRACE;
  }

  // ---------- The server ----------

  /** The background sets this: (query) => the server's /v1/pro/status reply. */
  let remote = null;
  function useServer(fn) { remote = fn; }

  let checking = null;
  /** Asks the server about this install's subscription and stores the answer. */
  async function refresh() {
    if (!remote) return (await load()).pro || null;
    if (checking) return checking;
    checking = (async () => {
      const plan = await ensureTrial();
      const reply = await remote({ install: plan.install, key: plan.pro?.key });
      if (!reply || reply.error) return plan.pro || null; // offline: keep what we knew
      const fresh = await load();
      fresh.pro = reply.status === "none" || reply.status === "other-app" ? null : {
        source: "stripe",
        status: reply.status,
        plan: reply.plan || null,
        until: reply.until || null,
        trialEnd: reply.trialEnd || null,
        cancelAtPeriodEnd: !!reply.cancelAtPeriodEnd,
        key: reply.key || fresh.pro?.key || null,
      };
      if (fresh.pro) fresh.pro.checkedAt = Date.now();
      if (typeof reply.trial === "number") fresh.offer = reply.trial;
      fresh.checkedAt = Date.now();
      if (subscribed(fresh.pro, Date.now())) delete fresh.checkoutAt;
      await save(fresh);
      return fresh.pro;
    })().finally(() => { checking = null; });
    return checking;
  }

  /** Checks with the server when the stored answer may be out of date. Waits for the answer only
   *  when it matters (a paid period has run out), never while Pro looks fine. */
  async function maybeRefresh(plan, now) {
    if (!remote) return plan;
    const since = now - (plan.checkedAt || 0);
    const live = plan.pro && ["active", "trialing", "past_due"].includes(plan.pro.status);
    // Just back from Stripe's checkout (or still there): look every few seconds.
    const pending = plan.checkoutAt && now - plan.checkoutAt < 2 * DAY && since > 5000;
    if (live && plan.pro.until && now > plan.pro.until && since > 60_000) {
      await Promise.race([refresh(), new Promise((r) => setTimeout(r, 4000))]);
      return load();
    }
    if (pending || (live && since > RECHECK)) refresh().catch(() => {});
    return plan;
  }

  // ---------- Rules ----------

  async function status(now = Date.now()) {
    let plan = await ensureTrial(now);
    plan = await maybeRefresh(plan, now);
    const today = (plan.uses || []).filter((u) => u.at >= startOfDay(now));
    const resetsAt = startOfDay(now) + DAY;
    const sub = subscribed(plan.pro, now) ? plan.pro : null;
    let kind = "free";
    let trialEndsAt = plan.trialEndsAt || 0;
    if (sub && sub.status === "trialing" && sub.trialEnd > now) { kind = "trial"; trialEndsAt = sub.trialEnd; }
    else if (APP.tester || sub || (await nativePro())) kind = "pro";
    else if (trialEndsAt > now) kind = "trial";
    return {
      kind,
      // Stripe's trial turns into the plan by itself; the no-card one just ends.
      subscribed: !!sub,
      plan: sub?.plan || null,
      renewsAt: sub && !sub.cancelAtPeriodEnd ? sub.until : null,
      endsAt: sub && sub.cancelAtPeriodEnd ? sub.until : null,
      key: sub?.key || null,
      trialEndsAt,
      trialDaysLeft: Math.max(0, Math.ceil((trialEndsAt - now) / DAY)),
      // Days of free trial a checkout would start with (the server knows if one was used).
      trialOffer: plan.offer ?? APP.pricing.trialDays,
      // Pro's prices in this country, from the server (null: the US prices this build has).
      prices: plan.prices || null,
      listen: (({ today, month, ...shown }) => shown)(listening(plan, kind, now)),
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

  /** Stores Pro as the server described it (after a Pro code is entered, say). */
  async function setPro(pro) {
    const plan = await ensureTrial();
    plan.pro = pro ? { source: "stripe", ...pro, checkedAt: Date.now() } : null;
    plan.checkedAt = Date.now();
    await save(plan);
    return status();
  }

  /** May `seconds` more of the sound be heard? Counts them if so. { allowed, kind, per, limit, left, resetsAt }. */
  async function listen(seconds, now = Date.now()) {
    const { kind } = await status(now);
    const plan = await load();
    const was = listening(plan, kind, now);
    const { today, month, ...shown } = was;
    if (was.limit && was.used >= was.limit) return { allowed: false, kind, ...shown };
    plan.listen = { day: startOfDay(now), today: today + seconds, month: monthOf(now), monthTotal: month + seconds };
    await save(plan);
    const { today: _t, month: _m, ...after } = listening(plan, kind, now);
    return { allowed: true, kind, ...after };
  }

  /** Pro's prices in this country, as /v1/pro/prices gave them. */
  async function setPrices(prices) {
    const plan = await ensureTrial();
    plan.prices = prices;
    await save(plan);
  }

  /** A checkout page was opened: look for the subscription until it shows up. */
  async function checkoutStarted(now = Date.now()) {
    const plan = await ensureTrial(now);
    plan.checkoutAt = now;
    await save(plan);
  }

  async function install() { return (await ensureTrial()).install; }

  globalThis.Plan = { ensureTrial, status, decide, count, listen, setPro, setPrices, refresh, useServer, checkoutStarted, install, COUNT_AFTER: 30 };
})();
