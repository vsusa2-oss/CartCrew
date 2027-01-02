// The tester: whole families in the US, the UK and India use CartCrew from sign-up to account deletion.
// A case marked `todo` is a known bug: it is reported but doesn't block a release. Remove the mark with the fix.
// Everyone signs in with a made-up phone number and goes through the same rules and functions as the app.
const { test, before, after } = require("node:test");
const assert = require("node:assert/strict");
const { isDeepStrictEqual } = require("node:util");
process.env.GCLOUD_PROJECT ??= "demo-cartcrew";
for (const line of require("node:fs").readFileSync(`${__dirname}/../secret.local.example`, "utf8").trim().split("\n")) {
  const [k, v] = line.split("=");
  process.env[k] = v;
}
const fns = require("../lib/index.js");
const { db: admin, stockId, normalize, Timestamp } = require("../lib/common.js");
const { callTool, SCOPES } = require("../lib/assistant/engine.js");
const { getMessaging } = require("firebase-admin/messaging");
const { initializeApp, deleteApp } = require("firebase/app");
const fs = require("firebase/firestore");

const project = process.env.GCLOUD_PROJECT, AUTH = "http://127.0.0.1:9099";
const now = fs.serverTimestamp;
const post = async (url, body, headers = {}) => (await fetch(url, { method: "POST", headers: { "Content-Type": "application/json", ...headers }, body: JSON.stringify(body) })).json();
const until = async (what, fn) => {
  for (let i = 0; i < 150; i++) { const v = await fn(); if (v) return v; await new Promise((r) => setTimeout(r, 100)); }
  assert.fail(`timed out: ${what}`);
};
const refused = (p, code) => assert.rejects(p, (e) => { assert.equal(e.code, code, e.message); return true; });
const denied = (p) => refused(p, "permission-denied");

/** One family member's phone. The list changes are the same writes as app/lib/data/lists.dart. */
class Person {
  constructor(name, phone) { Object.assign(this, { name, phone }); }
  async signIn() {
    // The Node build of the Firebase SDK has no phone sign-in, so this asks the same service directly.
    const api = (path, body) => post(`${AUTH}/identitytoolkit.googleapis.com/v1/accounts:${path}?key=fake`, body);
    const { sessionInfo } = await api("sendVerificationCode", { phoneNumber: this.phone, recaptchaToken: "test" });
    const sent = (await (await fetch(`${AUTH}/emulator/v1/projects/${project}/verificationCodes`)).json()).verificationCodes;
    const { code } = sent.filter((c) => c.phoneNumber === this.phone).at(-1);
    this.wrongCode = (await api("signInWithPhoneNumber", { sessionInfo, code: code === "000000" ? "111111" : "000000" })).error?.message;
    const { idToken, localId } = await api("signInWithPhoneNumber", { sessionInfo, code });
    Object.assign(this, { uid: localId, token: idToken, app: initializeApp({ projectId: project, apiKey: "fake" }, `${this.name}-${localId}`) });
    this.db = fs.initializeFirestore(this.app, {});
    fs.connectFirestoreEmulator(this.db, "127.0.0.1", 8080, { mockUserToken: idToken });
    const me = fs.doc(this.db, `users/${this.uid}`);
    await fs.setDoc(me, { displayName: this.name, phoneE164: this.phone, householdId: null, createdAt: now(), email: null, photoUrl: null });
    return this;
  }
  call = async (fn, data = {}) => {
    const { result, error } = await post(`http://127.0.0.1:5001/${project}/us-central1/${fn}`, { data }, { Authorization: `Bearer ${this.token}` });
    if (error) throw Object.assign(new Error(error.message), { code: error.status.toLowerCase().replaceAll("_", "-") });
    return result;
  };
  at = (path) => fs.doc(this.db, `households/${this.hid}${path ? `/${path}` : ""}`);
  get = async (path) => (await fs.getDoc(this.at(path))).data();
  all = async (col) => (await fs.getDocs(fs.collection(this.db, `households/${this.hid}/${col}`))).docs.map((d) => ({ id: d.id, ...d.data() }));
  join = async (data) => { const r = await this.call("acceptInvite", data); this.hid = r.householdId; return r; };
  stamp = () => ({ updatedBy: this.uid, updatedAt: now(), source: "app" });
  blank = (name, storeId, category = "groceries") => ({
    name, nameLower: normalize(name), storeId, category, status: "TO_BUY", addedBy: this.uid, ...this.stamp(),
    qty: null, notes: null, photoUrl: null, linkUrl: null, boughtBy: null, boughtAt: null, alsoTappedBy: [],
  });
  newItem = () => fs.doc(fs.collection(this.db, `households/${this.hid}/items`));
  add = async (name, storeId = "any", more = {}) => {
    const ref = this.newItem();
    await fs.setDoc(ref, { ...this.blank(name, storeId), ...more });
    return ref.id;
  };
  change = (id, patch) => fs.updateDoc(this.at(`items/${id}`), { ...patch, ...this.stamp() });
  async buy(id, name, storeId = "any") {
    const b = fs.writeBatch(this.db);
    b.update(this.at(`items/${id}`), { status: "BOUGHT", boughtBy: this.uid, boughtAt: now(), ...this.stamp() });
    b.set(this.at(`homeStock/${stockId(normalize(name))}`), { name, nameLower: normalize(name), category: "groceries", preferredStoreId: storeId, lastBoughtBy: this.uid, lastBoughtAt: now(), inStock: true });
    const [r] = await Promise.allSettled([b.commit(), fs.updateDoc(this.at(`items/${id}`), { alsoTappedBy: fs.arrayUnion(this.uid) })]);
    if (r.status === "rejected") throw r.reason;
  }
  restock(s) {
    const b = fs.writeBatch(this.db);
    b.set(this.newItem(), this.blank(s.name, s.preferredStoreId, s.category));
    b.update(this.at(`homeStock/${s.id}`), { inStock: false });
    return b.commit();
  }
  delete = async (id) => { await this.change(id, {}); await fs.deleteDoc(this.at(`items/${id}`)); };
  addShop = (s) => fs.setDoc(this.at(`stores/${s.placeId}`), { name: s.name, category: s.category, source: s.source, placeId: s.placeId, distanceMeters: s.distanceMeters, lat: s.lat, lng: s.lng, openCount: 0 });
  say = (tool, args = {}, source = "gemini") => callTool({ uid: this.uid, hid: this.hid, source, scopes: new Set(Object.keys(SCOPES)) }, tool, args);
}

