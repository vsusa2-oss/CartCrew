import { logger } from "firebase-functions";
import { onDocumentCreated } from "firebase-functions/v2/firestore";
import { onCall } from "firebase-functions/v2/https";
import { onSchedule } from "firebase-functions/v2/scheduler";
import { compact } from "./assistant/match.js";
import { FieldValue, HttpsError, PLACES_API_KEY, db, household, requireAdmin, requireId, requireUid } from "./common.js";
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
    // A shop with a known place comes first, then the one in use, then the oldest. Shops left behind by a move stay apart.
    live.sort((a, b) => Number(!point(a)) - Number(!point(b)) || (b.get("openCount") ?? 0) - (a.get("openCount") ?? 0) || a.createTime.toMillis() - b.createTime.toMillis());
    const kept: Doc[] = [];
    for (const d of live) {
      const here = point(d);
      const twins = kept.filter((k) => compact(k.get("name")) === compact(d.get("name")) && !!k.get("away") === !!d.get("away")
        && (!here || metersBetween(here, point(k)!) <= SAME_PLACE));
      const twin = twins.sort((a, b) => (a.get("distanceMeters") ?? Infinity) - (b.get("distanceMeters") ?? Infinity))[0];
      if (!twin || !compact(d.get("name"))) { kept.push(d); continue; }
      tx.update(d.ref, { mergedInto: twin.id, away: true });
      tx.set(home.collection("storeMerges").doc(d.id), { into: twin.id, away: !!d.get("away"), itemIds: [], stockIds: [], done: false, at: FieldValue.serverTimestamp() });
    }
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

export const onStoreCreated = onDocumentCreated({ document: "households/{hid}/stores/{sid}", retry: true }, (event) => tidyStores(event.params.hid));

/** Homes from before shops were combined, where shops could also stay hidden after moving away and back. Each is measured again and tidied once. shortcut: reads every home's flag, query for it when there are thousands. */
export const tidyHomes = onSchedule({ schedule: "every 1 hours", secrets: [PLACES_API_KEY], timeoutSeconds: 300 }, async () => {
  for (const h of (await db.collection("households").select("tidied").get()).docs) {
    if (h.get("tidied") === 2) continue;
    try {
      await h.ref.update({ area: FieldValue.delete() });
      await followHome(h.id, "tidyHomes");
      if (!String((await h.ref.get()).get("area")).endsWith("_unmeasured")) await h.ref.update({ tidied: 2 });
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
