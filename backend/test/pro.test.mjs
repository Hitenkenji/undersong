// Pro for the browser extensions, against a fake Stripe: the setup script, checkout with the
// 3-day trial, the signed webhook, the page Checkout returns to, Pro codes and the portal.
// Run: node --experimental-strip-types --test backend/test/pro.test.mjs
import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { createHmac } from "node:crypto";
import { createServer } from "node:http";
import { dirname, join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { createFakeStripe, memoryKV, parseForm } from "./fake-stripe.mjs";

const here = dirname(fileURLToPath(import.meta.url));
const pro = await import("../src/pro.ts");
const { currencyOptions, formEncode, handlePro, isPro, keyFor, newKey, normalizeKey, proRoute, regionFor, verifyStripeSignature } = pro;
const PRICES = (await import("../src/prices.json", { with: { type: "json" } })).default;
const { APPS } = await import("../../extensions/apps.mjs");

const ORIGIN = "https://api.example.test";
const INSTALL = "1b6f1c9e-8d0e-4b8e-9d1a-0c6a2b9e7f11";
const OTHER = "6a1d7c2e-0f4b-4c3a-8e2d-5b9f0a1c3d22";
const LAHORE = "0c3e5a7b-9d1f-4e2a-8b6c-4d2e0f8a1b33";

test("regional prices: the table, and the apps' own price labels", () => {
  assert.equal(regionFor("IN").currency, "inr");
  assert.equal(regionFor("pk").currency, "pkr");
  assert.equal(regionFor("US"), null);
  assert.equal(regionFor(null), null);
  const currencies = PRICES.regions.map((r) => r.currency);
  assert.equal(new Set(currencies).size, currencies.length, "a currency belongs to one region");
  const countries = PRICES.regions.flatMap((r) => r.countries);
  assert.equal(new Set(countries).size, countries.length, "a country is in one region");
  for (const r of PRICES.regions) {
    assert.ok(r.yearly < r.monthly * 12, `${r.name}: yearly is cheaper than 12 months`);
    assert.ok(Number.isInteger(r.monthly) && Number.isInteger(r.yearly) && r.monthly > 0, `${r.name}: whole minor units`);
  }
  assert.deepEqual(currencyOptions("monthly").inr, { unit_amount: 14900 });
  // The extensions show these before they hear from the server.
  for (const app of Object.values(APPS)) {
    assert.equal(app.pricing.monthly, `$${(PRICES.base.monthly / 100).toFixed(2)}`);
    assert.equal(app.pricing.yearly, `$${(PRICES.base.yearly / 100).toFixed(2)}`);
  }
});

test("Stripe's form encoding, and reading it back", () => {
  const params = { mode: "subscription", line_items: [{ price: "price_1", quantity: 1 }], expand: ["subscription"], subscription_data: { trial_period_days: 3, metadata: { app: "undersong" } }, skip: undefined };
  const text = formEncode(params);
  assert.match(text, /line_items%5B0%5D%5Bprice%5D=price_1/);
  assert.match(text, /expand%5B%5D=subscription/);
  assert.doesNotMatch(text, /skip/);
  assert.deepEqual(parseForm(text), { mode: "subscription", line_items: [{ price: "price_1", quantity: "1" }], expand: ["subscription"], subscription_data: { trial_period_days: "3", metadata: { app: "undersong" } } });
});

test("Pro codes", async () => {
  for (let i = 0; i < 50; i++) assert.match(newKey(), /^[A-HJKMNP-Z2-9]{4}-[A-HJKMNP-Z2-9]{4}-[A-HJKMNP-Z2-9]{4}$/);
  assert.equal(normalizeKey(" abcd efgh-jkmn "), "ABCD-EFGH-JKMN");
  const a = await keyFor("sub_1", "sk_test_a");
  assert.match(a, /^[A-HJKMNP-Z2-9]{4}(-[A-HJKMNP-Z2-9]{4}){2}$/);
  assert.equal(await keyFor("sub_1", "sk_test_a"), a, "the same subscription, the same code");
  assert.notEqual(await keyFor("sub_2", "sk_test_a"), a);
  assert.notEqual(await keyFor("sub_1", "sk_test_b"), a, "depends on the server's secret");
  assert.equal(normalizeKey("short"), null);
});

test("webhook signatures", async () => {
  const secret = "whsec_test";
  const payload = '{"id":"evt_1"}';
  const t = Math.floor(Date.now() / 1000);
  const v1 = createHmac("sha256", secret).update(`${t}.${payload}`).digest("hex");
  assert.equal(await verifyStripeSignature(payload, `t=${t},v1=${v1}`, secret), true);
  assert.equal(await verifyStripeSignature(payload, `t=${t},v1=deadbeef,v1=${v1}`, secret), true, "any of several signatures");
  assert.equal(await verifyStripeSignature(payload + " ", `t=${t},v1=${v1}`, secret), false, "a changed body");
  assert.equal(await verifyStripeSignature(payload, `t=${t},v1=${v1}`, "whsec_other"), false, "another secret");
  assert.equal(await verifyStripeSignature(payload, `t=${t},v1=${v1}`, secret, (t + 301) * 1000), false, "too old");
  assert.equal(await verifyStripeSignature(payload, null, secret), false);
});

test("which routes need the app token", () => {
  const r = (path, method) => proRoute(new URL(ORIGIN + path), method);
  assert.deepEqual(r("/v1/stripe/webhook", "POST"), { open: true });
  assert.deepEqual(r("/v1/pro/done", "GET"), { open: true });
  assert.deepEqual(r("/v1/pro/cancelled", "GET"), { open: true });
  assert.deepEqual(r("/v1/pro/checkout", "POST"), { open: false });
  assert.deepEqual(r("/v1/pro/status", "GET"), { open: false });
  assert.equal(r("/v1/pro/checkout", "GET"), null);
  assert.equal(r("/v1/translate", "POST"), null);
});

test("isPro: active, trialing, a few days past due; not cancelled", () => {
  const now = Date.now();
  const r = (status, periodEnd = now + 1000) => ({ status, periodEnd });
  assert.equal(isPro(r("active")), true);
  assert.equal(isPro(r("trialing")), true);
  assert.equal(isPro(r("past_due")), true);
  assert.equal(isPro(r("past_due", now - 4 * 86400_000)), false);
  assert.equal(isPro(r("canceled")), false);
  assert.equal(isPro(r("incomplete")), false);
  assert.equal(isPro(null), false);
});

test("not set up: says so instead of failing", async () => {
  const res = await handlePro(new Request(`${ORIGIN}/v1/pro/status?app=undersong&install=${INSTALL}`), new URL(`${ORIGIN}/v1/pro/status?app=undersong&install=${INSTALL}`), { TRANSLATIONS: memoryKV() });
  assert.equal(res.status, 503);
});

test("setup script, then checkout with the trial, webhook, Pro code and portal", async (t) => {
  // The fake Stripe, on a real port so the setup script can reach it.
  let env, stripe;
  const server = createServer(async (req, res) => {
    const parts = [];
    for await (const c of req) parts.push(c);
    await stripe.serve(req, res, new URL(req.url, "http://x").pathname, Buffer.concat(parts).toString());
  });
  await new Promise((r) => server.listen(0, "127.0.0.1", r));
  t.after(() => server.close());
  const base = `http://127.0.0.1:${server.address().port}`;
  stripe = createFakeStripe({
    base,
    deliver: async (payload, signature) => {
      const res = await call("POST", "/v1/stripe/webhook", payload, { "stripe-signature": signature });
      assert.equal(res.status, 200, `webhook answered ${res.status}: ${await res.clone().text()}`);
    },
  });

  // 1. The setup script makes the products, prices, portal setups and webhook.
  const run = promisify(execFile);
  const out = await run(process.execPath, [join(here, "../scripts/stripe-setup.mjs"), ORIGIN], { env: { ...process.env, STRIPE_SECRET_KEY: "sk_test_fake", STRIPE_API_BASE: base } });
  const s = stripe.state;
  assert.equal(s.products.size, 2);
  const prices = [...s.prices.values()];
  assert.deepEqual(prices.map((p) => `${p.lookup_key}:${p.unit_amount}/${p.recurring.interval}`).sort(),
    ["capiche_pro_monthly:499/month", "capiche_pro_yearly:3499/year", "undersong_pro_monthly:499/month", "undersong_pro_yearly:3499/year"]);
  const yearly = prices.find((p) => p.lookup_key === "undersong_pro_yearly");
  assert.equal(yearly.currency, "usd");
  assert.equal(yearly.currency_options.pkr.unit_amount, 299900, "regional prices go on the Stripe price");
  assert.equal(yearly.currency_options.inr.unit_amount, 99900);
  assert.equal(Object.keys(yearly.currency_options).length, PRICES.regions.length + 1);
  assert.equal(s.portalConfigs.size, 2);
  const [endpoint] = s.endpoints.values();
  assert.equal(endpoint.url, `${ORIGIN}/v1/stripe/webhook`);
  assert.ok(endpoint.enabled_events.includes("checkout.session.completed") && endpoint.enabled_events.includes("customer.subscription.updated"));
  assert.match(out.stdout, new RegExp(endpoint.secret), "prints the signing secret to store");
  // Run again: nothing new.
  const again = await run(process.execPath, [join(here, "../scripts/stripe-setup.mjs"), ORIGIN], { env: { ...process.env, STRIPE_SECRET_KEY: "sk_test_fake", STRIPE_API_BASE: base } });
  assert.equal(s.prices.size, 4);
  assert.equal(s.portalConfigs.size, 2);
  assert.equal(s.endpoints.size, 1);
  assert.match(again.stdout, /already existed/);
  // A live key needs --live.
  await assert.rejects(run(process.execPath, [join(here, "../scripts/stripe-setup.mjs"), ORIGIN], { env: { ...process.env, STRIPE_SECRET_KEY: "sk_live_x", STRIPE_API_BASE: base } }));

  // 2. The Worker's side.
  const kv = memoryKV();
  env = { STRIPE_SECRET_KEY: "sk_test_fake", STRIPE_WEBHOOK_SECRET: endpoint.secret, STRIPE_API_BASE: base, TRANSLATIONS: kv };
  async function call(method, path, body, headers = {}) {
    const url = new URL(ORIGIN + path);
    const init = { method, headers: { ...headers } };
    if (body !== undefined) {
      init.body = typeof body === "string" ? body : JSON.stringify(body);
      if (typeof body !== "string") init.headers["content-type"] = "application/json";
    }
    return handlePro(new Request(url, init), url, env);
  }
  const statusOf = async (q) => (await call("GET", `/v1/pro/status?${new URLSearchParams(q)}`)).json();

  assert.deepEqual(await statusOf({ app: "undersong", install: INSTALL }), { pro: false, status: "none", trial: 3 });

  // Prices: the US price, or a region's own.
  const pricesFor = async (country) => {
    env.PRO_TEST_COUNTRY = country;
    const r = await (await call("GET", "/v1/pro/prices?app=capiche")).json();
    delete env.PRO_TEST_COUNTRY;
    return r;
  };
  assert.deepEqual(await pricesFor(undefined), { country: null, region: null, currency: "usd", monthly: 499, yearly: 3499, trialDays: 3 });
  assert.deepEqual(await pricesFor("IN"), { country: "IN", region: "India", currency: "inr", monthly: 14900, yearly: 99900, trialDays: 3 });
  assert.equal((await pricesFor("PK")).yearly, 299900);
  assert.equal((await pricesFor("GB")).currency, "usd");
  env.STRIPE_SECRET_KEY = "sk_live_fake";
  assert.equal((await pricesFor("IN")).currency, "usd", "the test country is for test mode only");
  env.STRIPE_SECRET_KEY = "sk_test_fake";

  // Checkout: yearly, with the 3-day trial.
  let res = await call("POST", "/v1/pro/checkout", { app: "undersong", plan: "yearly", install: INSTALL });
  assert.equal(res.status, 200);
  const { url, trial } = await res.json();
  assert.equal(trial, 3);
  const session = [...s.sessions.values()].at(-1);
  assert.equal(url, session.url);
  assert.equal(session.mode, "subscription");
  assert.equal(s.prices.get(session.line_items[0].price).lookup_key, "undersong_pro_yearly");
  assert.equal(session.subscription_data.trial_period_days, "3");
  assert.deepEqual(session.subscription_data.metadata, { app: "undersong", install: INSTALL });
  assert.equal(session.success_url, `${ORIGIN}/v1/pro/done?app=undersong&session_id={CHECKOUT_SESSION_ID}`);
  assert.equal(session.client_reference_id, INSTALL);
  assert.equal((await call("POST", "/v1/pro/checkout", { app: "undersong", plan: "weekly", install: INSTALL })).status, 400);
  assert.equal((await call("POST", "/v1/pro/checkout", { app: "undersong", plan: "yearly", install: "x" })).status, 400);

  // Leaving checkout doesn't use up the trial.
  assert.equal((await statusOf({ app: "undersong", install: INSTALL })).trial, 3);

  // Pay: Stripe sends the webhooks, then the browser comes back to /v1/pro/done.
  const back = new URL(await stripe.pay(session.id));
  assert.equal(s.events.length, 2);
  const sub = [...s.subscriptions.values()][0];
  res = await call("GET", back.pathname + back.search);
  assert.equal(res.status, 200);
  const html = await res.text();
  assert.match(html, /Your trial has started/);
  const record = JSON.parse(kv.map.get(`pro1:sub:${sub.id}`));
  assert.ok(html.includes(record.key), "the page shows the Pro code");
  // The page again (a reload) keeps the same code.
  await call("GET", back.pathname + back.search);
  assert.equal(JSON.parse(kv.map.get(`pro1:sub:${sub.id}`)).key, record.key);

  let st = await statusOf({ app: "undersong", install: INSTALL });
  assert.equal(st.pro, true);
  assert.equal(st.status, "trialing");
  assert.equal(st.plan, "yearly");
  assert.equal(st.key, record.key);
  assert.equal(st.trial, 0, "the trial is used");
  assert.ok(st.trialEnd > Date.now() + 2.9 * 86400_000);
  assert.equal((await call("POST", "/v1/pro/checkout", { app: "undersong", plan: "monthly", install: INSTALL })).status, 409, "already Pro");

  // The Pro code unlocks another browser, but not the other app.
  res = await call("POST", "/v1/pro/link", { app: "undersong", install: OTHER, key: record.key.toLowerCase().replace(/-/g, " ") });
  assert.equal(res.status, 200);
  assert.equal((await res.json()).pro, true);
  assert.equal((await statusOf({ app: "undersong", install: OTHER })).pro, true);
  assert.equal((await call("POST", "/v1/pro/link", { app: "capiche", install: OTHER, key: record.key })).status, 409);
  assert.equal((await call("POST", "/v1/pro/link", { app: "undersong", install: OTHER, key: "AAAA-BBBB-CCCC" })).status, 404);
  assert.equal((await statusOf({ app: "capiche", install: OTHER })).pro, false);

  // Manage subscription: Stripe's portal, with this app's own setup.
  res = await call("POST", "/v1/pro/portal", { app: "undersong", install: INSTALL });
  assert.equal(res.status, 200);
  assert.ok((await res.json()).url.includes(sub.customer));
  const portal = s.portalSessions.at(-1);
  assert.equal([...s.portalConfigs.values()].find((c) => c.id === portal.configuration)?.metadata.app, "undersong");
  assert.equal(portal.return_url, `${ORIGIN}/v1/pro/done?app=undersong&portal=1`);
  assert.equal((await call("POST", "/v1/pro/portal", { app: "undersong", install: OTHER.replace("6", "7") })).status, 404);

  // The trial ends and the year is paid.
  const yearOn = Math.floor(Date.now() / 1000) + 365 * 86400;
  await stripe.update(sub.id, { status: "active", trial_end: null, current_period_end: yearOn });
  st = await statusOf({ app: "undersong", install: INSTALL });
  assert.equal(st.status, "active");
  assert.equal(st.until, yearOn * 1000);
  assert.equal(st.trialEnd, null);

  // Cancelled in the portal: Pro until the year ends; then it's over.
  await stripe.update(sub.id, { cancel_at_period_end: true });
  st = await statusOf({ app: "undersong", install: INSTALL });
  assert.equal(st.pro, true);
  assert.equal(st.cancelAtPeriodEnd, true);
  await stripe.update(sub.id, { status: "canceled" }, "customer.subscription.deleted");
  st = await statusOf({ app: "undersong", install: INSTALL });
  assert.equal(st.pro, false);
  assert.equal(st.status, "canceled");
  assert.equal((await statusOf({ app: "undersong", install: OTHER })).pro, false, "in the other browser too");

  // Coming back: a new checkout, the same Stripe customer, no second trial.
  res = await call("POST", "/v1/pro/checkout", { app: "undersong", plan: "monthly", install: INSTALL });
  assert.equal((await res.json()).trial, 0);
  const second = [...s.sessions.values()].at(-1);
  assert.equal(second.customer, sub.customer);
  assert.equal(second.subscription_data.trial_period_days, undefined);

  // Webhooks: a bad signature is refused; another product's subscription is ignored.
  res = await call("POST", "/v1/stripe/webhook", JSON.stringify({ type: "customer.subscription.updated", data: { object: { id: sub.id } } }), { "stripe-signature": "t=1,v1=00" });
  assert.equal(res.status, 400);
  s.subscriptions.set("sub_elsewhere", { id: "sub_elsewhere", customer: "cus_x", status: "active", price: prices[0].id, current_period_end: yearOn, metadata: {} });
  const before = kv.map.size;
  await stripe.update("sub_elsewhere", { status: "active" });
  assert.equal(kv.map.size, before, "nothing stored for it");

  // Pakistan: checkout in rupees, at the regional price; resubscribing later keeps rupees.
  env.PRO_TEST_COUNTRY = "PK";
  res = await call("POST", "/v1/pro/checkout", { app: "undersong", plan: "yearly", install: LAHORE });
  assert.equal(res.status, 200);
  const pk = [...s.sessions.values()].at(-1);
  assert.equal(pk.currency, "pkr");
  assert.equal(pk.amount_total, 299900);
  await stripe.pay(pk.id);
  const pkSub = [...s.subscriptions.values()].at(-1);
  assert.equal(JSON.parse(kv.map.get(`pro1:sub:${pkSub.id}`)).currency, "pkr");
  await stripe.update(pkSub.id, { status: "canceled" }, "customer.subscription.deleted");
  env.PRO_TEST_COUNTRY = "AE";
  await call("POST", "/v1/pro/checkout", { app: "undersong", plan: "monthly", install: LAHORE });
  const back2 = [...s.sessions.values()].at(-1);
  assert.equal(back2.customer, pkSub.customer);
  assert.equal(back2.currency, "pkr", "a Stripe customer keeps one currency");
  delete env.PRO_TEST_COUNTRY;
  assert.equal(second.currency, "usd", "no region: the US price");

  // The cancelled page.
  res = await call("GET", "/v1/pro/cancelled?app=capiche");
  assert.match(await res.text(), /Capiche[\s\S]*No charge was made/);
});
