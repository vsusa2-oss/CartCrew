import { logger } from "firebase-functions";
import { onDocumentCreated } from "firebase-functions/v2/firestore";
import { onCall } from "firebase-functions/v2/https";
import { onSchedule } from "firebase-functions/v2/scheduler";
import { compact, itemKey } from "./assistant/match.js";
import { DAY, FieldValue, HttpsError, PLACES_API_KEY, Timestamp, db, household, requireAdmin, requireId, requireUid } from "./common.js";
import { followHome, metersBetween } from "./stores.js";

/** Two maps can place one shop this far apart. Branches of a chain are further from each other. */
const SAME_PLACE = 500;
const PAGE = 200;
type Doc = FirebaseFirestore.DocumentSnapshot;
const point = (d: Doc) => (d.get("lat") == null || d.get("lng") == null ? null : { lat: d.get("lat") as number, lng: d.get("lng") as number });

/**
 * Combines entries for the same shop: the same name, and at the same place where both places are known. The extra entry stays,
 * hidden and with `mergedInto`, so a phone that was offline can still send items to it. storeMerges remembers what moved.
 */
export async function tidyStores(hid: string) {
  const home = household(hid), stores = home.collection("stores");
  const combined = await db.runTransaction(async (tx) => {
    const live = (await tx.get(stores)).docs.filter((d) => d.id !== "any" && !d.get("mergedInto") && !d.get("separate"));
    // A shop with a known place comes first, then one near the home, then the one in use, then the oldest.
    live.sort((a, b) => Number(!point(a)) - Number(!point(b)) || Number(!!a.get("away")) - Number(!!b.get("away")) || (b.get("openCount") ?? 0) - (a.get("openCount") ?? 0) || a.createTime.toMillis() - b.createTime.toMillis());
    const kept: Doc[] = [];
    for (const d of live) {
      const here = point(d);
      const twins = kept.filter((k) => compact(k.get("name")) === compact(d.get("name"))
        // A typed name has no place, so it can't be told from another with that name, unless that would hide a shop that is in use here.
        && (here ? metersBetween(here, point(k)!) <= SAME_PLACE : !k.get("away") || !!d.get("away")));
      const twin = twins.sort((a, b) => (a.get("distanceMeters") ?? Infinity) - (b.get("distanceMeters") ?? Infinity))[0];
      if (!twin || !compact(d.get("name"))) { kept.push(d); continue; }
      tx.update(d.ref, { mergedInto: twin.id, away: true });
      tx.set(home.collection("storeMerges").doc(d.id), { into: twin.id, away: !!d.get("away"), itemIds: [], stockIds: [], done: false, at: FieldValue.serverTimestamp() });
    }
    const left = kept.filter((d) => kept.some((k) => k !== d && compact(k.get("name")) === compact(d.get("name"))));
    if (left.length) logger.info("Shops with one name kept apart", { shops: left.map((d) => `${d.get("source")} ${d.get("away") ? "away" : "near"} ${d.get("distanceMeters") ?? "no distance"}`).join("; ") });
    return live.length - kept.length;
  });
  if (combined) logger.info("Shops combined", { combined });
  // Also finishes what an earlier run was stopped in.
  for (const m of (await home.collection("storeMerges").where("done", "==", false).get()).docs) {
    while (await moveSome(hid, m.ref)) { /* the next page */ }
  }
}

function moveSome(hid: string, merge: FirebaseFirestore.DocumentReference): Promise<boolean> {
  const home = household(hid);
  return db.runTransaction(async (tx) => {
    const m = await tx.get(merge);
    if (!m.exists || m.get("done")) return false;
    const [items, stock] = await Promise.all([
      tx.get(home.collection("items").where("storeId", "==", merge.id).limit(PAGE)), tx.get(home.collection("homeStock").where("preferredStoreId", "==", merge.id).limit(PAGE)),
    ]);
    for (const d of items.docs) tx.update(d.ref, { storeId: m.get("into") });
    for (const d of stock.docs) tx.update(d.ref, { preferredStoreId: m.get("into") });
    const more = items.size === PAGE || stock.size === PAGE, ids = (q: FirebaseFirestore.QuerySnapshot) => FieldValue.arrayUnion(...q.docs.map((d) => d.id));
    tx.update(merge, { done: !more, ...(items.size ? { itemIds: ids(items) } : {}), ...(stock.size ? { stockIds: ids(stock) } : {}) });
    return more;
  });
}

