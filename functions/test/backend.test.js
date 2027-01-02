// Runs inside `firebase emulators:exec` (npm test). Callables run in-process; Firestore triggers run in the emulator.
const { test, before, beforeEach, after } = require("node:test");
const assert = require("node:assert/strict");
process.env.GCLOUD_PROJECT ??= "demo-cartcrew";
for (const line of require("node:fs").readFileSync(`${__dirname}/../secret.local.example`, "utf8").trim().split("\n")) {
  const [k, v] = line.split("=");
  process.env[k] = v;
}
const fns = require("../lib/index.js");
const { db, stockId, maskPhone, Timestamp } = require("../lib/common.js");
const { summarize, inQuietHours } = require("../lib/activity.js");
const { metersBetween } = require("../lib/stores.js");
const { google } = require("../lib/plan.js");
const { drawWaiting, making } = require("../lib/pictures.js");

const A = "+15125550100", B = "+15125550101", C = "+15125550102";
const as = (uid, phone, data, extra = {}) => ({ data, auth: { uid, token: { phone_number: phone, auth_time: Date.now() / 1000, ...extra } } });
const call = (name, uid, phone, data, extra) => fns[name].run(as(uid, phone, data, extra));
const fails = (p, code) => assert.rejects(p, (e) => { assert.equal(e.code, code, e.message); return true; });
const until = async (fn, what) => {
  for (let i = 0; i < 100; i++) { if (await fn()) return; await new Promise((r) => setTimeout(r, 100)); }
  assert.fail(`timed out: ${what}`);
};
const user = (uid, name) => db.doc(`users/${uid}`).set({ displayName: name, householdId: null });
const home = async () => {
  await user("ana", "Ana");
  return (await call("createHousehold", "ana", A, { name: "The Sharma Home", country: "US", postalCode: "78641" })).householdId;
};
const invite = (hid, phone, role = "MEMBER") => call("sendPhoneInvite", "ana", A, { householdId: hid, phoneE164: phone, role });
const item = (over = {}) => ({ name: "Milk", nameLower: "milk", storeId: "any", category: "groceries", status: "TO_BUY", addedBy: "ana", updatedBy: "ana", updatedAt: Timestamp.now(), alsoTappedBy: [], ...over });

google.token = async () => "test";
before(() => assert.ok(process.env.FIRESTORE_EMULATOR_HOST, "run with npm test"));
beforeEach(async () => { for (const c of await db.listCollections()) await db.recursiveDelete(c); });
after(() => db.terminate());

test("creates a home with an admin, and a code", async () => {
  const hid = await home();
  const h = await db.doc(`households/${hid}`).get();
  assert.match(h.get("backupCode"), /^[2-9A-Z]{6}$/);
  assert.equal(h.get("address"), null);
  assert.equal((await db.doc(`households/${hid}/members/ana`).get()).get("role"), "ADMIN");
  assert.equal((await db.doc("users/ana").get()).get("householdId"), hid);
});

test("two homes: create, join, leave, delete", async () => {
  const one = await home(); await user("ben", "Ben");
  const ana = async () => { const d = (await db.doc("users/ana").get()).data(); return [d.householdId, d.homeIds]; };
  await db.doc("users/ana").set({ displayName: "Ana", householdId: one }); // a profile from before second homes
  const two = (await call("createHousehold", "ana", A, { name: "Pune Home", country: "IN", postalCode: "411001" })).householdId;
  assert.deepEqual(await ana(), [two, [one, two]]);
  const code = async (h) => (await db.doc(`households/${h}`).get()).get("backupCode");
  await call("acceptInvite", "ben", B, { backupCode: await code(one) });
  await call("acceptInvite", "ben", B, { backupCode: await code(two) });
  assert.deepEqual((await db.doc("users/ben").get()).get("homeIds"), [one, two]);
  await call("acceptInvite", "ben", B, { backupCode: await code(one) }); // already in: just opens it
  await call("manageMember", "ana", A, { householdId: two, uid: "ben", action: "remove" }); // not the one they have open
  assert.deepEqual([(await db.doc("users/ben").get()).get("householdId"), (await db.doc("users/ben").get()).get("homeIds")], [one, [one]]);
  await fails(call("deleteAccount", "ana", A, {}), "failed-precondition"); // ana is the only admin where ben still lives
  assert.ok((await db.doc(`households/${two}`).get()).exists);
  await call("manageMember", "ana", A, { householdId: two, uid: "ana", action: "remove" });
  assert.deepEqual(await ana(), [one, [one]]);
  for (let i = 0; i < 4; i++) await call("createHousehold", "ana", A, { name: `Home ${i}`, country: "US", postalCode: "78641" });
  await fails(call("createHousehold", "ana", A, { name: "Sixth", country: "US", postalCode: "78641" }), "failed-precondition");
  await call("manageMember", "ana", A, { householdId: one, uid: "ben", action: "promote" });
  await call("deleteAccount", "ana", A, {});
  assert.deepEqual((await db.collection("households").get()).docs.map((d) => d.id), [one]);
});

