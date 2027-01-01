// The assistant tools, sign-in, MCP and REST, over HTTP against the functions emulator where it matters.
const { test, before, beforeEach, after } = require("node:test");
const assert = require("node:assert/strict");
const { createHash, randomBytes } = require("node:crypto");
process.env.GCLOUD_PROJECT ??= "demo-cartcrew";
process.env.PHONE_HASH_SALT = "test-salt"; process.env.PLACES_API_KEY = "unset";
const fns = require("../lib/index.js");
const { db, Timestamp } = require("../lib/common.js");
const { callTool, SCOPES, TOOLS } = require("../lib/assistant/engine.js");
const { pick, pickStore, similarity } = require("../lib/assistant/match.js");
const { Client } = require("@modelcontextprotocol/sdk/client/index.js");
const { StreamableHTTPClientTransport } = require("@modelcontextprotocol/sdk/client/streamableHttp.js");

const URL_ = `http://127.0.0.1:5001/${process.env.GCLOUD_PROJECT}/us-central1/assistantGateway`;
const ME = "https://demo-cartcrew.web.app";
const H = "households/h1";
const all = new Set(Object.keys(SCOPES));
const ctx = (over = {}) => ({ uid: "ana", hid: "h1", source: "claude", scopes: all, ...over });
const run = (tool, args, over) => callTool(ctx(over), tool, args);
const code = (p, want) => assert.rejects(p, (e) => { assert.equal(e.code, want, e.message); return true; });
const items = async () => (await db.collection(`${H}/items`).get()).docs.map((d) => ({ id: d.id, ...d.data() }));
const by = async (name) => (await items()).find((i) => i.name === name);

/** A real account in the Auth emulator, and its ID token. */
async function signIn(uid) {
  const host = process.env.FIREBASE_AUTH_EMULATOR_HOST;
  const { getAuth } = require("firebase-admin/auth");
  await getAuth().createUser({ uid }).catch(() => {});
  const custom = await getAuth().createCustomToken(uid);
  const r = await fetch(`http://${host}/identitytoolkit.googleapis.com/v1/accounts:signInWithCustomToken?key=fake`, {
    method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ token: custom, returnSecureToken: true }),
  });
  return (await r.json()).idToken;
}
const post = (path, body, headers = {}) => fetch(URL_ + path, { method: "POST", headers: { "Content-Type": "application/json", ...headers }, body: JSON.stringify(body) });
const form = (path, body) => fetch(URL_ + path, { method: "POST", body: new URLSearchParams(body) });
const CALLBACK = "https://claude.ai/api/mcp/auth_callback";

async function begin(over = {}) {
  const redirect_uri = over.redirect_uri ?? CALLBACK;
  const { client_id } = await (await post("/oauth/register", { client_name: "Claude", redirect_uris: [redirect_uri] })).json();
  const verifier = randomBytes(32).toString("base64url");
  const request = {
    response_type: "code", client_id, redirect_uri, code_challenge_method: "S256", state: "s t&1", resource: `${ME}/mcp`,
    code_challenge: createHash("sha256").update(verifier).digest("base64url"), ...over,
  };
  return { request, verifier, client_id, redirect_uri };
}
async function connect(over) {
  const b = await begin(over);
  const r = await post("/oauth/authorize", { request: b.request, idToken: await signIn("ana") });
  assert.equal(r.status, 200);
  const to = new URL((await r.json()).redirect);
  const grant = { grant_type: "authorization_code", code: to.searchParams.get("code"), client_id: b.client_id, redirect_uri: b.redirect_uri, code_verifier: b.verifier };
  const t = await (await form("/oauth/token", grant)).json();
  return { ...b, to, grant, t, refresh: (token = t.refresh_token) => form("/oauth/token", { grant_type: "refresh_token", refresh_token: token, client_id: b.client_id }) };
}
const bearer = (t) => ({ Authorization: `Bearer ${t}` });
const api = (t, method, path, body, key) => fetch(`${URL_}/v1${path}`, {
  method, headers: { ...bearer(t), ...(body ? { "Content-Type": "application/json" } : {}), ...(key ? { "Idempotency-Key": key } : {}) }, body: body && JSON.stringify(body),
});
const appDoc = async () => (await db.collection("users/ana/connectedApps").get()).docs[0];