/** An item sent to an entry that was combined meanwhile goes on to the shop that stayed. */
export async function forwardItem(hid: string, iid: string, storeId: string) {
  const home = household(hid);
  await db.runTransaction(async (tx) => {
    const ref = home.collection("items").doc(iid), merge = home.collection("storeMerges").doc(storeId);
    const [item, m] = await Promise.all([tx.get(ref), tx.get(merge)]);
    if (!item.exists || item.get("storeId") !== storeId || !m.exists) return;
    tx.update(ref, { storeId: m.get("into") });
    tx.update(merge, { itemIds: FieldValue.arrayUnion(iid) });
  });
}

const parts = (s: string | null | undefined, by: RegExp) => (s ?? "").split(by).map((p) => p.trim()).filter(Boolean);
/** Every different part once: "2 gallons" and "1 gallon" become "2 gallons + 1 gallon". */
const joined = (a: string[], b: string[], by: string) => [...a, ...b.filter((p) => !a.some((q) => q.toLowerCase() === p.toLowerCase()))].join(by) || null;
/** For these, "for kids" or no size at all can mean a different thing. */
const exact = (d: Doc) => ["clothing", "pharmacy"].includes(d.get("category"));
const details = (d: Doc) => parts(d.get("notes"), /,/).filter((p) => exact(d) || !/^for /i.test(p)).map((p) => p.toLowerCase()).sort().join();
/** Another size or brand is another thing. Someone who named none is happy with the one that was named. What it's for, such as "For butter chicken", doesn't matter. */
const sameKind = (a: Doc, b: Doc) => details(a) === details(b) || (!exact(a) && !exact(b) && (!details(a) || !details(b)));

/** What the two items become as one, or null when they are different things. The app's Item.plus() must match. */
function together(a: Doc, b: Doc) {
  if (a.get("storeId") !== b.get("storeId") || itemKey(a.get("name")) !== itemKey(b.get("name")) || !sameKind(a, b)) return null;
  if (["linkUrl", "photoUrl"].some((f) => a.get(f) && b.get(f) && a.get(f) !== b.get(f))) return null;
  const qty = joined(parts(a.get("qty"), / \+ /), parts(b.get("qty"), / \+ /), " + "), notes = joined(parts(a.get("notes"), /,/), parts(b.get("notes"), /,/), ", ");
  if ((qty ?? "").length > 40 || (notes ?? "").length > 500) return null; // never lose part of what someone asked for
  const askedBy = [...new Set<string>([...(a.get("askedBy") ?? []), b.get("addedBy"), ...(b.get("askedBy") ?? [])])].filter((u) => u !== a.get("addedBy"));
  return { qty, notes, askedBy, linkUrl: a.get("linkUrl") ?? b.get("linkUrl") ?? null, photoUrl: a.get("photoUrl") ?? b.get("photoUrl") ?? null };
}

/** One open item for one thing at one shop, with everyone who asked for it. Bought items never count. The others stay for 30 days as COMBINED, on no list, so a tick from a phone that was offline still counts. */
export async function tidyItems(hid: string, storeId?: string) {
  const home = household(hid), open = home.collection("items").where("status", "==", "TO_BUY");
  const combined = await db.runTransaction(async (tx) => {
    const docs = (await tx.get(storeId ? open.where("storeId", "==", storeId) : open)).docs.sort((a, b) => a.createTime.toMillis() - b.createTime.toMillis() || a.id.localeCompare(b.id));
    const kept: Doc[] = [];
    let n = 0;
    for (const d of docs) {
      const i = n < PAGE ? kept.findIndex((k) => together(k, d)) : -1;
      if (i < 0) { kept.push(d); continue; }
      const k = kept[i], now = together(k, d)!, combinedIds = [...(k.get("combined") ?? []), d.id];
      // Later twins are compared with what this one has become.
      kept[i] = { id: k.id, ref: k.ref, get: (f: string) => (f === "combined" ? combinedIds : f in now ? now[f as keyof typeof now] : k.get(f)) } as Doc;
      tx.update(d.ref, { status: "COMBINED", mergedInto: k.id, purgeAt: Timestamp.fromMillis(Date.now() + 30 * DAY) });
      n++;
    }
    for (const k of kept) if (k.get("combined") && !docs.includes(k as (typeof docs)[0])) {
      tx.update(k.ref, { ...Object.fromEntries(["qty", "notes", "askedBy", "linkUrl", "photoUrl", "combined"].map((f) => [f, k.get(f) ?? null])) });
    }
    return n;
  });
  if (combined) logger.info("Items combined", { combined });
}

