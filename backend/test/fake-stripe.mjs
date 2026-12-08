// A small stand-in for Stripe's API, enough for backend/src/pro.ts and scripts/stripe-setup.mjs:
// prices, products, Checkout (with a "hosted" page that pays), subscriptions, the customer
// portal and signed webhooks. Used by backend/test/pro.test.mjs and the extensions' e2e test.
import { createHmac, randomBytes } from "node:crypto";

const id = (prefix) => `${prefix}_test_${randomBytes(8).toString("hex")}`;
const DAY = 24 * 3600;

/** Stripe's form encoding back into objects: a[b][0][c]=1 -> { a: { b: [{ c: "1" }] } }. */
export function parseForm(text) {
  const out = {};
  for (const [rawKey, value] of new URLSearchParams(text)) {
    const path = rawKey.replace(/\]/g, "").split("[");
    let node = out;
    path.forEach((part, i) => {
      const last = i === path.length - 1;
      const nextIsIndex = !last && /^\d*$/.test(path[i + 1]);
      const key = part === "" ? (Array.isArray(node) ? node.length : 0) : /^\d+$/.test(part) && Array.isArray(node) ? Number(part) : part;
      if (last) { node[key] = value; return; }
      node[key] ??= nextIsIndex ? [] : {};
      node = node[key];
    });
  }
  return out;
}

const truthy = (v) => v === true || v === "true";