before(() => assert.ok(process.env.FIRESTORE_EMULATOR_HOST, "run with npm test"));
after(() => db.terminate());
beforeEach(async () => {
  for (const c of await db.listCollections()) await db.recursiveDelete(c);
  await db.doc(H).set({ name: "Home", country: "US", postalCode: "78641", area: "US_78641", plan: "FREE" });
  for (const [uid, displayName, role] of [["ana", "Ana", "ADMIN"], ["ben", "Ben", "MEMBER"]]) {
    await db.doc(`users/${uid}`).set({ displayName, householdId: "h1" });
    await db.doc(`${H}/members/${uid}`).set({ displayName, role });
  }
  for (const [id, name, category, distanceMeters] of [["any", "Any store", "any"], ["heb", "H-E-B", "supermarket", 900], ["cvs", "CVS Pharmacy", "pharmacy", 500], ["wal", "Walmart Supercenter", "supermarket", 3000], ["ind", "Indian Bazaar", "grocery", 7000]]) {
    await db.doc(`${H}/stores/${id}`).set({ name, category, source: "custom", openCount: 0, ...(distanceMeters ? { distanceMeters } : {}) });
  }
});

test("stores left behind by a move are not offered, but their lists stay", async () => {
  await run("add_items", { items: [{ name: "Milk", store: "heb" }] });
  for (const id of ["heb", "cvs"]) await db.doc(`${H}/stores/${id}`).update({ away: true });
  assert.ok(!(await run("mark_not_available", { item: "milk" })).alternatives.includes("CVS Pharmacy"));
  await assert.rejects(run("add_items", { items: [{ name: "Bread", store: "heb" }] }), /no store called/);
  await run("add_items", { items: [{ name: "Bread", store: "heb" }], createMissingStores: true });
  assert.equal((await db.collection(`${H}/stores`).where("country", "==", "US").get()).size, 1);
});

test("names match the way people say them", () => {
  assert.equal(similarity("bananas", "Banana"), 1);
  assert.equal(similarity("the tomatoes", "Tomato"), 1);
  assert.equal(similarity("bread", "Broad beans"), 0);
  assert.ok(similarity("आटा", "आटा") === 1 && similarity("आटा", "आलू") === 0);
  const names = ["Whole milk", "Almond milk", "Eggs"];
  assert.equal(pick("eggs", names, String).value, "Eggs");
  assert.deepEqual(pick("milk", names, String).values, ["Whole milk", "Almond milk"]);
  assert.equal(pick("rice", names, String).kind, "none");
  const stores = [{ id: "any", name: "Any store" }, { id: "1", name: "H-E-B" }, { id: "2", name: "CVS Pharmacy", category: "pharmacy" }, { id: "3", name: "Indian Bazaar" }, { id: "4", name: "Walmart Supercenter" }];
  for (const [said, id] of [["heb", "1"], ["H E B", "1"], ["cvs", "2"], ["the pharmacy", undefined], ["pharmacy", "2"], ["indian store", "3"], ["walmart", "4"], ["anywhere", "any"], ["Target", undefined]]) {
    assert.equal(pickStore(said, stores).value?.id, id, said);
  }
});