const FAMILIES = [
  { country: "US", postal: "78641", wrongPostal: "560001", phone: (n) => `+1512555${1000 + n}`, center: { lat: 30.57, lng: -97.85 }, shops: ["H-E-B", "Costco", "CVS Pharmacy"], item: "Tortillas", other: "Ranch dressing" },
  { country: "GB", postal: "SW1A 1AA", wrongPostal: "78641", phone: (n) => `+44740012${3000 + n}`, center: { lat: 51.5, lng: -0.14 }, shops: ["Tesco Express", "Sainsbury's", "Boots"], item: "Crumpets", other: "Brown sauce" },
  { country: "IN", postal: "560001", wrongPostal: "SW1A 1AA", phone: (n) => `+91987654${3000 + n}`, center: { lat: 12.97, lng: 77.6 }, shops: ["DMart", "Reliance Fresh", "Apollo Pharmacy"], item: "आटा", other: "Toor dal" },
];
const people = [];
const person = async (f, name, n) => { const p = await new Person(name, f.phone(n)).signIn(); people.push(p); return p; };
/** Saves a store search as if it had been made, because test machines don't ask the real map service. */
const mapOf = (f) => Promise.all([8000, 12000].map((radiusMeters) => admin.doc(`storeCache/v2_${f.country}_${f.postal.replace(/\s/g, "")}_${radiusMeters}`).set({
  country: f.country, postalCode: f.postal, radiusMeters, center: f.center, expiresAt: Timestamp.fromMillis(Date.now() + 3_600_000),
  stores: f.shops.map((name, i) => ({ placeId: `osm_${f.country}_${i}`, name, category: i === 2 ? "pharmacy" : "supermarket", source: "osm", lat: f.center.lat + (i + 1) / 100, lng: f.center.lng })),
})));

