/**
 * Pro for the browser extensions, sold with Stripe (the iPhone and iPad apps sell it through
 * the App Store instead). Same plans as the apps: monthly or yearly, with a 3-day free trial.
 *
 * GET  /v1/pro/prices     ?app                          -> this browser's prices (regional ones in some countries)
 * POST /v1/pro/checkout   { app, plan, install }        -> { url }     a Stripe Checkout page
 * GET  /v1/pro/status     ?app&install | ?app&key       -> { pro, status, plan, until, ... }
 * POST /v1/pro/link       { app, install, key }         -> status     a Pro code from another browser
 * POST /v1/pro/portal     { app, install | key }        -> { url }     Stripe's page to cancel or change plan
 * GET  /v1/pro/done       ?app&session_id                             the page Checkout returns to
 * GET  /v1/pro/cancelled  ?app                                        the page when Checkout is left
 * POST /v1/stripe/webhook                                             Stripe's events (signed)
 *
 * Each install of an extension has a random id it keeps to itself; paying links it to the
 * subscription. The subscription also gets a Pro code (XXXX-XXXX-XXXX) to unlock the same app in
 * other browsers. Records live in the TRANSLATIONS KV namespace under "pro1:". No card details,
 * names or addresses are kept here: Stripe holds those.
 *
 * Prices: prices.json. India, Pakistan and the other regions there pay a local price in their own
 * currency (a Stripe price's currency_options); the rest pay the US price, which Stripe's Adaptive
 * Pricing can show in their currency.
 *
 * Secrets: STRIPE_SECRET_KEY and STRIPE_WEBHOOK_SECRET. Prices are found by their lookup keys
 * (undersong_pro_monthly, undersong_pro_yearly, capiche_pro_monthly, capiche_pro_yearly), which
 * backend/scripts/stripe-setup.mjs creates.
 */
import PRICES from "./prices.json" with { type: "json" };

export interface ProEnv {
  STRIPE_SECRET_KEY?: string;
  STRIPE_WEBHOOK_SECRET?: string;
  /** Days of free trial on a first subscription (default 3, as in the apps; 0 for none). */
  PRO_TRIAL_DAYS?: string;
  /** Only for tests: a stand-in for https://api.stripe.com. */
  STRIPE_API_BASE?: string;
  /** Test mode only: act as if every browser were in this country ("IN"), to try its prices. */
  PRO_TEST_COUNTRY?: string;
  TRANSLATIONS?: KVNamespace;
}

/** The API version this code reads (subscription periods are on its items from basil on). */
export const STRIPE_VERSION = "2025-03-31.basil";

export const PRO_APPS: Record<string, { name: string; accent: string }> = {
  undersong: { name: "UnderSong", accent: "lyrics, karaoke and translations for every song" },
  capiche: { name: "Capiche Live", accent: "live translated captions for every talk and video" },
};
const PLANS = ["monthly", "yearly"] as const;
type Plan = (typeof PLANS)[number];

interface SubRecord {
  app: string;
  customer: string;
  status: string;
  plan: Plan;
  /** When the paid period (or the trial) ends, in ms. */
  periodEnd: number | null;
  trialEnd: number | null;
  cancelAtPeriodEnd: boolean;
  key: string;
  /** The subscription's currency ("usd", "inr"): a Stripe customer pays in one currency. */
  currency?: string;
  updated: number;
}

const json = (data: unknown, status = 200) =>
  new Response(JSON.stringify(data), { status, headers: { "content-type": "application/json; charset=utf-8" } });

/** The routes this file answers, and whether each needs the app token (Stripe and browsers don't send it). */
export function proRoute(url: URL, method: string): { open: boolean } | null {
  const p = url.pathname;
  if (p === "/v1/stripe/webhook" && method === "POST") return { open: true };
  if ((p === "/v1/pro/done" || p === "/v1/pro/cancelled") && method === "GET") return { open: true };
  if ((p === "/v1/pro/checkout" || p === "/v1/pro/link" || p === "/v1/pro/portal") && method === "POST") return { open: false };
  if ((p === "/v1/pro/status" || p === "/v1/pro/prices") && method === "GET") return { open: false };
  return null;
}