test("checks postal codes per country", async () => {
  for (const [country, postalCode, ok] of [["US", "7864", false], ["GB", "SW1A 1AA", true], ["GB", "78641", false], ["IN", "560001", true], ["IN", "060001", false], ["FR", "75001", false]]) {
    const uid = `u${country}${postalCode}`.replace(/ /g, "");
    const p = call("createHousehold", uid, A, { name: "Home", country, postalCode });
    if (ok) await p; else await fails(p, "invalid-argument");
  }
});

test("invite stores no raw phone or token, and joins by link", async () => {
  const hid = await home(); await user("ben", "Ben");
  const inv = await invite(hid, B, "ADMIN");
  const raw = JSON.stringify((await db.doc(`households/${hid}/invitations/${inv.inviteId}`).get()).data());
  assert.ok(!raw.includes(B) && !raw.includes(inv.joinUrl.split("/").pop()));
  assert.equal(inv.smsSent, false);
  assert.equal((await call("getPendingInvites", "ben", B)).invites[0].householdName, "The Sharma Home");
  const token = inv.joinUrl.split("/").pop();
  await fails(call("acceptInvite", "cy", C, { token }), "failed-precondition");
  assert.deepEqual(await call("acceptInvite", "ben", B, { token }), { householdId: hid, role: "ADMIN" });
  assert.equal((await db.doc(`joinCodes/${inv.backupCode}`).get()).exists, false);
  await fails(call("acceptInvite", "ben2", B, { token }), "failed-precondition");
});

test("invite code is tied to the phone; home code is open to any verified phone", async () => {
  const hid = await home();
  const inv = await invite(hid, B);
  await fails(call("acceptInvite", "cy", C, { backupCode: inv.backupCode }), "failed-precondition");
  await fails(call("acceptInvite", "cy", undefined, { backupCode: inv.backupCode }), "failed-precondition");
  const code = (await db.doc(`households/${hid}`).get()).get("backupCode");
  assert.equal((await call("acceptInvite", "cy", C, { backupCode: code.toLowerCase() })).role, "MEMBER");
  await fails(call("acceptInvite", "dee", B, { backupCode: "ZZZZZZ" }), "not-found");
});

test("guessing codes is rate limited", async () => {
  for (let i = 0; i < 10; i++) await fails(call("acceptInvite", "eve", C, { backupCode: "ZZZZZ" + (i % 8 + 2) }), "not-found");
  await fails(call("acceptInvite", "eve", C, { backupCode: "ZZZZZZ" }), "resource-exhausted");
});

test("revoked and expired invites are refused, and the cron expires old ones", async () => {
  const hid = await home();
  const r = await invite(hid, B);
  assert.deepEqual(await call("revokeInvite", "ana", A, { householdId: hid, inviteId: r.inviteId }), { status: "REVOKED" });
  await fails(call("acceptInvite", "ben", B, { token: r.joinUrl.split("/").pop() }), "not-found");
  const e = await invite(hid, B);
  const ref = db.doc(`households/${hid}/invitations/${e.inviteId}`);
  await ref.update({ expiresAt: Timestamp.fromMillis(Date.now() - 1000) });
  await fails(call("acceptInvite", "ben", B, { token: e.joinUrl.split("/").pop() }), "deadline-exceeded");
  await fns.cleanupExpiredInvites.run({});
  assert.equal((await ref.get()).get("status"), "EXPIRED");
});

test("invite limits: admin only, 10 a day, 60 seconds between resends", async () => {
  const hid = await home();
  await fails(call("sendPhoneInvite", "ben", B, { householdId: hid, phoneE164: C, role: "MEMBER" }), "permission-denied");
  await fails(invite(hid, "+1555"), "invalid-argument");
  const first = await invite(hid, B);
  await fails(call("resendInvite", "ana", A, { householdId: hid, inviteId: first.inviteId }), "resource-exhausted");
  await db.doc(`households/${hid}/invitations/${first.inviteId}`).update({ lastSentAt: Timestamp.fromMillis(Date.now() - 61_000) });
  const again = await call("resendInvite", "ana", A, { householdId: hid, inviteId: first.inviteId, phoneE164: B });
  assert.notEqual(again.joinUrl, first.joinUrl);
  for (let i = 0; i < 8; i++) await invite(hid, `+1512555011${i}`);
  await fails(invite(hid, C), "resource-exhausted");
});

test("15 members at most, even when two people join at once", async () => {
  const hid = await home();
  for (let i = 0; i < 13; i++) await db.doc(`households/${hid}/members/m${i}`).set({ role: "MEMBER", displayName: `M${i}` });
  const code = (await db.doc(`households/${hid}`).get()).get("backupCode");
  const r = await Promise.allSettled([call("acceptInvite", "x", B, { backupCode: code }), call("acceptInvite", "y", C, { backupCode: code })]);
  assert.equal(r.filter((x) => x.status === "fulfilled").length, 1);
  assert.equal((await db.collection(`households/${hid}/members`).get()).size, 15);
});

