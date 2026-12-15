// Shared by the popup and the settings page: the app's own words, and the listener's settings.
for (const el of document.querySelectorAll("[data-app]")) el.textContent = APP[el.dataset.app];
document.title = APP.name;

async function loadSettings() {
  const { settings } = await ext.storage.local.get("settings");
  return { ...DEFAULT_SETTINGS, ...settings };
}
async function saveSettings(patch) {
  const next = { ...(await loadSettings()), ...patch };
  await ext.storage.local.set({ settings: next });
  return next;
}
function fillLanguages(select, extra = []) {
  for (const l of LANGUAGES) {
    const o = document.createElement("option");
    o.value = l.code;
    o.textContent = l.native === l.name ? l.name : `${l.name} · ${l.native}`;
    select.appendChild(o);
  }
  for (const [value, label] of extra) {
    const o = document.createElement("option");
    o.value = value;
    o.textContent = label;
    select.prepend(o);
  }
}
const day = (t) => new Date(t).toLocaleDateString(undefined, { month: "short", day: "numeric" });

/** An amount in a currency's minor units, as people there write it: $4.99, ₹149, Rs 2,999. */
function money(minor, currency, whole = minor % 100 === 0) {
  try {
    return new Intl.NumberFormat(undefined, { style: "currency", currency: currency.toUpperCase(), currencyDisplay: "narrowSymbol", minimumFractionDigits: whole ? 0 : 2, maximumFractionDigits: whole ? 0 : 2 }).format(minor / 100);
  } catch {
    return `${(minor / 100).toFixed(whole ? 0 : 2)} ${currency.toUpperCase()}`;
  }
}

/** Pro's prices here: the server's for this country (regional ones in India, Pakistan and the
 *  rest), or the US prices this build came with. */
function priceLabels(prices) {
  const p = APP.pricing;
  if (!prices?.currency) {
    const m = parseFloat(p.monthly.replace(/[^0-9.]/g, "")), y = parseFloat(p.yearly.replace(/[^0-9.]/g, ""));
    return { monthly: p.monthly, yearly: p.yearly, perMonth: p.yearlyPerMonth, saving: Math.round((1 - y / (12 * m)) * 100) };
  }
  const whole = prices.monthly % 100 === 0;
  const perMonth = whole ? Math.round(prices.yearly / 1200) * 100 : Math.round(prices.yearly / 12);
  return {
    monthly: money(prices.monthly, prices.currency),
    yearly: money(prices.yearly, prices.currency),
    perMonth: money(perMonth, prices.currency, whole),
    saving: Math.round((1 - prices.yearly / (12 * prices.monthly)) * 100),
  };
}

function planWords(st) {
  const p = APP.pricing;
  if (!st) return { kind: "", text: "", button: "" };
  const l = priceLabels(st.prices);
  const price = st.plan === "monthly" ? `${l.monthly} a month` : `${l.yearly} a year`;
  if (st.kind === "trial" && st.subscribed) return {
    kind: "Free trial",
    text: st.endsAt
      ? `Pro until ${day(st.trialEndsAt)}. It's cancelled, so nothing will be charged.`
      : `Pro, free until ${day(st.trialEndsAt)}. Then ${price}, unless you cancel before.`,
    button: "",
  };
  if (st.kind === "pro") return {
    kind: "Pro",
    text: st.subscribed
      ? st.endsAt ? `Unlimited ${APP.unit.many} until ${day(st.endsAt)} (cancelled).` : `Unlimited ${APP.unit.many}. ${st.plan === "monthly" ? "Monthly" : "Yearly"}${st.renewsAt ? `, renews ${day(st.renewsAt)}` : ""}.`
      : `Unlimited ${APP.unit.many}. Thank you!`,
    button: "",
  };
  if (st.kind === "trial") return {
    kind: "Free trial",
    text: `${st.trialDaysLeft} day${st.trialDaysLeft === 1 ? "" : "s"} left with everything unlocked.`,
    button: `Keep Pro after it: from ${l.perMonth}/month`,
  };
  return {
    kind: "Free",
    text: p.freePerDay !== 1
      ? (st.freeLeft > 0 ? `${p.freePerDay} new ${APP.unit.many} a day, ${st.freeLeft} left today.` : `Today's free ${APP.unit.many} are used. More at midnight.`)
      : st.freeLeft > 0 ? `1 new ${APP.unit.one} a day. Today's is still yours.` : `Today's free ${APP.unit.one} is used. Another at midnight.`,
    button: APP.browser === "safari" ? `Get Pro in the ${APP.name} app`
      : st.trialOffer > 0 ? `Try Pro free for ${st.trialOffer} days` : `Go Pro: unlimited for ${l.perMonth}/month`,
  };
}
const send = (msg) => Promise.resolve(ext.runtime.sendMessage(msg)).catch(() => null);