test("adding several items warns about repeats and stock, and never adds them quietly", async () => {
  await db.doc(`${H}/homeStock/rice`).set({ name: "Basmati rice", nameLower: "basmati rice", category: "groceries", preferredStoreId: "ind", lastBoughtBy: "ben", lastBoughtAt: Timestamp.now(), inStock: true });
  const first = await run("add_items", { items: [{ name: "Milk", store: "heb", qty: "2" }, { name: "Basmati rice" }, { name: "milk" }] });
  assert.deepEqual(first.added.map((a) => [a.name, a.store]), [["Milk", "H-E-B"]]);
  assert.deepEqual(first.warnings.map((w) => w.code), ["IN_STOCK_WARNING", "DUPLICATE_WARNING"]);
  assert.match(first.spoken, /Basmati rice is already in stock at home, bought by Ben/);
  const milk = await by("Milk");
  assert.deepEqual([milk.source, milk.addedBy, milk.qty, milk.storeId], ["claude", "ana", "2", "heb"]);
  await code(run("add_items", { items: [{ name: "Milk" }] }), "DUPLICATE_WARNING");
  await run("add_items", { items: [{ name: "Milk" }], forceAdd: true });
  assert.equal((await items()).length, 2);
  await code(run("add_items", { items: [{ name: "Nails", store: "Ace" }] }), "STORE_NOT_FOUND");
  await run("add_items", { items: [{ name: "Nails", store: "Ace" }, { name: "Glue", store: "Ace" }], createMissingStores: true });
  assert.equal((await db.collection(`${H}/stores`).where("name", "==", "Ace").get()).size, 1);
});

test("editing, moving, unavailable, buying, restocking and removing", async () => {
  await run("add_items", { items: [{ name: "Whole milk", store: "heb" }, { name: "Almond milk", store: "heb" }, { name: "Eggs", store: "walmart" }] });
  await code(run("edit_item", { item: "milk", qty: "3" }), "ITEM_AMBIGUOUS");
  await code(run("edit_item", { item: "Eggs" }), "VALIDATION_ERROR");
  await run("edit_item", { item: "eggs", qty: "12", notes: "brown" });
  assert.equal((await by("Eggs")).qty, "12");
  await run("move_item_store", { item: "eggs", toStore: "heb" });
  assert.equal((await by("Eggs")).storeId, "heb");
  const gone = await run("mark_not_available", { item: "eggs" });
  assert.equal(gone.alternatives.length, 3);
  await run("move_item_store", { item: "eggs", toStore: "walmart" });
  assert.deepEqual([(await by("Eggs")).status, (await by("Eggs")).storeId], ["TO_BUY", "wal"]);
  assert.match((await run("mark_bought", { item: "eggs" }, { uid: "ben" })).spoken, /bought by you/);
  assert.equal((await by("Eggs")).boughtBy, "ben");
  assert.match((await run("check_home_stock", { name: "eggs" })).spoken, /^Yes, Eggs was bought by Ben/);
  await run("restock_from_home_stock", { item: "eggs" });
  await code(run("restock_from_home_stock", { item: "eggs" }), "ITEM_NOT_FOUND");
  assert.equal((await items()).filter((i) => i.name === "Eggs" && i.status === "TO_BUY" && i.storeId === "wal").length, 1);
  await run("delete_item", { item: "almond milk" });
  assert.equal((await by("Almond milk")).status, "NO_LONGER_NEEDED");
  await run("delete_item", { item: "almond milk", permanent: true });
  assert.equal(await by("Almond milk"), undefined);
  await code(run("mark_bought", { item: "caviar" }), "ITEM_NOT_FOUND");
  assert.deepEqual((await run("get_store_list", { store: "heb" })).stores[0].items.map((i) => i.name), ["Whole milk"]);
  assert.equal((await run("search_items", { query: "eg" })).results.length, 2);
});

test("two people buying at once: one credit, one note", async () => {
  await run("add_items", { items: [{ name: "Eggs" }] });
  const id = (await by("Eggs")).id;
  await Promise.allSettled([run("mark_bought", { item: id }), run("mark_bought", { item: id }, { uid: "ben" })]);
  const eggs = await by("Eggs");
  assert.equal(eggs.status, "BOUGHT");
  assert.ok(!eggs.alsoTappedBy.includes(eggs.boughtBy));
});

