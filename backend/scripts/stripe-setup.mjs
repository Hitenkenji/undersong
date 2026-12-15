#!/usr/bin/env node
/**
 * Sets up Stripe for the browser extensions' Pro plans. Safe to run again: it finds what
 * already exists and only adds what's missing.
 *
 *   STRIPE_SECRET_KEY=sk_test_... node backend/scripts/stripe-setup.mjs https://undersong-api.<you>.workers.dev
 *
 * It makes, for UnderSong and for Capiche Live:
 *   - a product ("UnderSong Pro", "Capiche Live Pro")
 *   - a monthly and a yearly price, at the prices in backend/src/prices.json (US dollars, and
 *     the regional prices in India, Pakistan and the rest, in their currencies), with the lookup
 *     keys the Worker looks for (undersong_pro_monthly, undersong_pro_yearly, capiche_pro_...)
 *   - a customer portal setup, so people can cancel, switch monthly/yearly, change card and
 *     see invoices (only between that app's own two prices)
 * and one webhook endpoint, <worker>/v1/stripe/webhook, whose signing secret it prints once:
 * store it with  npx wrangler secret put STRIPE_WEBHOOK_SECRET
 *
 * Flags:
 *   --live          allow a live key (sk_live_/rk_live_); test keys only without it
 *   --new-webhook   delete the existing webhook endpoint and make a new one (a new secret)
 */
import { APPS } from "../../extensions/apps.mjs";
import PRICES from "../src/prices.json" with { type: "json" };

const VERSION = "2025-03-31.basil"; // keep in step with STRIPE_VERSION in backend/src/pro.ts
const EVENTS = [
  "checkout.session.completed",
  "customer.subscription.created",
  "customer.subscription.updated",
  "customer.subscription.deleted",
  "customer.subscription.paused",
  "customer.subscription.resumed",
];

const args = process.argv.slice(2);
const flags = new Set(args.filter((a) => a.startsWith("--")));
const base = args.find((a) => !a.startsWith("--"));
const key = (process.env.STRIPE_SECRET_KEY || "").trim();
const API = (process.env.STRIPE_API_BASE || "https://api.stripe.com").replace(/\/+$/, "");

function fail(message) {
  console.error(`\n${message}\n`);
  process.exit(1);
}

if (!key) fail("Set STRIPE_SECRET_KEY first, e.g.  STRIPE_SECRET_KEY=sk_test_... node backend/scripts/stripe-setup.mjs https://<your worker>");
if (/^(sk|rk)_live_/.test(key) && !flags.has("--live")) fail("That's a live key. Use the test key (sk_test_...) until you're ready, or add --live.");
// (http only for a Worker on this computer: `npx wrangler dev`, or the tests.)
if (!base || !/^(https:\/\/[^/]+|http:\/\/(localhost|127\.0\.0\.1)(:\d+)?(\/|$))/.test(base)) fail("Give the Worker's https URL, e.g.  https://undersong-api.<you>.workers.dev");
const worker = base.replace(/\/+$/, "");

function encode(params, prefix = "") {
  const parts = [];
  for (const [k, v] of Object.entries(params)) {
    if (v === undefined || v === null) continue;
    const name = prefix ? `${prefix}[${k}]` : k;
    if (Array.isArray(v)) {
      v.forEach((item, i) => parts.push(item !== null && typeof item === "object" ? encode(item, `${name}[${i}]`) : `${encodeURIComponent(`${name}[]`)}=${encodeURIComponent(String(item))}`));
    } else if (typeof v === "object") parts.push(encode(v, name));
    else parts.push(`${encodeURIComponent(name)}=${encodeURIComponent(String(v))}`);
  }
  return parts.filter(Boolean).join("&");
}

async function stripe(method, path, params = {}, { allow404 = false } = {}) {
  const form = encode(params);
  const r = await fetch(`${API}${path}${method !== "POST" && form ? `?${form}` : ""}`, {
    method,
    headers: {
      Authorization: `Bearer ${key}`,
      "Stripe-Version": VERSION,
      ...(method === "POST" ? { "Content-Type": "application/x-www-form-urlencoded" } : {}),
    },
    body: method === "POST" ? form : undefined,
  });
  const data = await r.json().catch(() => ({}));
  if (r.status === 404 && allow404) return null;
  if (!r.ok) fail(`Stripe said (${method} ${path}): ${data?.error?.message || `HTTP ${r.status}`}`);
  return data;
}

/** The regional prices, as a Stripe price's currency_options. */
const optionsFor = (plan) => Object.fromEntries(PRICES.regions.map((r) => [r.currency, { unit_amount: r[plan] }]));
/** Whether a price Stripe has already matches the table (amount, currency, interval, regions). */
function matches(found, plan, interval) {
  if (!found?.active || found.currency !== PRICES.base.currency || found.unit_amount !== PRICES.base[plan] || found.recurring?.interval !== interval) return false;
  const want = optionsFor(plan);
  const have = Object.fromEntries(Object.entries(found.currency_options || {}).filter(([c]) => c !== found.currency));
  return Object.keys(want).length === Object.keys(have).length && Object.entries(want).every(([c, o]) => have[c]?.unit_amount === o.unit_amount);
}
const shown = (amount, currency) => `${(amount / 100).toFixed(2)} ${currency.toUpperCase()}`;