before(async () => {
  assert.ok(process.env.FIRESTORE_EMULATOR_HOST, "run with npm test");
  for (const c of await admin.listCollections()) await admin.recursiveDelete(c);
  await Promise.all(FAMILIES.map(mapOf));
});
after(async () => { await Promise.all(people.map((p) => deleteApp(p.app))); await admin.terminate(); });

for (const f of FAMILIES) test(`${f.country} family`, async (t) => {
  const mum = await person(f, "Mum", 1), dad = await person(f, "Dad", 2), kid = await person(f, "Kid", 3), gran = await person(f, "Gran", 4), stranger = await person(f, "Stranger", 5);
  const family = [mum, dad, kid, gran], step = (name, run, options = {}) => t.test(name, options, run);
  let shop, kidInvite;

  await step("UC-01 signing up with a phone number, and a wrong code is refused", async () => {
    assert.equal(mum.wrongCode, "INVALID_CODE");
    assert.equal((await fs.getDoc(fs.doc(mum.db, `users/${mum.uid}`))).data().phoneE164, f.phone(1));
    await denied(fs.getDoc(fs.doc(mum.db, `users/${dad.uid}`)));
  });

  await step("UC-02 creating a home; a postal code from another country is refused", async () => {
    await refused(mum.call("createHousehold", { name: "Home", country: f.country, postalCode: f.wrongPostal }), "invalid-argument");
    mum.hid = (await mum.call("createHousehold", { name: `The ${f.country} Home`, country: f.country, postalCode: f.postal, address: "1 Test Street" })).householdId;
    const h = await mum.get("");
    assert.deepEqual([h.country, h.postalCode, h.address], [f.country, f.postal, "1 Test Street"]);
    assert.equal((await mum.get(`members/${mum.uid}`)).role, "ADMIN");
  });

  await step("UC-03 inviting by phone as admin and as member", async () => {
    const d = await mum.call("sendPhoneInvite", { householdId: mum.hid, phoneE164: dad.phone, role: "ADMIN" });
    kidInvite = await mum.call("sendPhoneInvite", { householdId: mum.hid, phoneE164: kid.phone, role: "MEMBER" });
    assert.match(d.backupCode, /^\d{6}$/);
    await refused(mum.call("sendPhoneInvite", { householdId: mum.hid, phoneE164: mum.phone, role: "MEMBER" }), "invalid-argument");
    await refused(mum.call("resendInvite", { householdId: mum.hid, inviteId: d.inviteId }), "resource-exhausted");
    const rows = JSON.stringify(await mum.all("invitations"));
    assert.ok(!rows.includes(dad.phone) && rows.includes(dad.phone.slice(-4)));
  });

  await step("UC-04 joining by phone match, by link and by home code; a stranger can't use the invite", async () => {
    const token = kidInvite.joinUrl.split("/").pop();
    await refused(stranger.call("acceptInvite", { token }), "failed-precondition");
    await refused(stranger.call("acceptInvite", { backupCode: kidInvite.backupCode }), "failed-precondition");
    const [found] = (await dad.call("getPendingInvites")).invites;
    assert.equal(found.householdName, `The ${f.country} Home`);
    assert.equal((await dad.join({ householdId: found.householdId, inviteId: found.inviteId })).role, "ADMIN");
    assert.equal((await kid.join({ token })).role, "MEMBER");
    assert.equal((await gran.join({ backupCode: (await mum.get("")).backupCode })).role, "MEMBER");
    assert.equal((await kid.all("members")).length, 4);
    await refused(stranger.call("acceptInvite", { token }), "failed-precondition");
  });

  await step("roles: a member can't do what only an admin may", async () => {
    await denied(kid.call("sendPhoneInvite", { householdId: kid.hid, phoneE164: stranger.phone, role: "MEMBER" }));
    await denied(kid.call("manageMember", { householdId: kid.hid, uid: gran.uid, action: "remove" }));
    await denied(kid.call("manageMember", { householdId: kid.hid, uid: kid.uid, action: "promote" }));
    await denied(fs.updateDoc(kid.at(""), { name: "Kid's place" }));
    await denied(fs.updateDoc(kid.at(`members/${kid.uid}`), { role: "ADMIN" }));
    await denied(kid.all("invitations"));
    await fs.updateDoc(dad.at(""), { name: "Our home" }); // the second admin may
  });

  await step("UC-05 finding local shops, and adding one from the map and one by name", async () => {
    const { stores } = await kid.call("getNearbyStores", { country: f.country, postalCode: f.postal, radiusMeters: 8000 });
    assert.deepEqual(stores.map((s) => s.name), f.shops);
    shop = stores[0];
    await kid.addShop(shop);
    await fs.setDoc(gran.at("stores/corner"), { name: "Corner shop", category: "store", source: "custom", openCount: 0 });
    assert.deepEqual((await dad.all("stores")).map((s) => s.name).sort(), ["Any store", "Corner shop", shop.name].sort());
  });

  await step("UC-06 everyone adds items, and the whole family sees them with the right shop count", async () => {
    for (const p of family) await p.add(`${p.name}'s ${f.item}`, shop.placeId, { qty: "2", notes: "size M" });
    for (const p of family) assert.equal((await p.all("items")).filter((i) => i.storeId === shop.placeId).length, 4);
    await until("4 open", async () => (await mum.get(`stores/${shop.placeId}`)).openCount === 4);
    const feed = await until("feed", async () => { const a = (await kid.all("activityLogs")).filter((l) => l.type === "ITEM_ADDED"); return a.length === 4 && a; });
    assert.ok(feed.some((l) => l.actorName === "Gran" && l.summary === `added Gran's ${f.item} for ${shop.name}`));
    await denied(mum.add("x")); // too short
  });

  await step("editing and deleting: any member can, and the feed says who", async () => {
    const id = await kid.add(f.other, "corner");
    await gran.change(id, { qty: "3", notes: "the big one" });
    assert.equal((await mum.get(`items/${id}`)).qty, "3");
    await dad.change(id, { storeId: shop.placeId });
    await gran.delete(id);
    await until("delete in feed", async () => (await mum.all("activityLogs")).some((l) => l.type === "ITEM_DELETED" && l.actorName === "Gran"));
    await until("count back to 4", async () => (await mum.get(`stores/${shop.placeId}`)).openCount === 4);
  });

  await step("UC-07 buying moves an item to Home Stock, and only the buyer can undo it", async () => {
    const id = await kid.add(f.other, shop.placeId);
    await dad.buy(id, f.other, shop.placeId);
    const s = await gran.get(`homeStock/${stockId(normalize(f.other))}`);
    assert.deepEqual([s.inStock, s.lastBoughtBy, s.preferredStoreId], [true, dad.uid, shop.placeId]);
    await denied(kid.change(id, { status: "TO_BUY", boughtBy: null, boughtAt: null }));
    await dad.change(id, { status: "TO_BUY", boughtBy: null, boughtAt: null });
    await dad.buy(id, f.other, shop.placeId);
  });

  await step("UC-08 not in the shop, then moved to another shop", async () => {
    const id = await mum.add("Batteries", shop.placeId);
    await kid.change(id, { status: "NOT_AVAILABLE" });
    await denied(kid.change(id, { status: "BOUGHT", boughtBy: kid.uid, boughtAt: now() }));
    await gran.change(id, { status: "TO_BUY", storeId: "corner" });
    await until("feed has both", async () => { const a = (await mum.all("activityLogs")).map((l) => l.type); return a.includes("ITEM_NOT_AVAILABLE") && a.includes("ITEM_MOVED"); });
    assert.equal((await mum.get(`items/${id}`)).storeId, "corner");
  });

  await step("UC-09 running low puts stock back on the list, once", async () => {
    const id = stockId(normalize(f.other)), s = { id, ...(await kid.get(`homeStock/${id}`)) };
    await kid.restock(s);
    await denied(gran.restock(s));
    const open = (await mum.all("items")).filter((i) => i.name === f.other && i.status === "TO_BUY");
    assert.deepEqual(open.map((i) => [i.addedBy, i.storeId]), [[kid.uid, shop.placeId]]);
  });

  await step("UC-10 two people tick the same thing offline: the first to reconnect gets the credit", async () => {
    const id = await mum.add("Light bulbs", "corner", { notes: "warm" });
    for (const p of [dad, gran]) { await p.get(`items/${id}`); await fs.disableNetwork(p.db); }
    const d = dad.buy(id, "Light bulbs", "corner"), g = gran.buy(id, "Light bulbs", "corner"), note = gran.change(id, { notes: "LED" });
    g.catch(() => {});
    const cached = await fs.getDocFromCache(gran.at(`items/${id}`));
    assert.equal(cached.data().status, "BOUGHT"); // shown at once, with no signal
    assert.equal((await kid.get(`items/${id}`)).status, "TO_BUY");
    await fs.enableNetwork(dad.db); await d;
    await fs.enableNetwork(gran.db); await denied(g); await note;
    const i = await until("both recorded", async () => { const x = await kid.get(`items/${id}`); return x.alsoTappedBy.length === 2 && x; });
    assert.deepEqual([i.status, i.boughtBy, i.notes], ["BOUGHT", dad.uid, "LED"]);
    assert.equal((await kid.all("homeStock")).filter((s) => s.nameLower === "light bulbs").length, 1);
  });

  await step("UC-AI every family member can use an assistant", async () => {
    const r = await kid.say("add_items", { items: [{ name: "Honey", store: shop.name.toLowerCase() }, { name: f.other }] });
    assert.deepEqual([r.added[0].store, r.warnings[0].code], [shop.name, "DUPLICATE_WARNING"]);
    assert.match((await gran.say("mark_bought", { item: "honey" }, "siri")).spoken, /bought by you/);
    assert.match((await mum.say("check_home_stock", { name: "honey" })).spoken, /^Yes, Honey was bought by Gran/);
    assert.match((await dad.say("search_items", { query: "honey" })).spoken, /bought by Gran/);
    await dad.say("restock_from_home_stock", { item: "honey" });
    await kid.say("mark_not_available", { item: "honey" });
    await kid.say("move_item_store", { item: "honey", toStore: "corner shop" });
    await mum.say("edit_item", { item: "honey", qty: "2 jars" });
    assert.match((await gran.say("get_store_list", { store: "corner shop" })).spoken, /Honey/);
    assert.deepEqual((await gran.say("get_nearby_stores")).stores.map((s) => s.name), f.shops);
    await mum.say("delete_item", { item: "honey" });
    await until("via Siri", async () => (await mum.say("get_recent_activity", { item: "honey", limit: 20 })).activity.some((a) => a.who === "Gran" && a.via === "siri"));
    await assert.rejects(callTool({ uid: stranger.uid, hid: mum.hid, source: "gemini", scopes: new Set(Object.keys(SCOPES)) }, "get_store_list", {}), { code: "HOUSEHOLD_ACCESS_DENIED" });
  });

  await step("notifications go to everyone else, not in quiet hours", async () => {
    const user = (p, more) => fs.updateDoc(fs.doc(p.db, `users/${p.uid}`), { fcmTokens: [`token-${p.name}`], ...more });
    await user(mum); await user(dad);
    await user(gran, { quietHours: { start: "00:00", end: "24:00", tz: "Asia/Kolkata" } });
    await admin.doc(`households/${mum.hid}/activityLogs/n1`).set({ type: "ITEM_ADDED", actorUid: mum.uid, actorName: "Mum", summary: "added Salt", itemId: "n", createdAt: Timestamp.now() });
    const m = getMessaging(), real = m.sendEachForMulticast;
    let sent = [];
    m.sendEachForMulticast = async (x) => { sent.push(x); return { successCount: 1, responses: x.tokens.map(() => ({})) }; };
    // Emulators have no task queue, so earlier activity may still be clearing the same batch in the background.
    try {
      await until("only Dad is told", async () => {
        sent = [];
        await admin.doc(`notifyBatches/${mum.hid}`).set({ logIds: ["n1"] });
        await fns.sendNotificationBatch.run({ data: { hid: mum.hid } });
        return isDeepStrictEqual(sent.map((x) => [x.tokens[0], x.notification.body]), [["token-Dad", "Mum added Salt"]]);
      });
    } finally { m.sendEachForMulticast = real; }
  });

  await step("a stranger sees and changes nothing", async () => {
    stranger.hid = mum.hid;
    for (const c of ["items", "stores", "members", "homeStock", "activityLogs", "invitations"]) await denied(stranger.all(c));
    await denied(stranger.get(""));
    await denied(stranger.add("Spam"));
    await denied(stranger.call("transitionItemStatus", { householdId: mum.hid, itemId: "x", toStatus: "BOUGHT" }));
  });

  await step("UC-11 promote, demote, remove, leave and delete an account", async () => {
    const manage = (by, who, action) => by.call("manageMember", { householdId: mum.hid, uid: who.uid, action });
    await manage(mum, gran, "promote");
    await manage(gran, dad, "demote");
    await denied(manage(dad, kid, "remove"));
    await manage(gran, kid, "remove");
    await denied(kid.all("items")); await denied(kid.add("Sneaky"));
    await refused(kid.call("acceptInvite", { token: kidInvite.joinUrl.split("/").pop() }), "failed-precondition");
    await manage(mum, gran, "demote");
    await refused(manage(mum, mum, "remove"), "failed-precondition");
    await refused(mum.call("deleteAccount"), "failed-precondition");
    await gran.call("deleteAccount");
    const rows = JSON.stringify([await mum.all("items"), await mum.all("homeStock"), (await mum.all("activityLogs")).map((l) => [l.actorUid, l.actorName])]);
    assert.ok(!rows.includes(gran.uid) && rows.includes("Deleted Member"));
    await manage(dad, dad, "remove");
    await manage(mum, mum, "remove");
    assert.equal((await admin.doc(`households/${mum.hid}`).get()).exists, false);
    await mum.call("createHousehold", { name: "Fresh start", country: f.country, postalCode: f.postal });
  });
});