export async function handlePro(request: Request, url: URL, env: ProEnv): Promise<Response> {
  if (!env.TRANSLATIONS) return json({ error: "Pro isn't set up on this server (no KV namespace)." }, 503);
  if (!env.STRIPE_SECRET_KEY) return json({ error: "Pro isn't set up on this server (no Stripe key)." }, 503);
  try {
    switch (url.pathname) {
      case "/v1/stripe/webhook": return await webhook(request, env);
      case "/v1/pro/done": return await done(url, env);
      case "/v1/pro/cancelled": return page(appOf(url.searchParams.get("app")), "No charge was made", "You left the checkout before paying. Nothing was charged, and you can come back to it any time from the extension's settings.", null);
      case "/v1/pro/status": return await status(url, env);
      case "/v1/pro/prices": return localPrices(request, url, env);
    }
    const body = (await request.json().catch(() => null)) as Record<string, unknown> | null;
    if (!body) return json({ error: "Body must be JSON." }, 400);
    switch (url.pathname) {
      case "/v1/pro/checkout": return await checkout(body, url, env, countryOf(request, env));
      case "/v1/pro/link": return await link(body, env);
      case "/v1/pro/portal": return await portal(body, url, env);
    }
    return json({ error: "Not found" }, 404);
  } catch (e) {
    const message = e instanceof Error ? e.message : String(e);
    console.error("pro", url.pathname, message.slice(0, 300));
    return json({ error: e instanceof StripeError ? `Stripe: ${message}` : message }, e instanceof StripeError ? 502 : 500);
  }
}

// ---------- Stripe ----------

class StripeError extends Error {}

type Params = Record<string, unknown>;

/** Stripe's form encoding: { a: { b: [1] } } -> a[b][0]=1. */
export function formEncode(params: Params, prefix = ""): string {
  const parts: string[] = [];
  for (const [k, v] of Object.entries(params)) {
    if (v === undefined || v === null) continue;
    const key = prefix ? `${prefix}[${k}]` : k;
    if (Array.isArray(v)) {
      v.forEach((item, i) => {
        if (item !== null && typeof item === "object") parts.push(formEncode(item as Params, `${key}[${i}]`));
        else parts.push(`${encodeURIComponent(`${key}[]`)}=${encodeURIComponent(String(item))}`);
      });
    } else if (typeof v === "object") {
      parts.push(formEncode(v as Params, key));
    } else {
      parts.push(`${encodeURIComponent(key)}=${encodeURIComponent(String(v))}`);
    }
  }
  return parts.filter(Boolean).join("&");
}

async function stripe(env: ProEnv, method: "GET" | "POST", path: string, params: Params = {}): Promise<any> {
  const base = (env.STRIPE_API_BASE || "https://api.stripe.com").replace(/\/+$/, "");
  const form = formEncode(params);
  const r = await fetch(`${base}${path}${method === "GET" && form ? `?${form}` : ""}`, {
    method,
    headers: {
      Authorization: `Bearer ${env.STRIPE_SECRET_KEY!.trim()}`,
      "Stripe-Version": STRIPE_VERSION,
      ...(method === "POST" ? { "Content-Type": "application/x-www-form-urlencoded" } : {}),
    },
    body: method === "POST" ? form : undefined,
  });
  const data: any = await r.json().catch(() => ({}));
  if (!r.ok) throw new StripeError(data?.error?.message || `HTTP ${r.status}`);
  return data;
}

const priceIds = new Map<string, { id: string; at: number }>();
async function priceFor(env: ProEnv, app: string, plan: Plan): Promise<string> {
  const lookup = `${app}_pro_${plan}`;
  const hit = priceIds.get(lookup);
  if (hit && Date.now() - hit.at < 10 * 60_000) return hit.id;
  const found = await stripe(env, "GET", "/v1/prices", { lookup_keys: [lookup], active: true, limit: 1 });
  const id = found?.data?.[0]?.id;
  if (!id) throw new Error(`No Stripe price with the lookup key ${lookup}. Run backend/scripts/stripe-setup.mjs.`);
  priceIds.set(lookup, { id, at: Date.now() });
  return id;
}

