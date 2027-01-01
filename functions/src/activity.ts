import type { Transaction } from "firebase-admin/firestore";
import { getFunctions } from "firebase-admin/functions";
import { getMessaging } from "firebase-admin/messaging";
import { logger } from "firebase-functions";
import { type Change, type DocumentSnapshot, type FirestoreEvent, onDocumentCreated, onDocumentWritten } from "firebase-functions/v2/firestore";
import { onCall } from "firebase-functions/v2/https";
import { onTaskDispatched } from "firebase-functions/v2/tasks";
import { DAY, FieldValue, HttpsError, Timestamp, db, household, normalize, requireId, requireMember, requireUid, stockId } from "./common.js";
import { forwardItem, forwardTick, tidyItems } from "./tidy.js";

type Log = { type: string; actorUid: string; actorName: string; summary: string; itemId?: string; storeId?: string; source?: string; plan?: string };

/** `summary` never contains the actor's name, so deleting an account can anonymise the log. */
export function addLog(tx: Transaction, hid: string, id: string, { plan, ...log }: Log) {
  tx.set(household(hid).collection("activityLogs").doc(id), {
    itemId: null, storeId: null, source: "app", ...log, createdAt: FieldValue.serverTimestamp(),
    // Firestore's TTL policy deletes the row at purgeAt. Paid plans keep history.
    ...(plan === "free" ? { purgeAt: Timestamp.fromMillis(Date.now() + 90 * DAY) } : {}),
  });
}

type Item = { combined?: string[]; mergedInto?: string; linkUrl?: string | null; photoUrl?: string | null; name: string; nameLower: string; storeId: string; status: string; category: string; updatedBy: string; boughtBy?: string | null; boughtAt?: Timestamp | null; alsoTappedBy?: string[]; source?: string; qty?: string | null; notes?: string | null };

/** Owns openCount and the activity feed for every item change, including ones synced from an offline queue. */
export const onItemWritten = onDocumentWritten({ document: "households/{hid}/items/{iid}", retry: true }, async (event) => {
  await recordChange(event);
  const before = event.data?.before.data() as Item | undefined, after = event.data?.after.data() as Item | undefined;
  const changed = (["status", "storeId", "name", "qty", "notes", "linkUrl", "photoUrl"] as const).some((f) => (before?.[f] ?? null) !== (after?.[f] ?? null));
  if (after?.mergedInto && changed) await forwardTick(event.params.hid, event.params.iid);
  if (after?.status === "TO_BUY" && changed) await tidyItems(event.params.hid, after.storeId);
});

async function recordChange(event: FirestoreEvent<Change<DocumentSnapshot> | undefined, { hid: string; iid: string }>) {
  const before = event.data?.before.data() as Item | undefined, after = event.data?.after.data() as Item | undefined;
  const { hid, iid } = event.params;
  const moved = before?.status !== after?.status || before?.storeId !== after?.storeId;
  const edited = !!before && !!after && (before.name !== after.name || (before.qty ?? null) !== (after.qty ?? null) || (before.notes ?? null) !== (after.notes ?? null));
  if (!moved && !edited) return;

  const stores = new Set(moved ? [before?.storeId, after?.storeId].filter((s): s is string => !!s) : []);
  for (const sid of stores) {
    // Recounting instead of incrementing stays right when an event is delivered twice.
    await db.runTransaction(async (tx) => {
      const ref = household(hid).collection("stores").doc(sid);
      const [store, open] = await Promise.all([
        tx.get(ref), tx.get(household(hid).collection("items").where("storeId", "==", sid).where("status", "==", "TO_BUY").count()),
      ]);
      if (store.exists) tx.update(ref, { openCount: open.data().count });
    });
  }
  // The person who asked is in the feed already, when their own item was added.
  if ((after ?? before)!.mergedInto || (before && after && before.combined?.length !== after.combined?.length)) return;
  // Combining two entries for one shop is housekeeping, not something a person did.
  const shop = async (id?: string) => (id ? (await household(hid).collection("stores").doc(id).get()).get("mergedInto") as string | undefined : undefined);
  if (after && before && before.storeId !== after.storeId && before.status === after.status && await shop(before.storeId) === after.storeId) return;
  if (after && await shop(after.storeId)) await forwardItem(hid, iid, after.storeId);
  const now = after ?? before!; // a deleted item was stamped by whoever deleted it just before

  await db.runTransaction(async (tx) => {
    const [home, member, store] = await Promise.all([
      tx.get(household(hid)), tx.get(household(hid).collection("members").doc(now.updatedBy)),
      tx.get(household(hid).collection("stores").doc(now.storeId)),
    ]);
    if (!home.exists) return;
    if (!after) {
      // The assistants' delete writes this same row itself.
      const id = `del_${iid}`;
      if ((await tx.get(household(hid).collection("activityLogs").doc(id))).exists) return;
      return addLog(tx, hid, id, {
        type: "ITEM_DELETED", summary: `deleted ${now.name}`, actorUid: now.updatedBy, actorName: member.get("displayName") ?? "Former member",
        itemId: iid, storeId: now.storeId, source: now.source ?? "app", plan: home.get("plan"),
      });
    }
    const at = after.storeId === "any" ? "" : ` at ${store.get("name") ?? "a store"}`;
    const [type, summary] =
      !moved ? ["ITEM_EDITED", `updated ${after.name}${after.qty ? ` (${after.qty})` : ""}`]
      : !before ? ["ITEM_ADDED", `added ${after.name}${at && ` for ${store.get("name") ?? "a store"}`}`]
      : after.status === "BOUGHT" ? ["ITEM_BOUGHT", `bought ${after.name}${at}`]
      : after.status === "NOT_AVAILABLE" ? ["ITEM_NOT_AVAILABLE", `couldn't find ${after.name}${at}`]
      : after.status === "NO_LONGER_NEEDED" ? ["ITEM_SKIPPED", `skipped ${after.name}`]
      : before.storeId !== after.storeId ? ["ITEM_MOVED", `moved ${after.name} to ${store.get("name") ?? "another store"}`]
      : ["ITEM_REOPENED", `put ${after.name} back on the list`];
    addLog(tx, hid, event.id.replaceAll("/", "_"), {
      type, summary, actorUid: after.updatedBy, actorName: member.get("displayName") ?? "Former member",
      itemId: iid, storeId: after.storeId, source: after.source ?? "app", plan: home.get("plan"),
    });
  });
}