test("moving the home from the US to India", async (t) => {
  const [us, , india] = FAMILIES, mover = await person(us, "Mover", 9);
  const step = (name, run, options = {}) => t.test(name, options, run);
  mover.hid = (await mover.call("createHousehold", { name: "On the move", country: "US", postalCode: us.postal })).householdId;
  const shops = (f) => mover.call("getNearbyStores", { country: f.country, postalCode: f.postal, radiusMeters: 8000 });
  await mover.addShop((await shops(us)).stores[0]);
  await fs.updateDoc(mover.at(""), { country: "IN", postalCode: india.postal });

  await step("the search finds Indian shops", async () => assert.deepEqual((await shops(india)).stores.map((s) => s.name), india.shops));
  await step("an assistant is offered Indian shops nearby", async () => assert.deepEqual((await mover.say("get_nearby_stores")).stores.map((s) => s.name), india.shops));
  await step("the old US shop is kept but no longer offered", async () => {
    await mover.addShop((await shops(india)).stores[0]);
    assert.equal((await mover.get("stores/osm_US_0")).away, true);
    assert.deepEqual((await mover.say("get_nearby_stores")).homeStores, [india.shops[0]]);
    await assert.rejects(mover.say("add_items", { items: [{ name: "Rice", store: us.shops[0] }] }), { code: "STORE_NOT_FOUND" });
  });
  await step("moving back brings the US shop back and hides the Indian one", async () => {
    await fs.updateDoc(mover.at(""), { country: "US", postalCode: us.postal });
    await shops(us);
    assert.deepEqual([(await mover.get("stores/osm_US_0")).away, (await mover.get("stores/osm_IN_0")).away], [false, true]);
  });
  await step("a home can't be saved with another country's postal code", () => denied(fs.updateDoc(mover.at(""), { country: "GB", postalCode: "560001" })));
});