const portalConfigs = new Map<string, { id: string | null; at: number }>();
/** The portal setup stripe-setup.mjs made for this app (it only offers that app's prices). */
async function portalConfigFor(env: ProEnv, app: string): Promise<string | null> {
  const hit = portalConfigs.get(app);
  if (hit && Date.now() - hit.at < 10 * 60_000) return hit.id;
  const list = await stripe(env, "GET", "/v1/billing_portal/configurations", { active: true, limit: 100 });
  const id = (list?.data as any[] | undefined)?.find((c) => c?.metadata?.app === app)?.id ?? null;
  portalConfigs.set(app, { id, at: Date.now() });
  return id;
}

// ---------- Prices ----------

interface Region { name: string; countries: string[]; currency: string; monthly: number; yearly: number }
const BASE = PRICES.base;
const REGIONS = PRICES.regions as Region[];

/** The region a country pays a local price in, or null for the base (US) price. */
export function regionFor(country: string | null | undefined): Region | null {
  const c = String(country || "").toUpperCase();
  return REGIONS.find((r) => r.countries.includes(c)) ?? null;
}

/** Where the browser is, as Cloudflare sees it (or the test country, in test mode). */
function countryOf(request: Request, env: ProEnv): string | null {
  if (env.PRO_TEST_COUNTRY && env.STRIPE_SECRET_KEY?.trim().startsWith("sk_test_")) return env.PRO_TEST_COUNTRY.toUpperCase();
  const c = (request as Request & { cf?: { country?: string } }).cf?.country;
  return typeof c === "string" && /^[A-Z]{2}$/.test(c) ? c : null;
}

/** Stripe's currency_options for a price: every regional currency's amount. */
export function currencyOptions(plan: Plan): Record<string, { unit_amount: number }> {
  return Object.fromEntries(REGIONS.map((r) => [r.currency, { unit_amount: r[plan] }]));
}

function localPrices(request: Request, url: URL, env: ProEnv): Response {
  if (!validApp(url.searchParams.get("app"))) return json({ error: "Unknown app." }, 400);
  const country = countryOf(request, env);
  const region = regionFor(country);
  const p = region ?? { ...BASE, name: null };
  return json({ country, region: region?.name ?? null, currency: p.currency, monthly: p.monthly, yearly: p.yearly, trialDays: Number(env.PRO_TRIAL_DAYS ?? 3) });
}

// ---------- Records ----------

const INSTALL = /^[A-Za-z0-9-]{16,64}$/;
/** Browsers one Pro code can be entered in. */
const MAX_BROWSERS = 10;
const KEY_LETTERS = "ABCDEFGHJKMNPQRSTUVWXYZ23456789";

function formatKey(bytes: Uint8Array): string {
  const letters = [...bytes.slice(0, 12)].map((b) => KEY_LETTERS[b % KEY_LETTERS.length]).join("");
  return `${letters.slice(0, 4)}-${letters.slice(4, 8)}-${letters.slice(8, 12)}`;
}

export function newKey(): string {
  return formatKey(crypto.getRandomValues(new Uint8Array(12)));
}

/** A subscription's Pro code: the same however often it's made (the webhook and the page
 *  Checkout returns to can save a new subscription at the same moment), and unguessable. */
export async function keyFor(subId: string, secret: string): Promise<string> {
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(`pro-code:${secret}`), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return formatKey(new Uint8Array(await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(subId))));
}

/** "abcd efgh-ijkl" -> "ABCD-EFGH-IJKL" (null if it isn't a Pro code's shape). */
export function normalizeKey(raw: unknown): string | null {
  const s = String(raw ?? "").toUpperCase().replace(/[^A-Z0-9]/g, "");
  return s.length === 12 ? `${s.slice(0, 4)}-${s.slice(4, 8)}-${s.slice(8, 12)}` : null;
}

