const { test, before, beforeEach, after } = require("node:test");
const fs = require("node:fs");
const { initializeTestEnvironment, assertFails, assertSucceeds } = require("@firebase/rules-unit-testing");
const { doc, getDoc, setDoc, updateDoc, deleteDoc, writeBatch, serverTimestamp, arrayUnion, arrayRemove, Timestamp, collection, getDocs } = require("firebase/firestore");

let env, ana, ben, eve;
const P = "households/h1";
const now = serverTimestamp;
const newItem = (uid, over = {}) => ({ name: "Milk", nameLower: "milk", storeId: "any", category: "groceries", status: "TO_BUY", addedBy: uid, updatedBy: uid, updatedAt: now(), qty: null, notes: null, boughtBy: null, boughtAt: null, alsoTappedBy: [], source: "app", ...over });
const stock = (uid, inStock = true) => ({ name: "Milk", nameLower: "milk", category: "groceries", preferredStoreId: "any", lastBoughtBy: uid, lastBoughtAt: now(), inStock });
const buy = (db, uid) => {
  const b = writeBatch(db);
  b.update(doc(db, `${P}/items/i1`), { status: "BOUGHT", boughtBy: uid, boughtAt: now(), updatedBy: uid, updatedAt: now(), source: "app" });
  b.set(doc(db, `${P}/homeStock/s1`), stock(uid), { merge: true });
  return b.commit();
};
const patch = (db, uid, p) => updateDoc(doc(db, `${P}/items/i1`), { ...p, updatedBy: uid, updatedAt: now(), source: "app" });

before(async () => {
  env = await initializeTestEnvironment({ projectId: "demo-rules", firestore: { rules: fs.readFileSync(`${__dirname}/../../firestore.rules`, "utf8") } });
  ana = env.authenticatedContext("ana", { phone_number: "+15125550100" }).firestore();
  ben = env.authenticatedContext("ben").firestore();
  eve = env.authenticatedContext("eve").firestore();
});
beforeEach(async () => {
  await env.clearFirestore();
  await env.withSecurityRulesDisabled(async (c) => {
    const db = c.firestore();
    await setDoc(doc(db, P), { name: "Home", country: "US", postalCode: "78641", plan: "free", backupCode: "ABC234", createdBy: "ana" });
    await setDoc(doc(db, `${P}/members/ana`), { role: "ADMIN", displayName: "Ana" });
    await setDoc(doc(db, `${P}/members/ben`), { role: "MEMBER", displayName: "Ben" });
    await setDoc(doc(db, `${P}/invitations/v1`), { status: "PENDING" });
    await setDoc(doc(db, `${P}/stores/any`), { name: "Any store", category: "any", source: "custom", openCount: 0 });
    await setDoc(doc(db, `${P}/items/i1`), { ...newItem("ana"), updatedAt: Timestamp.now() });
    await setDoc(doc(db, "joinCodes/ABC234"), { householdId: "h1" });
  });
});
after(() => env.cleanup());

test("outsiders see and change nothing", async () => {
  for (const p of [P, `${P}/members/ana`, `${P}/items/i1`, `${P}/stores/any`, `${P}/invitations/v1`, "joinCodes/ABC234", "users/ana", "storeCache/US_78641_12000", "oauthTokens/x", "oauthClients/x", "rateLimits/x", "idempotency/x", "notifyBatches/h1"]) await assertFails(getDoc(doc(eve, p)));
  await assertSucceeds(getDoc(doc(eve, "pictures/x")));
  await assertFails(getDocs(collection(eve, "pictures")));
  await assertFails(setDoc(doc(ana, "pictures/x"), { credit: "x" }));
  await assertFails(getDocs(collection(eve, `${P}/items`)));
  await assertFails(setDoc(doc(eve, `${P}/items/x`), newItem("eve")));
  await assertFails(setDoc(doc(eve, `${P}/members/eve`), { role: "ADMIN", displayName: "Eve" }));
});

test("members can't raise their role, plan or quota; only admins see invites", async () => {
  await assertFails(updateDoc(doc(ben, `${P}/members/ben`), { role: "ADMIN" }));
  await assertSucceeds(updateDoc(doc(ben, `${P}/members/ben`), { lastActiveAt: now() }));
  await assertFails(updateDoc(doc(ana, P), { plan: "family_annual" }));
  await assertFails(updateDoc(doc(ben, P), { name: "Ben's" }));
  await assertSucceeds(updateDoc(doc(ana, P), { name: "New name" }));
  await assertSucceeds(updateDoc(doc(ana, P), { address: "12 Oak St, Leander TX" }));
  await assertSucceeds(updateDoc(doc(ana, P), { address: null }));
  await assertFails(updateDoc(doc(ana, P), { address: "x".repeat(201) }));
  await assertFails(getDoc(doc(ben, `${P}/invitations/v1`)));
  await assertSucceeds(getDoc(doc(ana, `${P}/invitations/v1`)));
});

test("users can't claim a phone or a home", async () => {
  const mine = (o) => ({ displayName: "A", phoneE164: null, householdId: null, createdAt: now(), ...o });
  await assertFails(setDoc(doc(ana, "users/ana"), mine({ phoneE164: "+15125550999" })));
  await assertFails(setDoc(doc(ana, "users/ana"), mine({ householdId: "h1" })));
  await assertSucceeds(setDoc(doc(ana, "users/ana"), mine({ phoneE164: "+15125550100" })));
  await assertFails(updateDoc(doc(ana, "users/ana"), { householdId: "h2" }));
  await assertFails(updateDoc(doc(ana, "users/ana"), { homeIds: ["h2"] }));
  await assertSucceeds(updateDoc(doc(ana, "users/ana"), { householdId: "h1" })); // opens a home she belongs to
  await assertFails(updateDoc(doc(ana, "users/ana"), { householdId: null }));
  await assertSucceeds(updateDoc(doc(ana, "users/ana"), { fcmTokens: arrayUnion("t") }));
});