/** Someone ticked an item that had been combined meanwhile. The one on the list gets the tick, or the credit for a second shopper. */
export async function forwardTick(hid: string, iid: string) {
  const items = household(hid).collection("items");
  await db.runTransaction(async (tx) => {
    const mine = await tx.get(items.doc(iid));
    if (!mine.get("mergedInto") || !["BOUGHT", "NOT_AVAILABLE"].includes(mine.get("status"))) return;
    let real = mine;
    while (real.get("mergedInto")) real = await tx.get(items.doc(real.get("mergedInto")));
    const status = mine.get("status") as string, f = (name: string) => mine.get(name) ?? null;
    // Deleted meanwhile, but it was bought, so it counts by itself.
    if (!real.exists && status === "BOUGHT") return void tx.update(mine.ref, { mergedInto: FieldValue.delete(), purgeAt: FieldValue.delete() });
    if (real.get("status") === "TO_BUY") {
      tx.update(real.ref, { status, updatedBy: f("updatedBy"), updatedAt: f("updatedAt"), source: f("source"), ...(status === "BOUGHT" ? { boughtBy: f("boughtBy"), boughtAt: f("boughtAt") } : {}) });
    } else if (real.get("status") === "BOUGHT" && status === "BOUGHT" && real.get("boughtBy") !== f("boughtBy")) {
      tx.update(real.ref, { alsoTappedBy: FieldValue.arrayUnion(f("boughtBy")) });
    }
    tx.update(mine.ref, { status: "COMBINED", boughtBy: null, boughtAt: null });
  });
}

export const onStoreCreated = onDocumentCreated({ document: "households/{hid}/stores/{sid}", retry: true }, (event) => tidyStores(event.params.hid));

/** Homes from before shops were combined, where shops could also stay hidden after moving away and back. Each is measured again and tidied once. shortcut: reads every home's flag, query for it when there are thousands. */
export const tidyHomes = onSchedule({ schedule: "every 1 hours", secrets: [PLACES_API_KEY], timeoutSeconds: 300 }, async () => {
  for (const h of (await db.collection("households").select("tidied").get()).docs) {
    if (h.get("tidied") === 4) continue;
    try {
      await h.ref.update({ area: FieldValue.delete() });
      await followHome(h.id, "tidyHomes");
      if (!String((await h.ref.get()).get("area")).endsWith("_unmeasured")) {
        await tidyItems(h.id);
        await h.ref.update({ tidied: 4 });
      }
    } catch (e) {
      logger.error("Shops weren't combined", { error: String(e) });
    }
  }
});

/** Takes combined shops apart again, and keeps them apart. Items that have moved on since stay where they are. */
export const separateStores = onCall(async (req) => {
  const uid = requireUid(req), hid = requireId(req.data?.householdId, "householdId"), into = requireId(req.data?.storeId, "storeId");
  const home = household(hid);
  await db.runTransaction((tx) => requireAdmin(hid, uid, tx));
  const merges = (await home.collection("storeMerges").where("into", "==", into).get()).docs;
  if (!merges.length) throw new HttpsError("not-found", "This shop wasn't combined with another.");
  await home.collection("stores").doc(into).update({ separate: true });
  for (const m of merges) {
    const from = home.collection("stores").doc(m.id);
    await from.update({ mergedInto: FieldValue.delete(), away: m.get("away"), separate: true });
    for (const [name, field, ids] of [["items", "storeId", m.get("itemIds")], ["homeStock", "preferredStoreId", m.get("stockIds")]] as [string, string, string[]][]) {
      for (let i = 0; i < ids.length; i += PAGE) {
        await db.runTransaction(async (tx) => {
          const docs = await tx.getAll(...ids.slice(i, i + PAGE).map((id) => home.collection(name).doc(id)));
          for (const d of docs) if (d.exists && d.get(field) === into) tx.update(d.ref, { [field]: m.id });
        });
      }
    }
    await m.ref.delete();
  }
  return { separated: merges.length };
});
