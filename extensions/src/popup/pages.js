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

function planWords(st) {
  const p = APP.pricing;
  if (!st) return { kind: "", text: "", button: "" };
  const price = st.plan === "monthly" ? `${p.monthly} a month` : `${p.yearly} a year`;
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
    button: `Keep Pro after it: from ${p.yearlyPerMonth}/month`,
  };
  return {
    kind: "Free",
    text: st.freeLeft > 0 ? `${p.freePerDay} new ${APP.unit.one} a day. Today's is still yours.` : `Today's free ${APP.unit.one} is used. Another at midnight.`,
    button: APP.browser === "safari" ? `Get Pro in the ${APP.name} app`
      : st.trialOffer > 0 ? `Try Pro free for ${st.trialOffer} days` : `Go Pro: unlimited for ${p.yearlyPerMonth}/month`,
  };
}
const send = (msg) => Promise.resolve(ext.runtime.sendMessage(msg)).catch(() => null);