const NEXT: Record<string, string[]> = {
  TO_BUY: ["BOUGHT", "NOT_AVAILABLE", "NO_LONGER_NEEDED"],
  NOT_AVAILABLE: ["TO_BUY", "NO_LONGER_NEEDED"], NO_LONGER_NEEDED: ["TO_BUY"], BOUGHT: ["TO_BUY"],
};

/**
 * Online version of the item state machine. The app writes to Firestore directly because callables
 * can't be queued offline; firestore.rules enforces the same transitions there.
 */
export const transitionItemStatus = onCall(async (req) => {
  const uid = requireUid(req);
  const hid = requireId(req.data?.householdId, "householdId"), iid = requireId(req.data?.itemId, "itemId");
  const to = req.data?.toStatus as string;
  const storeId = req.data?.storeId == null ? null : requireId(req.data.storeId, "storeId");
  const note = req.data?.note == null ? null : String(req.data.note).slice(0, 500);
  if (typeof to !== "string" || !Object.hasOwn(NEXT, to)) throw new HttpsError("invalid-argument", "Unknown status.");
  return transition(uid, hid, iid, to, { storeId, note });
});

export function transition(uid: string, hid: string, iid: string, to: string, { storeId, note, source = "app" }: { storeId?: string | null; note?: string | null; source?: string }) {
  return db.runTransaction(async (tx) => {
    await requireMember(hid, uid, tx);
    const ref = household(hid).collection("items").doc(iid);
    const snap = await tx.get(ref);
    if (!snap.exists) throw new HttpsError("not-found", "That item no longer exists.");
    const item = snap.data() as Item;
    if (to === "BOUGHT" && item.status === "BOUGHT") {
      if (item.boughtBy !== uid) tx.update(ref, { alsoTappedBy: FieldValue.arrayUnion(uid) });
      return { item: { ...item, id: iid, alsoTappedBy: item.boughtBy === uid ? item.alsoTappedBy ?? [] : [...new Set([...(item.alsoTappedBy ?? []), uid])] } };
    }
    if (!NEXT[item.status]?.includes(to) || (item.status === "BOUGHT" && item.boughtBy !== uid)) {
      throw new HttpsError("aborted", `This item is already ${item.status}.`);
    }
    if (storeId && !(await tx.get(household(hid).collection("stores").doc(storeId))).exists) throw new HttpsError("invalid-argument", "Unknown store.");
    // Taking back a purchase also takes it out of Home Stock, unless it was bought again since.
    const stock = household(hid).collection("homeStock").doc(stockId(normalize(item.name)));
    const had = item.status === "BOUGHT" ? await tx.get(stock) : null;
    const now = FieldValue.serverTimestamp();
    const patch: Record<string, unknown> = { status: to, updatedBy: uid, updatedAt: now, source };
    if (storeId) patch.storeId = storeId;
    if (note != null) patch.notes = note;
    if (to === "NO_LONGER_NEEDED") patch.dismissedBy = uid;
    if (item.status === "BOUGHT") Object.assign(patch, { boughtBy: null, boughtAt: null });
    if (had?.get("inStock") && had.get("lastBoughtBy") === uid && had.get("lastBoughtAt")?.isEqual(item.boughtAt)) tx.update(stock, { inStock: false });
    let homeStockId: string | undefined;
    if (to === "BOUGHT") {
      Object.assign(patch, { boughtBy: uid, boughtAt: now });
      homeStockId = stock.id;
      tx.set(stock, {
        name: item.name, nameLower: normalize(item.name), category: item.category, preferredStoreId: storeId ?? item.storeId,
        lastBoughtBy: uid, lastBoughtAt: now, inStock: true,
      }, { merge: true });
    }
    tx.update(ref, patch);
    return { item: { id: iid, name: item.name, status: to, storeId: storeId ?? item.storeId }, ...(homeStockId ? { homeStockId } : {}) } as { item: Record<string, unknown>; homeStockId?: string };
  });
}