test("one person in a US home and an Indian home", async (t) => {
  const [us, , india] = FAMILIES, mum = await person(us, "Mum", 30), kid = await person(us, "Kid", 31), nani = await person(india, "Nani", 32);
  const step = (name, run) => t.test(name, run), me = (p) => fs.doc(p.db, `users/${p.uid}`);
  const texas = mum.hid = (await mum.call("createHousehold", { name: "Texas", country: "US", postalCode: us.postal })).householdId;
  await kid.join({ backupCode: (await mum.get("")).backupCode });
  await mum.add("Tortillas");
  const pune = mum.hid = (await mum.call("createHousehold", { name: "India", country: "IN", postalCode: india.postal })).householdId;
  await nani.join({ backupCode: (await mum.get("")).backupCode });
  await nani.add("Atta");
  const names = async (p) => (await p.all("items")).map((i) => i.name);

  await step("each home keeps its own list and people", async () => {
    assert.deepEqual(await names(mum), ["Atta"]);
    mum.hid = texas;
    assert.deepEqual(await names(mum), ["Tortillas"]);
    assert.equal((await mum.all("members")).length, 2);
  });
  await step("people in only one home can't see or open the other", async () => {
    for (const [p, other] of [[kid, pune], [nani, texas]]) {
      const own = p.hid;
      p.hid = other; await denied(p.all("items")); await denied(p.add("Sneaky")); p.hid = own;
      await denied(fs.updateDoc(me(p), { householdId: other }));
    }
  });
  await step("switching between them works both ways", async () => {
    for (const householdId of [texas, pune, texas]) await fs.updateDoc(me(mum), { householdId });
  });
  await step("an admin of one home has no say in the other", async () => {
    await mum.call("manageMember", { householdId: texas, uid: kid.uid, action: "promote" });
    await denied(kid.call("manageMember", { householdId: pune, uid: nani.uid, action: "remove" }));
  });
  await step("leaving one home keeps the other", async () => {
    await mum.call("manageMember", { householdId: pune, uid: nani.uid, action: "promote" });
    await mum.call("manageMember", { householdId: pune, uid: mum.uid, action: "remove" });
    mum.hid = pune; await denied(mum.all("items")); mum.hid = texas;
    assert.deepEqual(await names(mum), ["Tortillas"]);
  });
});