const appOf = (v: unknown): string => (typeof v === "string" && v in PRO_APPS ? v : "undersong");
const validApp = (v: unknown): v is string => typeof v === "string" && v in PRO_APPS;

async function getRecord(env: ProEnv, sub: string): Promise<SubRecord | null> {
  return (await env.TRANSLATIONS!.get(`pro1:sub:${sub}`, "json")) as SubRecord | null;
}

/** Saves what Stripe says about a subscription, keeping (or making) its Pro code. */
async function saveSubscription(env: ProEnv, sub: any, appHint?: string): Promise<SubRecord & { id: string }> {
  const prev = await getRecord(env, sub.id);
  const item = sub.items?.data?.[0];
  const seconds = item?.current_period_end ?? sub.current_period_end ?? null;
  const record: SubRecord = {
    app: prev?.app || (validApp(sub.metadata?.app) ? sub.metadata.app : appOf(appHint)),
    customer: typeof sub.customer === "string" ? sub.customer : sub.customer?.id ?? prev?.customer ?? "",
    status: String(sub.status || prev?.status || "incomplete"),
    plan: item?.price?.recurring?.interval === "year" ? "yearly" : "monthly",
    periodEnd: typeof seconds === "number" ? seconds * 1000 : prev?.periodEnd ?? null,
    trialEnd: typeof sub.trial_end === "number" ? sub.trial_end * 1000 : null,
    cancelAtPeriodEnd: !!sub.cancel_at_period_end || typeof sub.cancel_at === "number",
    key: prev?.key || (await keyFor(sub.id, env.STRIPE_SECRET_KEY || "")),
    currency: typeof sub.currency === "string" ? sub.currency : prev?.currency,
    updated: Date.now(),
  };
  await env.TRANSLATIONS!.put(`pro1:sub:${sub.id}`, JSON.stringify(record));
  if (!prev?.key) await env.TRANSLATIONS!.put(`pro1:key:${record.key}`, sub.id);
  const install = sub.metadata?.install;
  if (typeof install === "string" && INSTALL.test(install)) {
    await env.TRANSLATIONS!.put(`pro1:install:${record.app}:${install}`, sub.id);
    if (record.trialEnd) await env.TRANSLATIONS!.put(`pro1:trial:${record.app}:${install}`, "1", { expirationTtl: 60 * 60 * 24 * 400 });
  }
  return { ...record, id: sub.id };
}

/** Pro while Stripe says active or trialing, and for a few days past due while it retries the card. */
export function isPro(r: SubRecord | null, now = Date.now()): boolean {
  if (!r) return false;
  const grace = 3 * 24 * 3600 * 1000;
  if (r.periodEnd && now > r.periodEnd + grace) return false;
  return r.status === "active" || r.status === "trialing" || r.status === "past_due";
}

function view(r: SubRecord | null, withKey: boolean) {
  if (!r) return { pro: false, status: "none" };
  return {
    pro: isPro(r),
    status: r.status,
    plan: r.plan,
    until: r.periodEnd,
    trialEnd: r.status === "trialing" ? r.trialEnd : null,
    cancelAtPeriodEnd: r.cancelAtPeriodEnd,
    ...(withKey ? { key: r.key } : {}),
  };
}

async function subFor(env: ProEnv, app: string, install: unknown, key: unknown): Promise<string | null> {
  const k = normalizeKey(key);
  if (k) {
    const sub = await env.TRANSLATIONS!.get(`pro1:key:${k}`);
    if (sub) return sub;
  }
  if (typeof install === "string" && INSTALL.test(install)) return env.TRANSLATIONS!.get(`pro1:install:${app}:${install}`);
  return null;
}

// ---------- Routes ----------