test("a retry gets the first answer, even when sent twice at once", async () => {
  const args = { items: [{ name: "Bread" }], idempotencyKey: "retry-0001" };
  const first = await run("add_items", args);
  assert.deepEqual(await run("add_items", args), first);
  await code(run("add_items", { ...args, items: [{ name: "Jam" }] }), "VALIDATION_ERROR");
  const two = await Promise.allSettled([1, 2].map(() => run("add_items", { items: [{ name: "Jam" }], idempotencyKey: "retry-0002" })));
  assert.ok(two.some((r) => r.status === "fulfilled"));
  assert.equal((await items()).length, 2);
  // A failed call doesn't use up its key.
  await code(run("mark_bought", { item: "Tea", idempotencyKey: "retry-0003" }), "ITEM_NOT_FOUND");
  await run("add_items", { items: [{ name: "Tea" }] });
  await run("mark_bought", { item: "Tea", idempotencyKey: "retry-0003" });
});

test("homes stay apart, scopes hold, and calls are limited", async () => {
  await code(run("search_items", { query: "milk" }, { uid: "eve" }), "HOUSEHOLD_ACCESS_DENIED");
  await code(run("add_items", { items: [{ name: "Milk" }] }, { scopes: new Set(["items:read"]) }), "HOUSEHOLD_ACCESS_DENIED");
  await code(run("search_items", { query: "milk", hid: "h2" }), "VALIDATION_ERROR");
  await code(run("toString", {}), "VALIDATION_ERROR");
  for (let i = 0; i < 58; i++) await run("get_store_list", {});
  await code(run("get_store_list", {}), "RATE_LIMITED");
});

test("the activity feed says which assistant did it", async () => {
  await run("add_items", { items: [{ name: "Milk" }] }, { source: "chatgpt" });
  let log;
  for (let i = 0; i < 100 && !log; i++) { log = (await db.collection(`${H}/activityLogs`).where("summary", ">=", "added Milk").where("source", "==", "chatgpt").get()).docs[0]; await new Promise((r) => setTimeout(r, 100)); }
  assert.ok(log, "no entry from ChatGPT"); // entries of the test before this one can still arrive
  assert.match((await run("get_recent_activity", { item: "milk" })).spoken, /Ana added Milk.* via ChatGPT/);
});