test("a home always keeps an admin", async () => {
  const hid = await home(); await user("ben", "Ben");
  await call("acceptInvite", "ben", B, { token: (await invite(hid, B)).joinUrl.split("/").pop() });
  const manage = (by, phone, uid, action) => call("manageMember", by, phone, { householdId: hid, uid, action });
  await fails(manage("ben", B, "ana", "remove"), "permission-denied");
  await fails(manage("ana", A, "ana", "remove"), "failed-precondition");
  await manage("ana", A, "ben", "promote");
  await manage("ana", A, "ana", "remove");
  assert.equal((await db.doc("users/ana").get()).get("householdId"), null);
  await manage("ben", B, "ben", "remove"); // last one out deletes the home
  assert.equal((await db.doc(`households/${hid}`).get()).exists, false);
});

test("removing someone replaces the home code they know", async () => {
  const hid = await home(); await user("ben", "Ben");
  const code = async () => (await db.doc(`households/${hid}`).get()).get("backupCode");
  const old = await code();
  await call("acceptInvite", "ben", B, { backupCode: old });
  await call("manageMember", "ana", A, { householdId: hid, uid: "ben", action: "remove" });
  assert.notEqual(await code(), old);
  await fails(call("acceptInvite", "ben", B, { backupCode: old }), "not-found");
  await call("acceptInvite", "ben", B, { backupCode: await code() });
});

test("deleting an account needs a fresh sign-in and an admin left behind, then anonymises", async () => {
  const hid = await home(); await user("ben", "Ben");
  await call("acceptInvite", "ben", B, { token: (await invite(hid, B)).joinUrl.split("/").pop() });
  await fails(call("deleteAccount", "ana", A, {}, { auth_time: 1 }), "failed-precondition");
  await fails(call("deleteAccount", "ana", A, {}), "failed-precondition");
  await db.doc(`households/${hid}/items/i1`).set(item({ addedBy: "ben", updatedBy: "ben", status: "BOUGHT", boughtBy: "ben", boughtAt: Timestamp.now() }));
  await until(async () => !(await db.collection(`households/${hid}/activityLogs`).where("type", "==", "ITEM_ADDED").get()).empty, "log");
  await call("deleteAccount", "ben", B, {});
  const i = (await db.doc(`households/${hid}/items/i1`).get()).data();
  assert.deepEqual([i.addedBy, i.boughtBy, i.updatedBy], ["deleted", "deleted", "deleted"]);
  assert.equal((await db.doc("users/ben").get()).exists, false);
  const logs = (await db.collection(`households/${hid}/activityLogs`).get()).docs.map((d) => JSON.stringify(d.data()));
  assert.ok(logs.length && logs.every((l) => !l.includes("Ben") && !l.includes('"ben"')));
});

test("transitionItemStatus follows the state machine and keeps the first buyer", async () => {
  const hid = await home();
  await db.doc(`households/${hid}/members/ben`).set({ role: "MEMBER", displayName: "Ben" });
  await db.doc(`households/${hid}/items/i1`).set(item());
  const go = (uid, toStatus, more) => call("transitionItemStatus", uid, A, { householdId: hid, itemId: "i1", toStatus, ...more });
  await fails(go("eve", "BOUGHT"), "permission-denied");
  await go("ana", "NOT_AVAILABLE", { note: "shelf empty" });
  await fails(go("ana", "BOUGHT"), "aborted");
  await go("ana", "TO_BUY");
  const [x, y] = await Promise.all([go("ana", "BOUGHT"), go("ben", "BOUGHT")]);
  const d = (await db.doc(`households/${hid}/items/i1`).get()).data();
  const second = d.boughtBy === "ana" ? "ben" : "ana";
  assert.deepEqual(d.alsoTappedBy, [second]);
  assert.equal(x.homeStockId ?? y.homeStockId, stockId("milk"));
  assert.equal((await db.collection(`households/${hid}/homeStock`).get()).size, 1);
  await fails(go(second, "TO_BUY"), "aborted");
});

test("item writes drive openCount and the activity feed", async () => {
  const hid = await home();
  const h = db.doc(`households/${hid}`);
  await h.collection("stores").doc("costco").set({ name: "Costco", category: "warehouse", source: "custom", openCount: 0 });
  const count = async (s) => (await h.collection("stores").doc(s).get()).get("openCount");
  await h.collection("items").doc("i1").set(item({ storeId: "costco" }));
  await h.collection("items").doc("i2").set(item({ storeId: "costco", name: "Rice" }));
  await until(async () => (await count("costco")) === 2, "2 open at Costco");
  await h.collection("items").doc("i1").update({ storeId: "any" });
  await until(async () => (await count("costco")) === 1 && (await count("any")) === 1, "moved");
  await h.collection("items").doc("i1").update({ status: "BOUGHT", boughtBy: "ana" });
  await until(async () => (await count("any")) === 0, "bought");
  const logs = async () => (await h.collection("activityLogs").get()).docs.map((d) => `${d.get("actorName")} ${d.get("summary")}`).sort();
  await until(async () => (await logs()).length === 4, "4 logs");
  assert.deepEqual(await logs(), ["Ana added Milk for Costco", "Ana added Rice for Costco", "Ana bought Milk", "Ana moved Milk to Any store"]);
});