/** The first log in a quiet home opens a 60-second window; later ones join it. */
export const dispatchNotifications = onDocumentCreated({ document: "households/{hid}/activityLogs/{lid}", retry: true }, async (event) => {
  const { hid, lid } = event.params;
  const ref = db.doc(`notifyBatches/${hid}`);
  const opened = await db.runTransaction(async (tx) => {
    const exists = (await tx.get(ref)).exists;
    tx.set(ref, { logIds: FieldValue.arrayUnion(lid) }, { merge: true });
    return !exists;
  });
  if (!opened) return;
  try {
    await getFunctions().taskQueue("sendNotificationBatch").enqueue({ hid }, { scheduleDelaySeconds: 60 });
  } catch (e) {
    await ref.delete(); // otherwise no later log would open a new window
    throw e;
  }
});

/** "22:00" to "07:00" in the person's own time zone; the range may cross midnight. */
export function inQuietHours(q: { start?: string; end?: string; tz?: string } | undefined, now = new Date()): boolean {
  if (!q?.start || !q.end) return false;
  try {
    const t = new Intl.DateTimeFormat("en-GB", { hour: "2-digit", minute: "2-digit", hourCycle: "h23", timeZone: q.tz }).format(now);
    return q.start <= q.end ? t >= q.start && t < q.end : t >= q.start || t < q.end;
  } catch {
    return false; // unknown time zone
  }
}

const VIA: Record<string, string> = { gemini: "Gemini", chatgpt: "ChatGPT", claude: "Claude", siri: "Siri" };
type LogRow = { source?: string; type: string; actorUid: string; actorName: string; summary: string; itemId: string | null };
/** One line per item, in its latest state. An item that was ticked and undone, or added and deleted, within the window is left out. */
export function summarize(logs: LogRow[]): string[] {
  const byItem = new Map<string, LogRow[]>();
  logs.forEach((l, i) => byItem.set(l.itemId ?? `_${i}`, [...(byItem.get(l.itemId ?? `_${i}`) ?? []), l]));
  return [...byItem.values()].flatMap((rows) => {
    const last = rows.at(-1)!;
    return (last.type === "ITEM_REOPENED" && rows.length > 1) || (last.type === "ITEM_DELETED" && rows[0].type === "ITEM_ADDED") ? [] : [`${last.actorName} ${last.summary}${VIA[last.source ?? ""] ? ` via ${VIA[last.source!]}` : ""}`];
  });
}

export const sendNotificationBatch = onTaskDispatched({ retryConfig: { maxAttempts: 3 } }, async (req) => {
  const hid = requireId(req.data?.hid, "hid");
  const ref = db.doc(`notifyBatches/${hid}`);
  const ids = await db.runTransaction(async (tx) => {
    const d = await tx.get(ref);
    tx.delete(ref);
    return (d.get("logIds") ?? []) as string[];
  });
  if (!ids.length) return;
  const h = household(hid);
  const [home, members, ...logs] = await Promise.all([h.get(), h.collection("members").get(), ...ids.map((id) => h.collection("activityLogs").doc(id).get())]);
  const rows = logs.filter((l) => l.exists).sort((a, b) => a.get("createdAt").toMillis() - b.get("createdAt").toMillis()).map((l) => l.data() as LogRow);

  for (const m of members.docs) {
    const lines = summarize(rows.filter((r) => r.actorUid !== m.id));
    const user = await db.doc(`users/${m.id}`).get();
    const tokens = (user.get("fcmTokens") ?? []) as string[];
    if (!lines.length || !tokens.length || inQuietHours(user.get("quietHours"))) continue;
    const body = lines.slice(0, 3).join("\n") + (lines.length > 3 ? `\nand ${lines.length - 3} more` : "");
    const res = await getMessaging().sendEachForMulticast({
      tokens, notification: { title: home.get("name"), body }, data: { householdId: hid }, android: { collapseKey: hid },
    });
    const stale = tokens.filter((_, i) => ["messaging/registration-token-not-registered", "messaging/invalid-registration-token"].includes(res.responses[i].error?.code ?? ""));
    if (stale.length) await user.ref.update({ fcmTokens: FieldValue.arrayRemove(...stale) });
    logger.info("Notified", { hid, sent: res.successCount, pruned: stale.length });
  }
});