export function createFakeStripe({ base, deliver, now = () => Math.floor(Date.now() / 1000) }) {
  const s = {
    products: new Map(), prices: new Map(), sessions: new Map(), subscriptions: new Map(),
    customers: new Map(), portalConfigs: new Map(), portalSessions: [], endpoints: new Map(),
    webhookSecret: null, events: [], calls: [],
  };

  const price = (p) => p && { ...p };
  const subscriptionView = (sub) => ({ ...sub, items: { object: "list", data: [{ id: `si_${sub.id}`, price: price(s.prices.get(sub.price)), current_period_end: sub.current_period_end }] } });

  async function send(type, object) {
    const event = { id: id("evt"), object: "event", type, created: now(), data: { object } };
    s.events.push(event);
    if (!deliver || !s.webhookSecret) return;
    const payload = JSON.stringify(event);
    const t = now();
    const v1 = createHmac("sha256", s.webhookSecret).update(`${t}.${payload}`).digest("hex");
    await deliver(payload, `t=${t},v1=${v1}`);
  }

  /** What "paying" on the hosted checkout page does. Returns the success URL. */
  async function pay(sessionId) {
    const session = s.sessions.get(sessionId);
    if (!session || session.status !== "open") throw new Error("no open session");
    const customer = session.customer || id("cus");
    s.customers.set(customer, { id: customer, object: "customer" });
    const priceId = session.line_items[0].price;
    const interval = s.prices.get(priceId)?.recurring?.interval || "month";
    const trialDays = Number(session.subscription_data?.trial_period_days || 0);
    const start = now();
    const trialEnd = trialDays ? start + trialDays * DAY : null;
    const sub = {
      id: id("sub").replace("_test", ""), object: "subscription", customer,
      status: trialDays ? "trialing" : "active", price: priceId,
      currency: session.currency,
      current_period_end: trialEnd ?? start + (interval === "year" ? 365 : 30) * DAY,
      trial_end: trialEnd, cancel_at_period_end: false, cancel_at: null,
      metadata: { ...(session.subscription_data?.metadata || {}) },
    };
    s.subscriptions.set(sub.id, sub);
    Object.assign(session, { status: "complete", customer, subscription: sub.id });
    await send("customer.subscription.created", subscriptionView(sub));
    await send("checkout.session.completed", { ...session });
    return session.success_url.replace("{CHECKOUT_SESSION_ID}", session.id);
  }

  /** Changes a subscription as Stripe would (a renewal, a cancellation...) and sends the webhook. */
  async function update(subId, patch, type = "customer.subscription.updated") {
    const sub = s.subscriptions.get(subId);
    Object.assign(sub, patch);
    await send(type, subscriptionView(sub));
    return sub;
  }

  /** Answers a request to the API (path without the base). */
  async function handle(method, path, query, body) {
    s.calls.push({ method, path });
    const form = method === "POST" ? parseForm(body) : parseForm(query);
    const ok = (data) => ({ status: 200, json: data });
    const missing = (what) => ({ status: 404, json: { error: { message: `No such ${what}` } } });
    let m;
    if (path === "/v1/products" && method === "POST") {
      const p = { id: form.id || id("prod"), object: "product", name: form.name, metadata: form.metadata || {}, active: true };
      if (s.products.has(p.id)) return { status: 400, json: { error: { message: "Product already exists." } } };
      s.products.set(p.id, p);
      return ok(p);
    }
    if ((m = path.match(/^\/v1\/products\/([^/]+)$/))) return s.products.has(m[1]) ? ok(s.products.get(m[1])) : missing("product");
    if (path === "/v1/prices" && method === "GET") {
      const keys = form.lookup_keys || [];
      const data = [...s.prices.values()].filter((p) => keys.includes(p.lookup_key) && (form.active === undefined || p.active === truthy(form.active)));
      return ok({ object: "list", data });
    }
    if (path === "/v1/prices" && method === "POST") {
      if (truthy(form.transfer_lookup_key)) for (const p of s.prices.values()) if (p.lookup_key === form.lookup_key) p.lookup_key = null;
      const options = Object.fromEntries(Object.entries(form.currency_options || {}).map(([c, o]) => [c, { unit_amount: Number(o.unit_amount) }]));
      const p = {
        id: id("price"), object: "price", active: true, product: form.product, currency: form.currency,
        unit_amount: Number(form.unit_amount), recurring: { interval: form.recurring.interval }, lookup_key: form.lookup_key, metadata: form.metadata || {},
        // As Stripe returns it (when expanded): the price's own currency is one of the options.
        currency_options: { ...options, [form.currency]: { unit_amount: Number(form.unit_amount) } },
      };
      s.prices.set(p.id, p);
      return ok(p);
    }
    if ((m = path.match(/^\/v1\/prices\/([^/]+)$/)) && method === "POST") {
      const p = s.prices.get(m[1]);
      if (!p) return missing("price");
      if (form.active !== undefined) p.active = truthy(form.active);
      return ok(p);
    }
    if (path === "/v1/checkout/sessions" && method === "POST") {
      const price = s.prices.get(form.line_items?.[0]?.price);
      if (!price) return { status: 400, json: { error: { message: "No such price" } } };
      if (form.currency && !price.currency_options[form.currency]) return { status: 400, json: { error: { message: `The price has no ${form.currency} option` } } };
      const currency = form.currency || price.currency;
      const session = { id: id("cs"), object: "checkout.session", status: "open", mode: form.mode, ...form, currency, amount_total: price.currency_options[currency].unit_amount };
      session.url = `${base}/pay/${session.id}`;
      s.sessions.set(session.id, session);
      return ok(session);
    }
    if ((m = path.match(/^\/v1\/checkout\/sessions\/([^/]+)$/))) {
      const session = s.sessions.get(m[1]);
      if (!session) return missing("checkout session");
      const expand = form.expand || [];
      const sub = session.subscription && expand.includes("subscription") ? subscriptionView(s.subscriptions.get(session.subscription)) : session.subscription ?? null;
      return ok({ ...session, subscription: sub });
    }
    if ((m = path.match(/^\/v1\/subscriptions\/([^/]+)$/))) {
      const sub = s.subscriptions.get(m[1]);
      return sub ? ok(subscriptionView(sub)) : missing("subscription");
    }
    if (path === "/v1/billing_portal/sessions" && method === "POST") {
      if (!s.customers.has(form.customer)) return missing("customer");
      const session = { id: id("bps"), object: "billing_portal.session", url: `${base}/portal/${form.customer}`, ...form };
      s.portalSessions.push(session);
      return ok(session);
    }
    if (path === "/v1/billing_portal/configurations" && method === "GET") return ok({ object: "list", data: [...s.portalConfigs.values()] });
    if (path === "/v1/billing_portal/configurations" && method === "POST") {
      const c = { id: id("bpc"), object: "billing_portal.configuration", active: true, is_default: false, ...form };
      s.portalConfigs.set(c.id, c);
      return ok(c);
    }
    if ((m = path.match(/^\/v1\/billing_portal\/configurations\/([^/]+)$/)) && method === "POST") {
      const c = s.portalConfigs.get(m[1]);
      if (!c) return missing("configuration");
      Object.assign(c, form);
      return ok(c);
    }
    if (path === "/v1/webhook_endpoints" && method === "GET") return ok({ object: "list", data: [...s.endpoints.values()].map(({ secret, ...e }) => e) });
    if (path === "/v1/webhook_endpoints" && method === "POST") {
      const e = { id: id("we"), object: "webhook_endpoint", url: form.url, enabled_events: form.enabled_events, api_version: form.api_version, secret: `whsec_${randomBytes(16).toString("hex")}` };
      s.endpoints.set(e.id, e);
      s.webhookSecret = e.secret;
      return ok(e);
    }
    if ((m = path.match(/^\/v1\/webhook_endpoints\/([^/]+)$/))) {
      if (!s.endpoints.has(m[1])) return missing("webhook endpoint");
      if (method === "DELETE") { s.endpoints.delete(m[1]); return ok({ id: m[1], deleted: true }); }
      Object.assign(s.endpoints.get(m[1]), form);
      const { secret, ...e } = s.endpoints.get(m[1]);
      return ok(e);
    }
    return { status: 404, json: { error: { message: `Unknown route ${method} ${path}` } } };
  }

  /** The "hosted" pages: /pay/<session> (a Pay button) and /portal/<customer>. */
  function hostedPage(path) {
    let m;
    if ((m = path.match(/^\/pay\/([^/]+)$/))) {
      const session = s.sessions.get(m[1]);
      if (!session) return null;
      const p = s.prices.get(session.line_items[0].price);
      const trial = session.subscription_data?.trial_period_days;
      return `<!doctype html><title>Fake Stripe Checkout</title><h1>Pay ${session.currency.toUpperCase()} ${(session.amount_total / 100).toFixed(2)}/${p.recurring.interval}</h1>
<p id="trial">${trial ? `${trial} days free` : "No trial"}</p><form method="post"><button id="pay">Subscribe</button></form><a id="back" href="${session.cancel_url}">Back</a>`;
    }
    if ((m = path.match(/^\/portal\/([^/]+)$/))) return `<!doctype html><title>Fake Stripe portal</title><h1>Portal for ${m[1]}</h1>`;
    return null;
  }

  /** A Node http handler for base's path prefix (the e2e test serves it next to the mock API). */
  async function serve(req, res, path, body) {
    const url = new URL(req.url, "http://x");
    if (req.method === "POST" && path.startsWith("/pay/")) {
      const to = await pay(path.slice(5));
      res.writeHead(303, { location: to });
      return res.end();
    }
    const page = req.method === "GET" ? hostedPage(path) : null;
    if (page) { res.writeHead(200, { "content-type": "text/html" }); return res.end(page); }
    const r = await handle(req.method, path, url.search.slice(1), body);
    res.writeHead(r.status, { "content-type": "application/json" });
    res.end(JSON.stringify(r.json));
  }

  /** As a fetch(): for calling handle() from code that expects Stripe on the network. */
  async function fetchLike(url, init = {}) {
    const u = new URL(url);
    const path = u.pathname.slice(new URL(base).pathname.replace(/\/$/, "").length);
    const r = await handle(init.method || "GET", path, u.search.slice(1), init.body || "");
    return new Response(JSON.stringify(r.json), { status: r.status, headers: { "content-type": "application/json" } });
  }

  return { state: s, handle, serve, fetch: fetchLike, pay, update, hostedPage };
}

/** Workers KV, in memory. */
export function memoryKV() {
  const m = new Map();
  return {
    map: m,
    async get(key, type) { const v = m.has(key) ? m.get(key) : null; return v !== null && type === "json" ? JSON.parse(v) : v; },
    async put(key, value) { m.set(key, String(value)); },
    async delete(key) { m.delete(key); },
  };
}