for (const f of FAMILIES) test(`${f.country}: several people want the same thing`, async (t) => {
  const [mum, dad, kid] = await Promise.all(["Mum", "Dad", "Kid"].map((name, i) => person(f, name, 40 + i)));
  const step = (name, run, options = {}) => t.test(name, options, run);
  mum.hid = (await mum.call("createHousehold", { name: "Same", country: f.country, postalCode: f.postal })).householdId;
  for (const p of [dad, kid]) await p.join({ backupCode: (await mum.get("")).backupCode });
  const [a, b] = (await mum.call("getNearbyStores", { country: f.country, postalCode: f.postal, radiusMeters: 8000 })).stores;
  await mum.addShop(a); await mum.addShop(b);
  const open = async (name, p = dad) => (await p.all("items")).filter((i) => i.status === "TO_BUY" && i.nameLower.includes(name.toLowerCase()));
  const settled = (name, n) => until(`${n} of ${name}`, async () => (await open(name)).length === n);
  const still = async (name, n) => { await new Promise((r) => setTimeout(r, 1200)); assert.equal((await open(name)).length, n); };

  await step("it is on the list once, with every name and amount", async () => {
    await Promise.all([mum.add("Milk", a.placeId, { qty: "2 litres" }), dad.add("milk", a.placeId, { qty: "1 litre" }), kid.add("the Milk", a.placeId)]);
    await settled("milk", 1);
    const [milk] = await open("milk", kid);
    assert.deepEqual(new Set([milk.addedBy, ...milk.askedBy]), new Set([mum.uid, dad.uid, kid.uid]));
    assert.deepEqual(milk.qty.split(" + ").sort(), ["1 litre", "2 litres"]);
    await until("counted once", async () => (await kid.get(`stores/${a.placeId}`)).openCount === 1);
    assert.equal((await kid.say("search_items", { query: "milk" })).results.length, 1);
  });
  await step("a local name in its own script is matched too", async () => {
    await mum.add(f.item, a.placeId); await kid.add(f.item, a.placeId);
    await settled(f.item, 1);
  });
  await step("other brands, other sizes of clothes and other shops stay separate", async () => {
    await mum.add("Yogurt", a.placeId, { notes: "Plain" }); await dad.add("Yogurt", a.placeId, { notes: "Mango" });
    await mum.add("Socks", a.placeId, { category: "clothing", notes: "Size 4" }); await dad.add("Socks", a.placeId, { category: "clothing" });
    await mum.add("Bread", a.placeId); await dad.add("Bread", b.placeId);
    for (const x of ["yogurt", "socks", "bread"]) await still(x, 2);
  });
  await step("moving one to the other's shop makes them one", async () => {
    const at = (await open("bread")).find((i) => i.storeId === b.placeId);
    await kid.change(at.id, { storeId: a.placeId });
    await settled("bread", 1);
  });
  await step("once bought, it can be added again", async () => {
    await dad.buy((await open("milk"))[0].id, "Milk", a.placeId);
    await kid.add("Milk", a.placeId);
    await still("milk", 1);
  });
  await step("anyone can edit or delete an item that several people asked for", async () => {
    await mum.add("Butter", a.placeId); await dad.add("Butter", a.placeId);
    await settled("butter", 1);
    const [{ id }] = await open("butter");
    await kid.change(id, { qty: "2" });
    await mum.delete(id);
    assert.equal((await open("butter")).length, 0);
  });
  await step("an assistant adding more keeps it once", async () => {
    await mum.add("Rice", a.placeId, { qty: "1 kg" });
    await assert.rejects(kid.say("add_items", { items: [{ name: "rice", store: a.name }] }), { code: "DUPLICATE_WARNING" });
    await kid.say("add_items", { items: [{ name: "rice", store: a.name, qty: "5 kg" }], forceAdd: true });
    await settled("rice", 1);
    await until("both amounts", async () => (await open("rice"))[0].qty === "1 kg + 5 kg");
  });
  await step("ticking your own copy after it was joined to someone else's still counts as bought", async () => {
    // A phone that was offline sends the addition and the tick one after the other.
    await mum.add("Ghee", a.placeId);
    const mine = await kid.add("Ghee", a.placeId);
    await settled("ghee", 1);
    await kid.buy(mine, "Ghee", a.placeId);
    await settled("ghee", 0);
  });
  await step("one or many is the same thing", async () => {
    await mum.add("Cookies", a.placeId); await dad.add("Cookie", a.placeId);
    await settled("cookie", 1);
  });
  await step("nobody can claim that someone else asked", () => denied(kid.add("Cake", a.placeId, { askedBy: [mum.uid] })));
});