async function checkout(body: Params, url: URL, env: ProEnv, country: string | null): Promise<Response> {
  const app = body.app, plan = body.plan as Plan, install = body.install;
  if (!validApp(app)) return json({ error: "Unknown app." }, 400);
  if (!PLANS.includes(plan)) return json({ error: "plan must be monthly or yearly." }, 400);
  if (typeof install !== "string" || !INSTALL.test(install)) return json({ error: "Bad install id." }, 400);
  const existing = await subFor(env, app, install, null);
  const record = existing ? await getRecord(env, existing) : null;
  if (isPro(record)) return json({ error: "This browser already has Pro.", pro: true }, 409);
  // The free trial is for a first subscription only.
  const trialDays = Number(env.PRO_TRIAL_DAYS ?? 3);
  const triedBefore = !!record || !!(await env.TRANSLATIONS!.get(`pro1:trial:${app}:${install}`));
  const trial = trialDays > 0 && !triedBefore ? Math.min(Math.round(trialDays), 730) : 0;
  const origin = url.origin;
  const session = await stripe(env, "POST", "/v1/checkout/sessions", {
    mode: "subscription",
    // Someone coming back after cancelling keeps their Stripe customer (and card, and invoices),
    // and so their currency. Otherwise a regional price is charged in the currency it was shown
    // in; elsewhere Stripe picks (Adaptive Pricing, when it's on, shows the local currency).
    ...(record?.customer ? { customer: record.customer } : {}),
    ...(record?.currency ? { currency: record.currency } : regionFor(country) ? { currency: regionFor(country)!.currency } : {}),
    line_items: [{ price: await priceFor(env, app, plan), quantity: 1 }],
    success_url: `${origin}/v1/pro/done?app=${app}&session_id={CHECKOUT_SESSION_ID}`,
    cancel_url: `${origin}/v1/pro/cancelled?app=${app}`,
    client_reference_id: install,
    allow_promotion_codes: true,
    metadata: { app, install },
    subscription_data: {
      metadata: { app, install },
      ...(trial ? { trial_period_days: trial } : {}),
    },
  });
  return json({ url: session.url, trial });
}

async function status(url: URL, env: ProEnv): Promise<Response> {
  const app = url.searchParams.get("app");
  if (!validApp(app)) return json({ error: "Unknown app." }, 400);
  const sub = await subFor(env, app, url.searchParams.get("install"), url.searchParams.get("key"));
  let record = sub ? await getRecord(env, sub) : null;
  if (record && record.app !== app) return json({ pro: false, status: "other-app" });
  // The period ended and no webhook said it renewed: ask Stripe (at most once an hour).
  if (sub && record && record.periodEnd && Date.now() > record.periodEnd && Date.now() - record.updated > 3600_000 && record.status !== "canceled") {
    record = await saveSubscription(env, await stripe(env, "GET", `/v1/subscriptions/${sub}`));
  }
  // The trial this install would get at checkout (a first subscription only).
  const install = url.searchParams.get("install");
  const days = Number(env.PRO_TRIAL_DAYS ?? 3);
  const used = !!record || !install || !INSTALL.test(install) || !!(await env.TRANSLATIONS!.get(`pro1:trial:${app}:${install}`));
  return json({ ...view(record, true), trial: days > 0 && !used ? Math.round(days) : 0 });
}

async function link(body: Params, env: ProEnv): Promise<Response> {
  const app = body.app;
  if (!validApp(app)) return json({ error: "Unknown app." }, 400);
  const key = normalizeKey(body.key);
  if (!key) return json({ error: "That isn't a Pro code (it looks like XXXX-XXXX-XXXX)." }, 400);
  const sub = await env.TRANSLATIONS!.get(`pro1:key:${key}`);
  const record = sub ? await getRecord(env, sub) : null;
  if (!record) return json({ error: "No subscription has that Pro code." }, 404);
  if (record.app !== app) return json({ error: `That code is for ${PRO_APPS[record.app]?.name ?? "another app"}.` }, 409);
  if (typeof body.install === "string" && INSTALL.test(body.install)) {
    // One subscription unlocks a person's own browsers, not a whole office: up to MAX_BROWSERS.
    const listKey = `pro1:browsers:${sub}`;
    const browsers = ((await env.TRANSLATIONS!.get(listKey, "json")) as string[] | null) ?? [];
    if (!browsers.includes(body.install)) {
      if (browsers.length >= MAX_BROWSERS) return json({ error: `This Pro code is already in use in ${MAX_BROWSERS} browsers.` }, 429);
      browsers.push(body.install);
      await env.TRANSLATIONS!.put(listKey, JSON.stringify(browsers));
    }
    await env.TRANSLATIONS!.put(`pro1:install:${app}:${body.install}`, sub!);
  }
  return json(view(record, true));
}