test("text messages are limited per phone and per IP", async () => {
  const sms = (phone, ip) => fns.limitOtpSms.run({ additionalUserInfo: { phoneNumber: phone }, ipAddress: ip });
  for (let i = 0; i < 5; i++) await sms(A, `1.1.1.${i}`);
  await assert.rejects(sms(A, "1.1.1.9"), (e) => e.code === "resource-exhausted" && e.details.retryAfter > 3500);
  for (let i = 0; i < 30; i++) await sms(`+151255502${String(i).padStart(2, "0")}`, "2.2.2.2");
  await fails(sms("+15125550299", "2.2.2.2"), "resource-exhausted");
});

test("store search falls back to OSM, then uses the cache", async () => {
  const real = globalThis.fetch; let calls = 0;
  globalThis.fetch = async (url) => {
    calls++;
    return Response.json(String(url).includes("nominatim") ? [{ lat: "30.57", lon: "-97.85" }]
      : { elements: [{ type: "node", id: 1, lat: 30.6, lon: -97.85, tags: { name: "H-E-B", shop: "supermarket" } }, { type: "way", id: 2, center: { lat: 30.571, lon: -97.85 }, tags: { name: "CVS", amenity: "pharmacy" } }] });
  };
  try {
    const q = { country: "US", postalCode: "78641", radiusMeters: 8000 };
    const one = await call("getNearbyStores", "ana", A, q);
    assert.deepEqual([one.cached, ...one.stores.map((s) => s.name)], [false, "CVS", "H-E-B"]);
    const two = await call("getNearbyStores", "ana", A, q);
    assert.deepEqual([two.cached, calls], [true, 7]); // the postal code, Google's five kinds of store, then OSM
    await fails(call("getNearbyStores", "ana", A, { country: "US", lat: 999, lng: 0 }), "invalid-argument");
    globalThis.fetch = async () => { throw new Error("down"); };
    await fails(call("getNearbyStores", "ana", A, { ...q, postalCode: "10001" }), "unavailable");
  } finally { globalThis.fetch = real; }
});

test("stores follow the home to a new address and back", async () => {
  const real = globalThis.fetch;
  globalThis.fetch = async (url) => Response.json(String(url).includes("nominatim")
    ? (String(url).includes("countrycodes=in") ? [{ lat: "12.98", lon: "77.59" }] : [{ lat: "30.57", lon: "-97.85" }])
    : { elements: [{ type: "node", id: 9, lat: 12.98, lon: 77.6, tags: { name: "Nilgiris", shop: "supermarket" } }] });
  try {
    await db.doc("users/mover").set({ displayName: "Mo" });
    const { householdId: hid } = await call("createHousehold", "mover", A, { name: "Mover", country: "US", postalCode: "78642" });
    const home = db.doc(`households/${hid}`), stores = home.collection("stores");
    await stores.doc("heb").set({ name: "H-E-B", category: "supermarket", source: "osm", lat: 30.6, lng: -97.85, distanceMeters: 3000, openCount: 0 });
    await stores.doc("typed").set({ name: "Costco", category: "store", source: "custom", openCount: 0 });
    await home.update({ area: require("firebase-admin/firestore").FieldValue.delete() }); // made before areas were kept
    const move = async (country, postalCode) => {
      await home.update({ country, postalCode });
      const r = await call("getNearbyStores", "mover", A, { country, postalCode, radiusMeters: 12000 });
      return [r.stores.length, ...(await Promise.all(["heb", "typed", "any"].map(async (s) => (await stores.doc(s).get()).get("away"))))];
    };
    assert.deepEqual(await move("IN", "560001"), [1, true, true, undefined]);
    await stores.doc("kirana").set({ name: "Kirana", category: "store", source: "custom", openCount: 0 });
    assert.deepEqual((await move("US", "78642")).slice(1), [false, false, undefined]);
    assert.equal((await stores.doc("kirana").get()).get("away"), true);
    assert.ok((await stores.doc("heb").get()).get("distanceMeters") < 5000);
    globalThis.fetch = async () => { throw new TypeError("fetch failed"); };
    await fails(move("IN", "400050"), "unavailable");
    assert.deepEqual([(await stores.doc("heb").get()).get("away"), (await stores.doc("typed").get()).get("away"), (await stores.doc("kirana").get()).get("away"), (await home.get()).get("area")], [true, true, false, "US_unmeasured"]);
    await fails(move("US", "78642"), "unavailable").catch(() => {}); // back again before anything was measured
    assert.deepEqual([(await stores.doc("heb").get()).get("away"), (await stores.doc("typed").get()).get("away")], [false, false]);
    await home.update({ country: "IN", postalCode: "400050" });
    // Google answers while OpenStreetMap is down.
    globalThis.fetch = async (url, init) => {
      if (!String(url).startsWith("https://places.googleapis.com/")) throw new TypeError("fetch failed");
      assert.equal(init.headers.Authorization, "Bearer test");
      const b = JSON.parse(init.body);
      if (b.textQuery) { assert.equal(b.textQuery, "400050, India"); return Response.json({ places: [{ location: { latitude: 19.06, longitude: 72.83 } }] }); }
      return Response.json((b.rankPreference === "POPULARITY") !== b.includedPrimaryTypes.includes("warehouse_store") ? new Response("wrong order", { status: 400 }) : b.includedPrimaryTypes.includes("pharmacy") ? { places: [{ id: "p1", displayName: { text: "Noble Chemists" }, primaryType: "pharmacy", location: { latitude: 19.061, longitude: 72.831 } }] } : {});
    };
    const r = await call("getNearbyStores", "mover", A, { country: "IN", postalCode: "400050", radiusMeters: 12000 });
    assert.deepEqual([r.stores.map((s) => s.name), (await home.get()).get("area")], [["Noble Chemists"], "IN_400050"]);
  } finally { globalThis.fetch = real; }
});