test("smaller checks", async (t) => {
  const p = await person(FAMILIES[0], "Checker", 20), q = await person(FAMILIES[0], "Helper", 21);
  const step = (name, run, options = {}) => t.test(name, options, run);
  p.hid = (await p.call("createHousehold", { name: "Checks", country: "US", postalCode: "78641" })).householdId;
  await q.join({ backupCode: (await p.get("")).backupCode });

  await step("undoing Bought through the function also takes it out of Home Stock", async () => {
    const id = await p.add("Cereal"), go = (toStatus) => p.call("transitionItemStatus", { householdId: p.hid, itemId: id, toStatus });
    await go("BOUGHT"); await go("TO_BUY");
    assert.notEqual((await p.get(`homeStock/${stockId("cereal")}`))?.inStock, true);
  });
  await step("nobody can record that someone else bought a thing", () =>
    denied(fs.setDoc(q.at("homeStock/fake"), { name: "Cake", nameLower: "cake", category: "groceries", preferredStoreId: "any", lastBoughtBy: p.uid, lastBoughtAt: now(), inStock: true })));
  await step("someone who is already in the home can't be invited again", () =>
    assert.rejects(p.call("sendPhoneInvite", { householdId: p.hid, phoneE164: q.phone, role: "MEMBER" })));
  await step("an assistant gives the day in the family's own time zone", async () => {
    // 7 pm on New Year's Eve in Texas is already 2027 in UTC.
    await admin.doc(`households/${p.hid}/homeStock/late`).set({ name: "Fireworks", nameLower: "fireworks", category: "other", preferredStoreId: "any", lastBoughtBy: p.uid, lastBoughtAt: Timestamp.fromDate(new Date("2027-01-01T01:00:00Z")), inStock: true });
    assert.match((await p.say("check_home_stock", { name: "fireworks" })).spoken, /2026-12-31/);
  });
  await step("an item that is unavailable can still be cancelled by voice", async () => {
    await p.change(await p.add("Blue tie"), { status: "NOT_AVAILABLE" });
    await p.say("delete_item", { item: "blue tie" });
  });
});