async function portal(body: Params, url: URL, env: ProEnv): Promise<Response> {
  const app = body.app;
  if (!validApp(app)) return json({ error: "Unknown app." }, 400);
  const sub = await subFor(env, app, body.install, body.key);
  const record = sub ? await getRecord(env, sub) : null;
  if (!record?.customer) return json({ error: "No subscription found for this browser." }, 404);
  const session = await stripe(env, "POST", "/v1/billing_portal/sessions", {
    customer: record.customer,
    configuration: (await portalConfigFor(env, app)) ?? undefined,
    return_url: `${url.origin}/v1/pro/done?app=${app}&portal=1`,
  });
  return json({ url: session.url });
}

/** Checkout comes back here: the subscription is linked now, before the webhook arrives. */
async function done(url: URL, env: ProEnv): Promise<Response> {
  const app = appOf(url.searchParams.get("app"));
  const name = PRO_APPS[app].name;
  if (url.searchParams.get("portal")) return page(app, "All set", `Your changes are saved. You can close this tab and go back to ${name}.`, null);
  const id = url.searchParams.get("session_id") || "";
  if (!/^cs_[A-Za-z0-9_]+$/.test(id)) return page(app, "Something's missing", "This page needs the link Stripe sends you back with.", null, 400);
  const session = await stripe(env, "GET", `/v1/checkout/sessions/${id}`, { expand: ["subscription"] });
  const sub = session?.subscription;
  if (session?.status !== "complete" || !sub || typeof sub !== "object") {
    return page(app, "Not finished yet", "Stripe hasn't confirmed this payment yet. Give it a minute, then open the extension's settings.", null, 202);
  }
  const record = await saveSubscription(env, { ...sub, metadata: { ...session.metadata, ...sub.metadata } }, app);
  const trial = record.status === "trialing" && record.trialEnd;
  const until = trial ? new Date(record.trialEnd!).toLocaleDateString("en-US", { month: "long", day: "numeric", year: "numeric", timeZone: "UTC" }) : "";
  const words = trial
    ? `${name} Pro is unlocked, free until ${until}. Nothing is charged before then, and you can cancel any time in the extension's settings.`
    : `${name} Pro is unlocked: ${PRO_APPS[app].accent}. Thank you!`;
  return page(app, trial ? "Your trial has started" : "You're Pro", `${words} Go back to your tab: the extension unlocks by itself within a few seconds.`, record.key);
}

// ---------- Webhook ----------

const encoder = new TextEncoder();