test("discovery, registration and the approval page", async () => {
  const prm = await (await fetch(`${URL_}/.well-known/oauth-protected-resource/mcp`)).json();
  assert.deepEqual([prm.resource, prm.authorization_servers[0]], [`${ME}/mcp`, ME]);
  const meta = await (await fetch(`${URL_}/.well-known/oauth-authorization-server`)).json();
  assert.equal(meta.issuer, ME);
  assert.deepEqual(meta.code_challenge_methods_supported, ["S256"]);
  for (const bad of ["http://evil.example/cb", "javascript:alert(1)", "https://u:p@x.example/", "https://x.example/#a", 5]) {
    assert.equal((await post("/oauth/register", { redirect_uris: [bad] })).status, 400, String(bad));
  }
  const get = (q) => fetch(`${URL_}/oauth/authorize?${new URLSearchParams(q)}`, { redirect: "manual" });
  const { request } = await begin();
  const ok = await get(request);
  assert.equal(ok.status, 200);
  assert.match(ok.headers.get("content-security-policy"), /frame-ancestors 'none'/);
  assert.match(await ok.text(), /Connect Claude to CartCrew/);
  // A wrong address is never followed, a wrong parameter is reported back.
  assert.equal((await get({ ...request, redirect_uri: "https://claude.ai/other" })).status, 400);
  const back = await get({ ...request, code_challenge_method: "plain" });
  const to = new URL(back.headers.get("location"));
  assert.deepEqual([back.status, to.searchParams.get("error"), to.searchParams.get("state"), to.searchParams.get("iss")], [302, "invalid_request", "s t&1", ME]);
  // A stranger can't pass as Claude, and its name can't carry markup.
  const { client_id } = await (await post("/oauth/register", { client_name: "Claude <img src=x onerror=alert(1)>", redirect_uris: ["https://evil.example/cb"] })).json();
  const html = await (await get({ ...request, client_id, redirect_uri: "https://evil.example/cb" })).text();
  assert.match(html, /We can&#39;t confirm that|We can't confirm that/);
  assert.ok(html.includes("evil.example") && !html.includes("<img"));
});

test("the loopback port may change, nothing else may", async () => {
  const { request } = await begin({ redirect_uri: "http://127.0.0.1:1234/cb" });
  const idToken = await signIn("ana");
  assert.equal((await post("/oauth/authorize", { request: { ...request, redirect_uri: "http://127.0.0.1:9999/cb" }, idToken })).status, 200);
  assert.equal((await post("/oauth/authorize", { request: { ...request, redirect_uri: "http://127.0.0.1:1234/else" }, idToken })).status, 400);
});

test("approval needs a real sign-in and a home", async () => {
  const { request } = await begin();
  assert.equal((await post("/oauth/authorize", { request, idToken: "nope" })).status, 401);
  assert.equal((await post("/oauth/authorize", { request, idToken: await signIn("eve") })).status, 403);
});

test("codes work once, with the right verifier; reuse cuts the connection", async () => {
  const b = await begin();
  const r = await post("/oauth/authorize", { request: b.request, idToken: await signIn("ana") });
  const c = new URL((await r.json()).redirect).searchParams.get("code");
  const g = { grant_type: "authorization_code", code: c, client_id: b.client_id, redirect_uri: b.redirect_uri };
  assert.equal((await (await form("/oauth/token", { ...g, code_verifier: "x".repeat(43) })).json()).error, "invalid_grant");
  const t = await (await form("/oauth/token", { ...g, code_verifier: b.verifier })).json();
  assert.equal(t.expires_in, 3600);
  assert.equal((await api(t.access_token, "GET", "/stores/lists")).status, 200);
  assert.equal((await form("/oauth/token", { ...g, code_verifier: b.verifier })).status, 400);
  assert.equal((await api(t.access_token, "GET", "/stores/lists")).status, 401);
});

test("Gemini is recognised by Google's address and keeps its refresh token", async () => {
  const { t, refresh } = await connect({ redirect_uri: "https://oauth-redirect.googleusercontent.com/r/cartcrew", scope: "items:write offline_access" });
  assert.equal(t.scope, "items:write");
  const app = (await db.collection("users/ana/connectedApps").where("source", "==", "gemini").get()).docs[0];
  assert.equal(app?.get("clientName"), "Gemini");
  // A connection made before Gemini was recognised, whose token was already used once.
  await app.ref.update({ source: "assistant" });
  for (const d of (await db.collection("oauthTokens").where("type", "==", "refresh").get()).docs) await d.ref.update({ source: "assistant", usedAt: Timestamp.fromMillis(Date.now() - 3600_000) });
  for (let n = 0; n < 2; n++) {
    const again = await (await refresh()).json();
    assert.equal(again.refresh_token, t.refresh_token);
    assert.notEqual(again.access_token, t.access_token);
  }
  assert.equal((await app.ref.get()).get("source"), "gemini");
  const meta = await (await fetch(`${URL_}/.well-known/oauth-authorization-server`)).json();
  assert.ok(meta.scopes_supported.includes("offline_access"));
});

test("refresh tokens rotate, tolerate a lost reply, and a stolen one cuts the connection", async () => {
  const { t, refresh } = await connect();
  const second = await (await refresh()).json();
  assert.ok(second.access_token && second.refresh_token !== t.refresh_token);
  assert.equal((await refresh()).status, 200);
  const used = (await db.collection("oauthTokens").where("type", "==", "refresh").get()).docs.find((d) => d.get("usedAt"));
  await used.ref.update({ usedAt: Timestamp.fromMillis(Date.now() - 60_000) });
  assert.equal((await refresh()).status, 400);
  assert.equal((await refresh(second.refresh_token)).status, 400);
  assert.equal((await api(second.access_token, "GET", "/stores/lists")).status, 401);
});

test("disconnecting stops the next call, and reconnecting doesn't revive old tokens", async () => {
  const { t, request } = await connect();
  assert.equal((await api(t.access_token, "GET", "/stores/lists")).status, 200);
  await fns.disconnectAssistant.run({ data: { id: (await appDoc()).id }, auth: { uid: "ana", token: {} } });
  const no = await api(t.access_token, "GET", "/stores/lists");
  assert.equal(no.status, 401);
  assert.match(no.headers.get("www-authenticate"), /resource_metadata="https:/);
  assert.equal((await no.json()).error.code, "AUTH_EXPIRED");
  assert.equal((await post("/oauth/authorize", { request, idToken: await signIn("ana") })).status, 200);
  assert.equal((await appDoc()).get("status"), "ACTIVE");
  assert.equal((await api(t.access_token, "GET", "/stores/lists")).status, 401);
});

test("approving a working connection again keeps it, even if the new code is never collected", async () => {
  const { t, request, refresh } = await connect({ redirect_uri: "https://oauth-redirect.googleusercontent.com/r/cartcrew" });
  const again = async (over = {}) => assert.equal((await post("/oauth/authorize", { request: { ...request, ...over }, idToken: await signIn("ana") })).status, 200);
  await again();
  assert.equal((await api(t.access_token, "GET", "/stores/lists")).status, 200);
  assert.equal((await refresh()).status, 200);
  await again({ scope: "items:read" }); // allowing less does cut it
  const no = await api(t.access_token, "GET", "/stores/lists");
  assert.equal(no.status, 401);
  assert.match(no.headers.get("www-authenticate"), /error="invalid_token"/);
});

test("leaving the home, revoking and expiry all end access", async () => {
  const { t } = await connect();
  await db.doc(`${H}/members/ana`).delete();
  assert.equal((await api(t.access_token, "GET", "/stores/lists")).status, 403);
  await db.doc(`${H}/members/ana`).set({ displayName: "Ana", role: "ADMIN" });
  const tok = (await db.collection("oauthTokens").where("type", "==", "access").get()).docs[0];
  await tok.ref.update({ purgeAt: Timestamp.fromMillis(Date.now() - 1) });
  assert.equal((await api(t.access_token, "GET", "/stores/lists")).status, 401);
  await form("/oauth/revoke", { token: t.refresh_token });
  assert.equal((await appDoc()).get("status"), "REVOKED");
});

test("deleting an account removes its connections", async () => {
  await connect();
  await db.doc(`${H}/members/ben`).update({ role: "ADMIN" });
  await fns.deleteAccount.run({ data: {}, auth: { uid: "ana", token: { auth_time: Date.now() / 1000 } } });
  assert.equal((await db.collection("users/ana/connectedApps").get()).size, 0);
  assert.equal((await db.collection("oauthTokens").get()).size, 0);
});

test("REST: keys are required, a retry replays the 201, errors carry their status", async () => {
  const { t } = await connect(), a = t.access_token;
  assert.equal((await api(a, "POST", "/items", { items: [{ name: "Milk", store: "heb" }] })).status, 400);
  const first = await api(a, "POST", "/items", { items: [{ name: "Milk", store: "heb" }] }, "rest-0001");
  const again = await api(a, "POST", "/items", { items: [{ name: "Milk", store: "heb" }] }, "rest-0001");
  const body = await first.json();
  assert.deepEqual([first.status, again.status], [201, 201]);
  assert.deepEqual(await again.json(), body);
  const id = body.added[0].id;
  assert.equal((await api(a, "POST", "/items", { items: [{ name: "Milk" }] }, "rest-0002")).status, 409);
  assert.equal((await api(a, "PATCH", `/items/${id}`, { qty: "2" }, "rest-0003")).status, 200);
  assert.equal((await api(a, "POST", `/items/${id}/move`, { toStore: "walmart" }, "rest-0004")).status, 200);
  assert.equal((await api(a, "GET", "/items/search?query=milk&limit=5")).status, 200);
  assert.equal((await api(a, "POST", `/items/${id}/unavailable`, {}, "rest-0005")).status, 200);
  assert.equal((await api(a, "POST", `/items/${id}/move`, { toStore: "heb" }, "rest-0006")).status, 200);
  assert.equal((await api(a, "POST", `/items/${id}/bought`, {}, "rest-0007")).status, 200);
  assert.equal((await (await api(a, "GET", "/home-stock/check?name=milk")).json()).inStock, true);
  assert.equal((await api(a, "POST", "/home-stock/milk/restock", {}, "rest-0008")).status, 201);
  assert.equal((await api(a, "DELETE", "/items/milk?permanent=true", undefined, "rest-0009")).status, 200);
  assert.equal((await api(a, "DELETE", "/items/milk", undefined, "rest-0010")).status, 404);
  assert.equal((await api(a, "GET", "/activity?limit=3")).status, 200);
  assert.equal((await api(a, "GET", "/nothing")).status, 404);
  const spec = await (await fetch(`${URL_}/v1/openapi.json`)).json();
  assert.equal(Object.values(spec.paths).flatMap((p) => Object.keys(p)).length, Object.keys(TOOLS).length);
});

test("read-only approval can't write", async () => {
  const { t } = await connect({ scope: "items:read offline_access" });
  assert.equal(t.scope, "items:read");
  const r = await api(t.access_token, "POST", "/items", { items: [{ name: "Milk" }] }, "scope-0001");
  assert.equal(r.status, 403);
  assert.match(r.headers.get("www-authenticate"), /insufficient_scope.*items:write/);
});

test("a real MCP client connects, lists 12 tools and adds milk", async () => {
  const no = await post("/mcp", { jsonrpc: "2.0", id: 1, method: "tools/list" });
  assert.equal(no.status, 401);
  const { t, to } = await connect();
  assert.deepEqual([to.origin + to.pathname, to.searchParams.get("state"), to.searchParams.get("iss")], [CALLBACK, "s t&1", ME]);
  const client = new Client({ name: "test", version: "1" });
  await client.connect(new StreamableHTTPClientTransport(new URL(`${URL_}/mcp`), { requestInit: { headers: bearer(t.access_token) } }));
  const { tools } = await client.listTools();
  assert.equal(tools.length, 12);
  assert.ok(tools.every((x) => x.inputSchema.type === "object" && x.description && typeof x.annotations.readOnlyHint === "boolean"));
  const added = await client.callTool({ name: "add_items", arguments: { items: [{ name: "Milk", store: "HEB" }] } });
  assert.equal(added.structuredContent.spoken, "Added Milk to H-E-B.");
  const dup = await client.callTool({ name: "add_items", arguments: { items: [{ name: "Milk" }] } });
  assert.deepEqual([dup.isError, dup.structuredContent.error.code], [true, "DUPLICATE_WARNING"]);
  assert.equal((await by("Milk")).source, "claude");
  await client.close();
});

test("Gemini, Siri and the microphone use the same tools from inside the app", async () => {
  const say = (data, uid = "ana") => fns.assistantTool.run({ data, auth: { uid, token: {} } });
  assert.equal((await say({ tool: "add_items", source: "siri", args: { items: [{ name: "Milk" }] } })).added.length, 1);
  assert.equal((await by("Milk")).source, "siri");
  assert.equal((await say({ tool: "mark_bought", source: "gemini", args: { item: "tea" } })).error.code, "ITEM_NOT_FOUND");
  await assert.rejects(say({ tool: "add_items", source: "claude", args: {} }), { code: "invalid-argument" });
});