const mode = /_test_/.test(key) ? "test mode" : "LIVE mode";
console.log(`Setting up Stripe (${mode}) for ${worker}\n`);

for (const app of Object.values(APPS)) {
  const productId = `${app.id}_pro`;
  let product = await stripe("GET", `/v1/products/${productId}`, {}, { allow404: true });
  if (!product) {
    product = await stripe("POST", "/v1/products", {
      id: productId,
      name: `${app.name} Pro`,
      description: `Unlimited ${app.mode === "song" ? "songs" : "talks and videos"} in the ${app.name} browser extension.`,
      statement_descriptor: `${app.name} Pro`.toUpperCase().slice(0, 22),
      metadata: { app: app.id },
    });
    console.log(`+ product   ${product.name} (${product.id})`);
  } else {
    console.log(`= product   ${product.name} (${product.id})`);
  }

  const priceIds = [];
  for (const [plan, interval] of [["monthly", "month"], ["yearly", "year"]]) {
    const lookup = `${app.id}_pro_${plan}`;
    const amount = PRICES.base[plan];
    const regions = `, ${PRICES.regions.length} regional prices`;
    const found = (await stripe("GET", "/v1/prices", { lookup_keys: [lookup], limit: 1, expand: ["data.currency_options"] })).data?.[0];
    if (matches(found, plan, interval)) {
      console.log(`= price     ${lookup}  ${shown(amount, PRICES.base.currency)}/${interval}${regions} (${found.id})`);
      priceIds.push(found.id);
      continue;
    }
    // Prices can't change in Stripe: make a new one and move the lookup key to it. People
    // already subscribed stay on the old price until they change plan.
    const price = await stripe("POST", "/v1/prices", {
      product: product.id,
      currency: PRICES.base.currency,
      unit_amount: amount,
      currency_options: optionsFor(plan),
      recurring: { interval },
      lookup_key: lookup,
      transfer_lookup_key: true,
      nickname: `${app.name} Pro ${plan}`,
      metadata: { app: app.id, plan },
    });
    if (found?.active) await stripe("POST", `/v1/prices/${found.id}`, { active: false });
    console.log(`+ price     ${lookup}  ${shown(amount, PRICES.base.currency)}/${interval}${regions} (${price.id})${found ? `, replacing ${found.id}` : ""}`);
    priceIds.push(price.id);
  }

  // The portal: one setup per app, so a subscriber can only switch between that app's prices.
  const features = {
    customer_update: { enabled: true, allowed_updates: ["email"] },
    invoice_history: { enabled: true },
    payment_method_update: { enabled: true },
    subscription_cancel: {
      enabled: true,
      mode: "at_period_end",
      cancellation_reason: { enabled: true, options: ["too_expensive", "missing_features", "switched_service", "unused", "other"] },
    },
    subscription_update: {
      enabled: true,
      default_allowed_updates: ["price"],
      proration_behavior: "create_prorations",
      products: [{ product: product.id, prices: priceIds }],
    },
  };
  const configs = (await stripe("GET", "/v1/billing_portal/configurations", { active: true, limit: 100 })).data || [];
  const existing = configs.find((c) => c.metadata?.app === app.id);
  const body = {
    business_profile: { headline: `${app.name} Pro`, privacy_policy_url: app.privacyUrl },
    features,
    metadata: { app: app.id },
  };
  if (existing) {
    await stripe("POST", `/v1/billing_portal/configurations/${existing.id}`, body);
    console.log(`= portal    ${app.name} (${existing.id}), updated`);
  } else {
    const made = await stripe("POST", "/v1/billing_portal/configurations", { ...body, name: `${app.name} Pro` });
    console.log(`+ portal    ${app.name} (${made.id})`);
  }
  console.log("");
}

// One webhook endpoint for both apps.
const url = `${worker}/v1/stripe/webhook`;
const endpoints = (await stripe("GET", "/v1/webhook_endpoints", { limit: 100 })).data || [];
const current = endpoints.find((e) => e.url === url);
if (current && flags.has("--new-webhook")) {
  await stripe("DELETE", `/v1/webhook_endpoints/${current.id}`);
  console.log(`- webhook   ${url} (${current.id}), deleted`);
}
if (current && !flags.has("--new-webhook")) {
  await stripe("POST", `/v1/webhook_endpoints/${current.id}`, { enabled_events: EVENTS, disabled: false });
  console.log(`= webhook   ${url} (${current.id})`);
  console.log("\nThe webhook already existed, so Stripe won't show its signing secret again. If you didn't");
  console.log("save it with `npx wrangler secret put STRIPE_WEBHOOK_SECRET`, run this again with --new-webhook.");
} else {
  const made = await stripe("POST", "/v1/webhook_endpoints", {
    url,
    enabled_events: EVENTS,
    api_version: VERSION,
    description: "UnderSong and Capiche Live Pro (browser extensions)",
  });
  console.log(`+ webhook   ${url} (${made.id})`);
  console.log("\nNow store the webhook's signing secret in the Worker (paste it when asked):\n");
  console.log(`  ${made.secret}\n`);
  console.log("  cd backend && npx wrangler secret put STRIPE_WEBHOOK_SECRET");
}
console.log("\nDone.");