/** Checks Stripe's signature: t=<unix>,v1=<hex HMAC-SHA256 of "t.payload">, within 5 minutes. */
export async function verifyStripeSignature(payload: string, header: string | null, secret: string, now = Date.now()): Promise<boolean> {
  if (!header) return false;
  const parts = header.split(",").map((p) => p.trim().split("="));
  const t = parts.find(([k]) => k === "t")?.[1];
  const signatures = parts.filter(([k]) => k === "v1").map(([, v]) => v);
  if (!t || !signatures.length || Math.abs(now / 1000 - Number(t)) > 300) return false;
  const key = await crypto.subtle.importKey("raw", encoder.encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const mac = new Uint8Array(await crypto.subtle.sign("HMAC", key, encoder.encode(`${t}.${payload}`)));
  const expected = [...mac].map((b) => b.toString(16).padStart(2, "0")).join("");
  return signatures.some((s) => {
    if (s.length !== expected.length) return false;
    let diff = 0;
    for (let i = 0; i < s.length; i++) diff |= s.charCodeAt(i) ^ expected.charCodeAt(i);
    return diff === 0;
  });
}

async function webhook(request: Request, env: ProEnv): Promise<Response> {
  if (!env.STRIPE_WEBHOOK_SECRET) return json({ error: "No webhook secret set." }, 503);
  const payload = await request.text();
  if (!(await verifyStripeSignature(payload, request.headers.get("stripe-signature"), env.STRIPE_WEBHOOK_SECRET.trim()))) {
    return json({ error: "Bad signature." }, 400);
  }
  const event = JSON.parse(payload);
  const object = event?.data?.object;
  let id: string | null = null, extra: Params = {};
  if (event?.type === "checkout.session.completed") {
    if (object?.mode === "subscription" && typeof object.subscription === "string") {
      id = object.subscription;
      extra = object.metadata || {};
    }
  } else if (typeof event?.type === "string" && event.type.startsWith("customer.subscription.") && typeof object?.id === "string") {
    id = object.id;
  }
  if (!id || !/^sub_[A-Za-z0-9]+$/.test(id)) return json({ received: true });
  // Events can arrive late or out of order, so save what Stripe says now, not what the event said then.
  const sub = await stripe(env, "GET", `/v1/subscriptions/${id}`);
  const metadata = { ...extra, ...sub.metadata };
  // Not one of these apps' subscriptions (the Stripe account may sell other things too).
  if (!validApp(metadata.app) && !(await getRecord(env, id))) return json({ received: true, ignored: true });
  await saveSubscription(env, { ...sub, metadata });
  return json({ received: true });
}

// ---------- Pages ----------

const escape = (s: string) => s.replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]!);

function page(app: string, title: string, text: string, key: string | null, status = 200): Response {
  const name = PRO_APPS[app]?.name ?? "UnderSong";
  const html = `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>${escape(title)} · ${escape(name)}</title>
<style>
body{margin:0;min-height:100vh;display:grid;place-items:center;font:16px/1.5 -apple-system,BlinkMacSystemFont,"Segoe UI",system-ui,sans-serif;color:#f8f2eb;
background:radial-gradient(90% 60% at 0 0,rgba(255,168,61,.16),transparent 60%),radial-gradient(90% 60% at 100% 100%,rgba(242,92,133,.18),transparent 60%),linear-gradient(170deg,#120f29,#241f52 55%,#3d2966)}
main{max-width:460px;margin:24px;padding:32px;border-radius:24px;background:rgba(255,255,255,.06);border:1px solid rgba(255,255,255,.1);text-align:center}
h1{margin:0 0 6px;font-size:28px;letter-spacing:-.02em}.brand{font-weight:800;background:linear-gradient(90deg,#ffa83d,#f25c85);-webkit-background-clip:text;background-clip:text;color:transparent}
p{color:rgba(248,242,235,.75);margin:10px 0}.code{margin:22px 0 6px;padding:14px;border-radius:14px;background:rgba(0,0,0,.25);font:700 24px/1 ui-monospace,Menlo,monospace;letter-spacing:.08em}
small{color:rgba(248,242,235,.5)}button{margin-top:10px;border:0;border-radius:99px;padding:9px 18px;font-weight:700;background:linear-gradient(90deg,#ffa83d,#f25c85);color:#1a1230;cursor:pointer}
</style></head><body><main><div class="brand">${escape(name)}</div><h1>${escape(title)}</h1><p>${escape(text)}</p>
${key ? `<div class="code" id="code">${escape(key)}</div><small>Your Pro code. Enter it in ${escape(name)}'s settings to unlock Pro in your other browsers.</small><br>
<button onclick="navigator.clipboard.writeText(document.getElementById('code').textContent).then(()=>this.textContent='Copied')">Copy code</button>` : ""}
</main></body></html>`;
  return new Response(html, { status, headers: { "content-type": "text/html; charset=utf-8", "cache-control": "no-store" } });
}