test("items: valid shape, own attribution, legal transitions", async () => {
  await assertSucceeds(setDoc(doc(ben, `${P}/items/i2`), newItem("ben")));
  await assertFails(setDoc(doc(ben, `${P}/items/i3`), newItem("ana")));
  await assertFails(setDoc(doc(ben, `${P}/items/i3`), newItem("ben", { status: "BOUGHT" })));
  await assertFails(setDoc(doc(ben, `${P}/items/i3`), newItem("ben", { linkUrl: "javascript:alert(1)" })));
  await assertFails(setDoc(doc(ben, `${P}/items/i3`), newItem("ben", { extra: 1 })));
  await assertFails(patch(ben, "ben", { addedBy: "ben" }));
  await assertSucceeds(patch(ben, "ben", { notes: "2%" }));
  await assertSucceeds(patch(ben, "ben", { status: "NOT_AVAILABLE" }));
  await assertFails(patch(ben, "ben", { status: "BOUGHT", boughtBy: "ben", boughtAt: now() }));
  await assertSucceeds(patch(ben, "ben", { status: "TO_BUY", storeId: "any" }));
  await assertSucceeds(patch(ben, "ben", { status: "NO_LONGER_NEEDED", dismissedBy: "ben" }));
  await assertSucceeds(patch(ben, "ben", { status: "TO_BUY" }));
  await assertFails(deleteDoc(doc(ana, `${P}/items/i1`))); // ben changed it last
  await assertFails(deleteDoc(doc(eve, `${P}/items/i1`)));
  await assertSucceeds(deleteDoc(doc(ben, `${P}/items/i2`)));
  await assertSucceeds(buy(ana, "ana"));
  await assertSucceeds(patch(ben, "ben", {})); // stamps it, whatever its status
  await assertFails(deleteDoc(doc(ana, `${P}/items/i1`)));
  await assertSucceeds(deleteDoc(doc(ben, `${P}/items/i1`)));
});

test("only the server says who else asked for an item", async () => {
  await assertFails(setDoc(doc(ben, `${P}/items/i9`), newItem("ben", { askedBy: ["ana"] })));
  await assertFails(updateDoc(doc(ben, `${P}/items/i1`), { askedBy: ["ana"], updatedBy: "ben", updatedAt: now() }));
});

test("second BOUGHT never replaces the first, and is recorded", async () => {
  await assertSucceeds(buy(ana, "ana"));
  await assertFails(buy(ben, "ben"));
  await assertSucceeds(updateDoc(doc(ben, `${P}/items/i1`), { alsoTappedBy: arrayUnion("ben") }));
  await assertFails(updateDoc(doc(ben, `${P}/items/i1`), { alsoTappedBy: arrayUnion("ana") }));
  await assertFails(patch(ben, "ben", { status: "TO_BUY", boughtBy: null, boughtAt: null }));
  await assertSucceeds(updateDoc(doc(ben, `${P}/items/i1`), { alsoTappedBy: arrayRemove("ben") }));
  await assertSucceeds(patch(ana, "ana", { status: "TO_BUY", boughtBy: null, boughtAt: null }));
});

test("home stock can only be restocked once; feed and counts are read-only", async () => {
  await assertSucceeds(buy(ana, "ana"));
  await assertSucceeds(updateDoc(doc(ana, `${P}/homeStock/s1`), { inStock: false }));
  await assertFails(updateDoc(doc(ben, `${P}/homeStock/s1`), { inStock: false }));
  await assertFails(setDoc(doc(ana, `${P}/activityLogs/x`), { summary: "fake" }));
  await assertFails(updateDoc(doc(ana, `${P}/stores/any`), { openCount: 9 }));
  await assertSucceeds(setDoc(doc(ana, `${P}/stores/c1`), { name: "Kirana", category: "store", source: "custom", openCount: 0, colorHex: "#123456" }));
  await assertSucceeds(setDoc(doc(ana, `${P}/stores/c2`), { name: "DMart", category: "store", source: "custom", openCount: 0, country: "IN" }));
  await assertFails(setDoc(doc(ana, `${P}/stores/c3`), { name: "Bad", category: "store", source: "custom", openCount: 0, country: "XX" }));
});

test("the app can't claim an assistant made a change, or approve an assistant itself", async () => {
  await assertFails(updateDoc(doc(ana, `${P}/items/i1`), { qty: "2", updatedBy: "ana", updatedAt: now(), source: "claude" }));
  await assertSucceeds(updateDoc(doc(ana, `${P}/items/i1`), { qty: "2", updatedBy: "ana", updatedAt: now(), source: "app" }));
  await assertFails(setDoc(doc(ana, "users/ana/connectedApps/x"), { status: "ACTIVE" }));
  await assertSucceeds(getDoc(doc(ana, "users/ana/connectedApps/x")));
  await assertFails(getDoc(doc(ben, "users/ana/connectedApps/x")));
  await assertFails(getDoc(doc(ana, "oauthTokens/x")));
});