test("a dish becomes ingredients with likely stores, and bad answers are dropped", async () => {
  const hid = await home();
  await db.doc(`households/${hid}/stores/desi`).set({ name: "Desi Bazaar", category: "store", source: "custom", openCount: 0 });
  const real = globalThis.fetch; let asked, answer;
  google.token = async () => "test";
  globalThis.fetch = async (url, init) => {
    if (String(url).includes("nominatim")) return Response.json([{ lat: "30.57", lon: "-97.85" }]);
    if (String(url).includes("overpass")) return Response.json({ elements: [
      ...Array.from({ length: 9 }, (_, n) => ({ type: "node", id: n, lat: 30.571, lon: -97.85, tags: { name: `Corner ${n}`, shop: "convenience" } })),
      { type: "node", id: 50, lat: 30.64, lon: -97.85, tags: { name: "Ross", shop: "clothes" } }] });
    asked = JSON.parse(JSON.parse(init.body).contents[0].parts[0].text);
    return answer ?? new Response("no", { status: 403 });
  };
  const reply = (items) => Response.json({ candidates: [{ content: { parts: [{ text: JSON.stringify({ items }) }] } }] });
  try {
    answer = reply([
      { name: "Chicken  thighs", qty: "1.5 lb", dish: "Butter chicken", category: "groceries", stores: [0, 0, 99] },
      { name: "chicken thighs", category: "groceries", stores: [] }, { name: "", category: "groceries", stores: [] },
      { name: "Denim jacket", category: "denim", stores: [7] }, { name: "Paneer", category: "groceries", stores: [], newStore: "Costco" },
    ]);
    const { items } = await call("planItems", "ana", A, { text: "butter chicken and a denim jacket" });
    assert.match(asked.stores[0], /^0: Desi Bazaar .*ours/);
    assert.equal(asked.stores.filter((x) => x.includes("Corner")).length, 6);
    assert.match(asked.stores[7], /Ross \(clothes/);
    assert.ok(!JSON.stringify(asked).includes("78641"));
    assert.deepEqual(items.map((i) => [i.name, i.qty, i.dish, i.category, i.stores.map((x) => x.id ?? x.placeId)]), [
      ["Chicken thighs", "1.5 lb", "Butter chicken", "groceries", ["desi"]], ["Denim jacket", null, null, "other", ["osm_node_50"]], ["Paneer", null, null, "groceries", []]]);
    assert.equal(items[2].newStore, "Costco");
    answer = reply([]);
    assert.match((await call("planItems", "ana", A, { text: "sorry about today add" })).question, /doesn't sound like/);
    answer = null;
    await fails(call("planItems", "ana", A, { text: "butter chicken" }), "unavailable");
    await fails(call("planItems", "ana", A, { text: "" }), "invalid-argument");
  } finally { globalThis.fetch = real; }
});

test("similar things get an aisle once for everyone, and a bad answer is dropped", async () => {
  const real = globalThis.fetch; let asked = [], items;
  google.token = async () => "test";
  globalThis.fetch = async (_url, init) => {
    asked.push(JSON.parse(JSON.parse(init.body).contents[0].parts[0].text).items);
    return items ? Response.json({ candidates: [{ content: { parts: [{ text: JSON.stringify({ items }) }] } }] }) : new Response("no", { status: 503 });
  };
  try {
    items = [{ number: 0, aisle: "staples", emoji: "pot" }, { number: 1, aisle: "dairy", emoji: "🥚" }, { number: 2, aisle: "moon", emoji: "🌙" }, { number: 9, aisle: "fruit" }];
    assert.deepEqual((await call("findAisles", "ana", A, { names: ["Toor Dal", "Eggs", "Zzz", "eggs "] })), { places: ["staples", "dairy 🥚", null, "dairy 🥚"], aisles: ["staples", "dairy", null, "dairy"] });
    assert.deepEqual(asked[0], ["0: toor dal", "1: eggs", "2: zzz"]);
    assert.deepEqual((await db.collection("aisles").get()).docs.map((d) => d.data()).sort((a, b) => a.aisle < b.aisle ? -1 : 1), [{ aisle: "dairy", emoji: "🥚" }, { aisle: "staples", emoji: "" }]);
    items = null; // Gemini is down: what is known still comes back
    assert.deepEqual((await call("findAisles", "ben", B, { names: ["eggs", "zzz"] })).aisles, ["dairy", null]);
    assert.deepEqual((await call("findAisles", "ben", B, { names: ["eggs"] })).aisles, ["dairy"]);
    assert.equal(asked.length, 2);
    await fails(call("findAisles", "ana", A, { names: Array(61).fill("x") }), "invalid-argument");
  } finally { globalThis.fetch = real; }
});

test("a product search lists every shop that sells it, the home's own first", async () => {
  const hid = await home();
  await db.doc(`households/${hid}/stores/desi`).set({ name: "Desi Bazaar", category: "store", source: "custom", openCount: 0 });
  const real = globalThis.fetch; let asked, products;
  google.token = async () => "test";
  globalThis.fetch = async (url, init) => {
    if (String(url).includes("nominatim")) return Response.json([{ lat: "30.57", lon: "-97.85" }]);
    if (String(url).includes("overpass")) return Response.json({ elements: [
      { type: "node", id: 1, lat: 30.64, lon: -97.85, tags: { name: "Ross", shop: "clothes" } }, { type: "node", id: 2, lat: 30.58, lon: -97.85, tags: { name: "Walmart", shop: "supermarket" } }] });
    asked = JSON.parse(JSON.parse(init.body).contents[0].parts[0].text);
    return products ? Response.json({ candidates: [{ content: { parts: [{ text: JSON.stringify({ products }) }] } }] }) : new Response("no", { status: 503 });
  };
  try {
    products = [{ name: "bananas", category: "groceries", details: "Sold  loose", emoji: " 🍌", units: ["piece", "barrel", "lb", "lb"], sizes: ["Half Gallon", "Large"], stores: [1, 0, 1, 77] }, { name: "", category: "groceries", details: "", units: [], stores: [] }];
    const r = await call("searchProducts", "ana", A, { text: "banana" });
    assert.match(asked.stores[0], /Desi Bazaar .*ours/);
    assert.ok(!JSON.stringify(asked).includes("78641"));
    assert.equal(r.products.length, 1);
    const { stores, ...p } = r.products[0];
    assert.deepEqual(p, { name: "Bananas", category: "groceries", details: "Sold loose", emoji: "🍌", units: ["piece", "lb"], sizes: ["Large"] });
    assert.deepEqual(stores.map((s) => s.name), ["Desi Bazaar", "Walmart"]);
    products = null;
    await fails(call("searchProducts", "ana", A, { text: "banana" }), "unavailable");
    await fails(call("searchProducts", "ana", A, { text: "x" }), "invalid-argument");
  } finally { globalThis.fetch = real; }
});

test("a picture is made once for each thing, and misses are remembered for a week", async () => {
  const paid = globalThis.fetch;
  globalThis.fetch = async () => { throw new Error("asked while paused"); };
  try { assert.deepEqual(await call("findPictures", "ana", A, { names: ["Banana"] }), { found: 0 }); await drawWaiting.run({}); } finally { globalThis.fetch = paid; }
  making.on = true;
  const real = globalThis.fetch; let asks = 0, drawn = [], down = true;
  google.token = async () => "test";
  const png = await require("sharp")({ create: { width: 64, height: 64, channels: 3, background: "#336699" } }).png().toBuffer();
  const reply = (part) => Response.json({ candidates: [{ content: { parts: [part] } }] });
  const kinds = { "denim jacket": ["denim jacket", "a denim jacket"], "jean jacket": ["denim jacket", "a jean jacket"], "asdf gh": ["", ""] };
  globalThis.fetch = async (url, init) => {
    const text = JSON.parse(init.body).contents[0].parts[0].text;
    if (String(url).includes("-image:")) { if (down) return new Response("broken", { status: 500 }); drawn.push(text); return reply({ inlineData: { mimeType: "image/png", data: png.toString("base64") } }); }
    asks++;
    return reply({ text: JSON.stringify({ items: JSON.parse(text).items.map((l) => l.split(": ")).map(([n, name]) => ({ number: Number(n), kind: kinds[name][0], draw: kinds[name][1] })) }) });
  };
  const at = (n) => db.doc(`pictures/${stockId(n)}`);
  const find = (names) => call("findPictures", "ana", A, { names });
  try {
    assert.deepEqual(await find(["Denim Jacket"]), { found: 0 });
    assert.equal((await at("denim jacket").get()).exists, false); // so that it is tried again
    await fns.drawWaiting.run({}); // still broken, so it waits for the next time
    const waiting = await db.collection("pictureQueue").get();
    assert.deepEqual(waiting.docs.map((d) => [d.get("draw"), d.get("tries")]), [["a denim jacket.", 1]]);
    down = false;
    await waiting.docs[0].ref.update({ next: Timestamp.now() });
    await fns.drawWaiting.run({});
    assert.equal((await db.collection("pictureQueue").get()).size, 0);
    assert.ok((await at("denim jacket").get()).get("bytes"));
    assert.equal(drawn.length, 1);
    drawn = [];
    await at("denim jacket").set({ credit: null, bytes: null }); // from an older version
    assert.deepEqual(await find(["Denim Jacket", "asdf gh", "denim  jacket"]), { found: 1 });
    assert.deepEqual(await find(["Jean jacket"]), { found: 1 });
    assert.equal(drawn.length, 1);
    assert.match(drawn[0], /a denim jacket\. /);
    for (const n of ["denim jacket", "jean jacket"]) {
      const m = await require("sharp")((await at(n).get()).get("bytes")).metadata();
      assert.deepEqual([m.format, m.width, m.height], ["jpeg", 320, 320]);
    }
    await find(["denim jacket", "asdf gh"]);
    assert.equal(asks, 3);
    await at("asdf gh").update({ missedAt: Timestamp.fromMillis(Date.now() - 8 * 86_400_000) });
    await find(["asdf gh"]);
    assert.equal(asks, 4);
    await fails(find("x"), "invalid-argument");
  } finally { globalThis.fetch = real; }
});

test("one shop entered twice becomes one, with every item, and can be taken apart", async () => {
  const hid = await home(), h = db.doc(`households/${hid}`), stores = h.collection("stores"), items = h.collection("items");
  const shop = (id, name, over = {}) => stores.doc(id).set({ name, category: "store", source: "custom", openCount: 0, ...over });
  const at = async (id) => (await items.doc(id).get()).get("storeId");
  await shop("osm", "DB World foods", { source: "osm", lat: 30.57, lng: -97.85, distanceMeters: 900 });
  await items.doc("milk").set(item({ storeId: "osm" }));
  await h.collection("activityLogs").get();
  // H-E-B has two real branches, 3 km apart. A typed entry goes to the nearer one.
  await shop("heb1", "H-E-B plus!", { source: "places", lat: 30.60, lng: -97.85, distanceMeters: 4000 });
  await shop("heb2", "H-E-B plus!", { source: "places", lat: 30.57, lng: -97.86, distanceMeters: 1000 });
  await h.collection("homeStock").doc("s").set({ name: "Besan", preferredStoreId: "typed", inStock: true });
  await items.doc("besan").set(item({ name: "Besan", storeId: "typed", status: "BOUGHT" }));
  await shop("typed", "DB world Foods");
  await shop("maps", "DB World foods", { source: "places", lat: 30.571, lng: -97.851, distanceMeters: 1000 });
  await shop("heb3", "HEB plus");
  // Typed twice, once while the home was in another country.
  await shop("bazaar", "Desi Bazaar", { country: "IN", away: true });
  await shop("bazaar2", "Desi bazaar", { country: "US", away: false });
  const live = async () => (await stores.get()).docs.filter((d) => !d.get("mergedInto")).map((d) => d.id).sort();
  await until(async () => (await live()).join() === "any,bazaar2,heb1,heb2,osm" && (await at("besan")) === "osm", "combined");
  assert.equal((await stores.doc("heb3").get()).get("mergedInto"), "heb2");
  assert.equal((await h.collection("homeStock").doc("s").get()).get("preferredStoreId"), "osm");
  // A phone that was offline still sends an item to the entry that is gone.
  await items.doc("late").set(item({ name: "Sugar", storeId: "typed" }));
  await until(async () => (await at("late")) === "osm" && (await stores.doc("osm").get()).get("openCount") === 2, "forwarded");
  const said = (await h.collection("activityLogs").get()).docs.map((d) => d.get("summary"));
  assert.ok(!said.some((s) => s.startsWith("moved")), said.join());
  await user("ben", "Ben");
  await fails(call("separateStores", "ben", B, { householdId: hid, storeId: "osm" }), "permission-denied");
  await call("separateStores", "ana", A, { householdId: hid, storeId: "osm" });
  assert.deepEqual([await at("milk"), await at("besan"), await at("late")], ["osm", "typed", "typed"]);
  await shop("other", "Costco"); // tidies again, and leaves them apart
  const real = globalThis.fetch;
  globalThis.fetch = async (url) => Response.json(String(url).includes("nominatim") ? [{ lat: "30.57", lon: "-97.85" }] : { elements: [] });
  try { await fns.tidyHomes.run({}); } finally { globalThis.fetch = real; }
  assert.deepEqual(await live(), ["any", "bazaar2", "heb1", "heb2", "maps", "osm", "other", "typed"]);
  assert.equal((await h.get()).get("tidied"), 4);
});

test("the same item from several people is on a list once, with every name and amount", async () => {
  const hid = await home(), h = db.doc(`households/${hid}`), items = h.collection("items");
  await user("ben", "Ben"); await user("cat", "Cat");
  for (const [id, name] of [["ben", "Ben"], ["cat", "Cat"]]) await h.collection("members").doc(id).set({ displayName: name, role: "member" });
  const by = (uid, over) => item({ name: "Milk", storeId: "heb", addedBy: uid, updatedBy: uid, qty: null, notes: null, ...over });
  const open = async () => (await items.where("status", "==", "TO_BUY").get()).docs.map((d) => ({ id: d.id, ...d.data() }));
  await h.collection("stores").doc("heb").set({ name: "H-E-B", openCount: 0 });
  await items.doc("old").set(by("ben", { status: "BOUGHT", boughtBy: "ben" }));
  // All three phones send theirs at the same moment.
  await Promise.all([items.doc("a").set(by("ana", { qty: "2 gallons" })), items.doc("b").set(by("ben", { name: "milk", qty: "1 gallon" })), items.doc("c").set(by("cat", { name: "the Milk", qty: "1 Gallon", notes: "For kheer" }))]);
  await until(async () => (await open()).length === 1 && (await h.collection("stores").doc("heb").get()).get("openCount") === 1, "one milk");
  const [milk] = await open();
  assert.deepEqual([milk.addedBy, ...milk.askedBy].sort(), ["ana", "ben", "cat"]);
  assert.deepEqual(milk.qty.toLowerCase().split(" + ").sort(), ["1 gallon", "2 gallons"]);
  assert.equal(milk.notes, "For kheer");
  // What was there before is kept, and a bought one never counts.
  assert.equal((await items.where("status", "==", "COMBINED").get()).size, 2);
  assert.equal((await items.doc("old").get()).get("status"), "BOUGHT");
  // Another brand or another shop is another thing to buy.
  await items.doc(milk.id).update({ notes: "2%", updatedBy: "ana" });
  await items.doc("d").set(by("ben", { notes: "Horizon organic" }));
  await items.doc("e").set(by("ben", { storeId: "any" }));
  // Once it's bought, anyone can add it again.
  await items.doc(milk.id).update({ status: "BOUGHT", boughtBy: "ana", updatedBy: "ana" });
  await items.doc("f").set(by("cat", { notes: "2%" }));
  // No brand named: the one on the list will do.
  await items.doc("g").set(by("cat"));
  const logs = async () => (await h.collection("activityLogs").get()).docs.map((d) => `${d.get("actorUid")} ${d.get("summary")}`);
  await until(async () => (await logs()).filter((l) => /added/.test(l)).length >= 8, "logs");
  await new Promise((r) => setTimeout(r, 1500));
  assert.deepEqual((await open()).map((i) => i.id).sort(), ["d", "e", "f"]);
  assert.deepEqual((await items.doc("d").get()).get("askedBy"), ["cat"]);
  assert.ok(!(await logs()).some((l) => /deleted|moved/.test(l)), (await logs()).join());
});

test("deleting an item tells the family who did it, once", async () => {
  const hid = await home();
  const ref = db.doc(`households/${hid}/items/d1`), logs = () => db.collection(`households/${hid}/activityLogs`).where("type", "==", "ITEM_DELETED").get();
  await ref.set(item()); await ref.update({ updatedBy: "ana" }); await ref.delete();
  await until(async () => !(await logs()).empty, "delete log");
  const rows = (await logs()).docs;
  assert.deepEqual([rows.length, rows[0].id, rows[0].get("actorUid"), rows[0].get("summary")], [1, "del_d1", "ana", `deleted ${item().name}`]);
});

test("notification text, quiet hours, distance, masking", () => {
  const l = (type, itemId, summary, actorName = "Ana") => ({ type, itemId, summary, actorName, actorUid: "ana" });
  assert.deepEqual(summarize([l("ITEM_ADDED", "1", "added Milk"), l("ITEM_BOUGHT", "1", "bought Milk"), l("ITEM_BOUGHT", "2", "bought Rice"), l("ITEM_REOPENED", "2", "put Rice back"), l("ITEM_ADDED", "3", "added Oops"), l("ITEM_DELETED", "3", "deleted Oops"), l("MEMBER_JOINED", null, "joined the home")]), ["Ana bought Milk", "Ana joined the home"]);
  const q = { start: "22:00", end: "07:00", tz: "America/Chicago" };
  assert.equal(inQuietHours(q, new Date("2027-01-01T05:00:00Z")), true); // 23:00
  assert.equal(inQuietHours(q, new Date("2027-01-01T18:00:00Z")), false); // 12:00
  assert.equal(inQuietHours(undefined), false);
  assert.ok(Math.abs(metersBetween({ lat: 0, lng: 0 }, { lat: 0, lng: 1 }) - 111195) < 10);
  assert.equal(maskPhone("+15125554821"), "+1 •••-•••-4821");
});
