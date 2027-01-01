import { z } from "zod";
import { FieldValue, HttpsError, Timestamp, db, household, normalize, rateLimit, sha256, stockId, MINUTE, DAY } from "../common.js";
import { addLog, transition } from "../activity.js";
import { followHome, lookupStores, mixed } from "../stores.js";
import { MAYBE, MATCH, compact, pick, pickStore, similarity, type StoreRow } from "./match.js";

export type Scope = "items:read" | "items:write" | "stock:read" | "stores:read";
export const SCOPES: Record<Scope, string> = {
  "items:read": "See your shopping lists and family activity",
  "items:write": "Add, change, buy and remove items",
  "stock:read": "See what you have at home",
  "stores:read": "See stores near your home",
};
export type Source = "app" | "gemini" | "chatgpt" | "claude" | "siri" | "in_app_voice" | "assistant";
export type Ctx = { uid: string; hid: string; source: Source; scopes: Set<string> };

const HTTP = {
  AUTH_EXPIRED: 401, HOUSEHOLD_ACCESS_DENIED: 403, ITEM_NOT_FOUND: 404, STORE_NOT_FOUND: 404, ITEM_AMBIGUOUS: 409, DUPLICATE_WARNING: 409,
  IN_STOCK_WARNING: 409, SYNC_CONFLICT: 409, VALIDATION_ERROR: 400, RATE_LIMITED: 429,
} as const;
export type Code = keyof typeof HTTP;
export class ToolError extends Error {
  constructor(readonly code: Code, message: string, readonly details: Record<string, unknown> = {}) { super(message); }
  get status() { return HTTP[this.code]; }
  toJSON() { return { error: { code: this.code, message: this.message, ...this.details } }; }
}

export const CATEGORIES = ["groceries", "pharmacy", "clothing", "home", "hardware", "other"] as const;
const category = z.enum(CATEGORIES);
const text = (max: number) => z.string().trim().min(1).max(max);
const item = text(120).describe("Item id, or its name as the person said it");
const store = text(80).describe("Store name as the person said it");
const key = z.string().min(8).max(200).optional().describe("Unique id for this request. Send the same one when retrying.");
const write = { idempotencyKey: key };
const ALL = ["TO_BUY", "NOT_AVAILABLE", "BOUGHT", "NO_LONGER_NEEDED"] as const;

type Row = { id: string; name: string; storeId: string; status: string; category: string; qty?: string | null; notes?: string | null; addedBy: string; askedBy?: string[]; boughtBy?: string | null; boughtAt?: Timestamp | null; updatedAt: Timestamp };
type Stock = { id: string; name: string; category: string; preferredStoreId: string; lastBoughtBy: string; lastBoughtAt: Timestamp; inStock: boolean };

/** shortcut: a US zone by the first digit of the ZIP code, an hour off near borders and in Hawaii. Store the home's zone if times are ever shown. */
const zone = (country: string, postal: string) => country === "IN" ? "Asia/Kolkata" : country === "GB" ? "Europe/London"
  : /^[0-4]/.test(postal) ? "America/New_York" : /^[567]/.test(postal) ? "America/Chicago" : /^8/.test(postal) ? "America/Denver" : "America/Los_Angeles";

class Home {
  private constructor(readonly ctx: Ctx, readonly data: FirebaseFirestore.DocumentData, readonly stores: StoreRow[], readonly names: Map<string, string>) {}
  static async load(ctx: Ctx): Promise<Home> {
    const h = household(ctx.hid), doc = await h.get();
    // Only after an address change. A slow search finishes by itself and is ready for the next request.
    if (doc.exists && doc.get("area") !== `${doc.get("country")}_${doc.get("postalCode")}`) {
      await Promise.race([new Promise((done) => setTimeout(done, 6000)), followHome(ctx.hid, ctx.uid).catch(() => {})]);
    }
    const [stores, members] = await Promise.all([h.collection("stores").get(), h.collection("members").get()]);
    if (!doc.exists || !members.docs.some((m) => m.id === ctx.uid)) throw new ToolError("HOUSEHOLD_ACCESS_DENIED", "You no longer have access to this home.");
    return new Home(ctx, doc.data()!, stores.docs.filter((d) => !d.get("mergedInto")).map((d) => ({ ...(d.data() as Omit<StoreRow, "id">), id: d.id })), new Map(members.docs.map((m) => [m.id, m.get("displayName")])));
  }
  /** Stores near the home's present address, for anything new. */
  get local() { return this.stores.filter((s) => !s.away); }
  get ref() { return household(this.ctx.hid); }
  who = (uid?: string | null) => (uid === this.ctx.uid ? "you" : uid === "deleted" ? "a deleted member" : this.names.get(uid ?? "") ?? "a former member");
  storeName = (id: string) => this.stores.find((s) => s.id === id)?.name ?? (id === "any" ? "Any store" : "a store");
  /** The date where the home is, as 2026-12-31. */
  day = (t?: Timestamp | null) => (t ?? Timestamp.now()).toDate().toLocaleDateString("en-CA", { timeZone: zone(this.data.country, this.data.postalCode) });
  async items(statuses: readonly string[]): Promise<Row[]> {
    // Lists of finished items grow forever, so only the latest ones are searched.
    const q = this.ref.collection("items").where("status", "in", statuses).orderBy("updatedAt", "desc").limit(500);
    return (await q.get()).docs.map((d) => ({ ...(d.data() as Omit<Row, "id">), id: d.id }));
  }
  async stock(): Promise<Stock[]> {
    return (await this.ref.collection("homeStock").get()).docs.map((d) => ({ ...(d.data() as Omit<Stock, "id">), id: d.id }));
  }
  view = (i: Row) => ({
    id: i.id, name: i.name, store: this.storeName(i.storeId), status: i.status, ...(i.qty ? { qty: i.qty } : {}), ...(i.notes ? { notes: i.notes } : {}),
    category: i.category, addedBy: this.who(i.addedBy), ...(i.askedBy?.length ? { alsoAskedBy: i.askedBy.map(this.who) } : {}), ...(i.boughtBy ? { boughtBy: this.who(i.boughtBy), boughtAt: this.day(i.boughtAt) } : {}),
  });
  findStore(name: string, among = this.stores): StoreRow {
    const p = pickStore(name, among);
    if (p.kind === "one") return p.value;
    throw new ToolError("STORE_NOT_FOUND", p.kind === "many" ? `Which store: ${p.values.map((s) => s.name).join(", ")}?` : `There is no store called ${name} at home.`, {
      options: (p.kind === "many" ? p.values : this.local.filter((s) => s.id !== "any")).map((s) => s.name).slice(0, 20),
    });
  }
  async findItem(query: string, statuses: readonly string[], storeName?: string): Promise<Row> {
    const storeId = storeName ? this.findStore(storeName).id : null;
    const rows = (await this.items(statuses)).filter((i) => !storeId || i.storeId === storeId);
    const exact = rows.find((i) => i.id === query);
    if (exact) return exact;
    // An id from an earlier answer may have been combined with someone else's item since.
    const into = /^[A-Za-z0-9]{20}$/.test(query) && (await this.ref.collection("items").doc(query).get()).get("mergedInto");
    const kept = into && rows.find((i) => i.id === into);
    if (kept) return kept;
    const p = pick(query, rows, (i) => i.name);
    if (p.kind === "one") return p.value;
    if (p.kind === "many") {
      throw new ToolError("ITEM_AMBIGUOUS", `Did you mean ${p.values.map((i) => `${i.name} at ${this.storeName(i.storeId)}`).join(", or ")}?`, { options: p.values.map(this.view) });
    }
    throw new ToolError("ITEM_NOT_FOUND", `I couldn't find ${query}${storeName ? ` at ${storeName}` : ""}.`);
  }
  stamp = () => ({ updatedBy: this.ctx.uid, updatedAt: FieldValue.serverTimestamp(), source: this.ctx.source });
  newItem = (i: { name: string; storeId: string; category: string; qty?: string; notes?: string }) => ({
    name: i.name, nameLower: normalize(i.name), storeId: i.storeId, category: i.category, status: "TO_BUY", addedBy: this.ctx.uid, ...this.stamp(),
    qty: i.qty ?? null, notes: i.notes ?? null, photoUrl: null, linkUrl: null, boughtBy: null, boughtAt: null, alsoTappedBy: [],
  });
  async move(i: Row, to: string, extra: { storeId?: string; note?: string } = {}) {
    try {
      return await transition(this.ctx.uid, this.ctx.hid, i.id, to, { ...extra, source: this.ctx.source });
    } catch (e) {
      if (e instanceof HttpsError && ["aborted", "not-found"].includes(e.code)) throw new ToolError("SYNC_CONFLICT", `Someone just changed ${i.name}. Check the list and try again.`);
      throw e;
    }
  }
}

const list = (words: string[]) => (words.length < 2 ? words.join("") : `${words.slice(0, -1).join(", ")} and ${words.at(-1)}`);

type Out = Record<string, unknown> & { spoken: string };
type Tool<S extends z.ZodRawShape = z.ZodRawShape> = {
  title: string; description: string; scope: Scope; input: z.ZodObject<S>; readOnly?: boolean; destructive?: boolean; run: (h: Home, a: any) => Promise<Out>;
};
const tool = <S extends z.ZodRawShape>(t: Omit<Tool<S>, "input" | "run"> & { input: S; run: (h: Home, a: z.infer<z.ZodObject<S>>) => Promise<Out> }): Tool =>
  ({ ...t, input: z.strictObject(t.input) }) as unknown as Tool;

export const TOOLS = {
  add_items: tool({
    title: "Add items", scope: "items:write",
    description: "Add 1 to 25 items to the family shopping list. Items already on the list or in stock at home come back as warnings and are not added. Tell the person, ask if they want more, then call again with forceAdd for those items only. On the same shop's list it stays one item, with their name and amount added. Bought items can be added again. For a dish, add its ingredients, not the dish, with a note such as 'for butter chicken'. Only add things that can be bought: if what they said is garbled or makes no sense, ask them first.",
    input: {
      items: z.array(z.strictObject({
        name: z.string().trim().min(2).max(120).refine((n) => n.split(/\s+/).length <= 10, "Use a short product name, and put details in notes. If it isn't clear what to buy, ask the person.").describe("What to buy, such as Paneer. Never the whole sentence"), store: store.optional().describe("Leave out for Any store"), qty: text(40).optional(), notes: text(500).optional().describe("Size, colour, brand"), category: category.optional(),
      })).min(1).max(25),
      forceAdd: z.boolean().default(false), createMissingStores: z.boolean().default(false).describe("Create a store the home doesn't have yet. Ask the person first."), ...write,
    },
    async run(h, a) {
      const [open, stock] = await Promise.all([h.items(["TO_BUY"]), h.stock()]);
      const batch = db.batch(), added: unknown[] = [], warnings: Record<string, unknown>[] = [], seen = [...open], said: string[] = [], heads: string[] = [];
      for (const i of a.items) {
        const wanted = i.store ?? "any";
        let at = pickStore(wanted, h.local);
        if (at.kind === "none" && a.createMissingStores) {
          // Gemini sends several requests at once. The same name gives the same id, so they share one shop.
          const ref = h.ref.collection("stores").doc(`typed_${h.data.country}_${stockId(compact(wanted))}`);
          batch.set(ref, { name: wanted, category: "store", source: "custom", country: h.data.country }, { merge: true });
          const made = { id: ref.id, name: wanted };
          h.stores.push(made);
          at = { kind: "one", value: made };
        }
        const target = at.kind === "one" ? at.value : h.findStore(wanted, h.local);
        const dup = seen.find((o) => similarity(i.name, o.name) >= MATCH);
        const have = stock.find((s) => s.inStock && similarity(i.name, s.name) >= MATCH);
        if (!a.forceAdd && dup) {
          warnings.push({ name: i.name, code: "DUPLICATE_WARNING", store: h.storeName(dup.storeId), itemId: dup.id });
          heads.push(`${dup.name} is already on the ${h.storeName(dup.storeId)} list`);
          continue;
        }
        if (!a.forceAdd && have) {
          warnings.push({ name: i.name, code: "IN_STOCK_WARNING", boughtBy: h.who(have.lastBoughtBy), at: h.day(have.lastBoughtAt) });
          heads.push(`${have.name} is already in stock at home, bought by ${h.who(have.lastBoughtBy)} on ${h.day(have.lastBoughtAt)}`);
          continue;
        }
        const ref = h.ref.collection("items").doc();
        const doc = h.newItem({ name: i.name.replace(/\s+/g, " "), storeId: target.id, category: i.category ?? have?.category ?? "other", qty: i.qty, notes: i.notes });
        batch.create(ref, doc);
        seen.push({ ...doc, id: ref.id, updatedAt: Timestamp.now(), boughtAt: null });
        added.push({ id: ref.id, name: doc.name, store: target.name, status: "TO_BUY" });
        said.push(`${doc.name}${i.notes ? ` (${i.notes})` : ""} to ${target.name}`);
      }
      if (!added.length) {
        throw new ToolError(warnings[0].code as Code, `${heads.join(". ")}. Should I still add ${warnings.length > 1 ? "them" : "it"}?`, { added, warnings });
      }
      await batch.commit();
      return { added, warnings, spoken: `Added ${list(said)}.${heads.length ? ` Heads up: ${heads.join(". ")}. Should I still add ${heads.length > 1 ? "them" : "it"}?` : ""}` };
    },
  }),
  edit_item: tool({
    title: "Edit an item", scope: "items:write", description: "Change an open item's name, quantity, notes (size, brand, colour) or category.",
    input: { item, store: store.optional().describe("Only look at this store's list"), name: z.string().trim().min(2).max(120).optional(), qty: text(40).optional(), notes: text(500).optional(), category: category.optional(), ...write },
    async run(h, a) {
      const patch = Object.fromEntries(Object.entries({ name: a.name, qty: a.qty, notes: a.notes, category: a.category }).filter(([, v]) => v !== undefined));
      if (!Object.keys(patch).length) throw new ToolError("VALIDATION_ERROR", "Say what to change: name, qty, notes or category.");
      const i = await h.findItem(a.item, ["TO_BUY", "NOT_AVAILABLE"], a.store);
      await h.ref.collection("items").doc(i.id).update({ ...patch, ...(a.name ? { nameLower: normalize(a.name) } : {}), ...h.stamp() });
      return { item: h.view({ ...i, ...patch }), spoken: `Updated ${i.name}: ${list(Object.entries(patch).map(([k, v]) => `${k === "qty" ? "quantity" : k} ${v}`))}.` };
    },
  }),
  delete_item: tool({
    title: "Remove an item", scope: "items:write", destructive: true,
    description: "Mark an item as no longer needed. Only use permanent when the person says to delete it permanently; that can't be undone.",
    input: { item, store: store.optional(), permanent: z.boolean().default(false), ...write },
    async run(h, a) {
      const i = await h.findItem(a.item, a.permanent ? ["TO_BUY", "NOT_AVAILABLE", "NO_LONGER_NEEDED"] : ["TO_BUY", "NOT_AVAILABLE"], a.store);
      if (!a.permanent) {
        await h.move(i, "NO_LONGER_NEEDED");
        return { item: { ...h.view(i), status: "NO_LONGER_NEEDED" }, spoken: `Marked ${i.name} as no longer needed.` };
      }
      await db.runTransaction(async (tx) => {
        const ref = h.ref.collection("items").doc(i.id);
        if ((await tx.get(ref)).get("status") === "BOUGHT") throw new ToolError("SYNC_CONFLICT", `Someone just bought ${i.name}, so I kept it.`);
        tx.delete(ref);
        addLog(tx, h.ctx.hid, `del_${i.id}`, { type: "ITEM_DELETED", actorUid: h.ctx.uid, actorName: h.names.get(h.ctx.uid)!, summary: `deleted ${i.name} from ${h.storeName(i.storeId)}`, storeId: i.storeId, source: h.ctx.source, plan: h.data.plan });
      });
      return { deleted: i.id, spoken: `Deleted ${i.name} from ${h.storeName(i.storeId)}.` };
    },
  }),
  mark_bought: tool({
    title: "Mark as bought", scope: "items:write", description: "Record that the person bought an item. Home Stock updates by itself.",
    input: { item, store: store.optional(), ...write },
    async run(h, a) {
      const i = await h.findItem(a.item, ["TO_BUY"], a.store);
      const r = await h.move(i, "BOUGHT");
      const by = (r.item as Partial<Row>).boughtBy;
      if (by && by !== h.ctx.uid) return { item: { ...h.view(i), status: "BOUGHT", boughtBy: h.who(by) }, spoken: `${h.who(by)} already bought ${i.name}. I noted that you got it too.` };
      return { item: { ...h.view(i), status: "BOUGHT", boughtBy: "you" }, homeStockId: r.homeStockId, spoken: `Marked ${i.name} bought by you, and updated Home Stock.` };
    },
  }),
  mark_not_available: tool({
    title: "Mark as unavailable", scope: "items:write", description: "Record that a store is out of an item. Returns other stores to try; use move_item_store if the person picks one.",
    input: { item, store: store.optional(), note: text(500).optional(), ...write },
    async run(h, a) {
      const i = await h.findItem(a.item, ["TO_BUY"], a.store);
      await h.move(i, "NOT_AVAILABLE", { note: a.note });
      const alternatives = h.local.filter((s) => s.id !== "any" && s.id !== i.storeId).sort((x, y) => (x.distanceMeters ?? Infinity) - (y.distanceMeters ?? Infinity)).slice(0, 3).map((s) => s.name);
      return { item: { ...h.view(i), status: "NOT_AVAILABLE" }, alternatives, spoken: `Flagged ${i.name} as unavailable at ${h.storeName(i.storeId)}.${alternatives.length ? ` Move it to ${alternatives.join(" or ")}?` : ""}` };
    },
  }),
  move_item_store: tool({
    title: "Move to another store", scope: "items:write", description: "Move an open or unavailable item to another store's list.",
    input: { item, toStore: store, fromStore: store.optional(), ...write },
    async run(h, a) {
      const to = h.findStore(a.toStore, h.local);
      const i = await h.findItem(a.item, ["TO_BUY", "NOT_AVAILABLE"], a.fromStore);
      if (i.status === "NOT_AVAILABLE") await h.move(i, "TO_BUY", { storeId: to.id });
      else await h.ref.collection("items").doc(i.id).update({ storeId: to.id, ...h.stamp() });
      return { item: { ...h.view(i), store: to.name, status: "TO_BUY" }, spoken: `Moved ${i.name} to ${to.name}.` };
    },
  }),
  check_home_stock: tool({
    title: "Check home stock", scope: "stock:read", readOnly: true, description: "Check if something is already at home, and if not, if it is on a list.",
    input: { name: text(120) },
    async run(h, a) {
      const [stock, open] = await Promise.all([h.stock(), h.items(["TO_BUY"])]);
      const close = <T extends { name: string }>(rows: T[]) => rows.map((r) => ({ r, s: similarity(a.name, r.name) })).filter((x) => x.s >= MAYBE).sort((x, y) => y.s - x.s).map((x) => x.r);
      const have = close(stock.filter((s) => s.inStock)), listed = close(open)[0];
      const matches = have.slice(0, 5).map((s) => ({ id: s.id, name: s.name, boughtBy: h.who(s.lastBoughtBy), boughtAt: h.day(s.lastBoughtAt), store: h.storeName(s.preferredStoreId) }));
      const spoken = matches.length ? `Yes, ${matches[0].name} was bought by ${matches[0].boughtBy} on ${matches[0].boughtAt}.`
        : listed ? `No. ${listed.name} is on your ${h.storeName(listed.storeId)} list.` : `No, and ${a.name} isn't on any list.`;
      return { inStock: matches.length > 0, matches, onList: listed ? h.view(listed) : null, spoken };
    },
  }),
  restock_from_home_stock: tool({
    title: "Restock", scope: "items:write", description: "Put something the home is running low on back on the shopping list, at the store it usually comes from.",
    input: { item, store: store.optional().describe("Buy it here instead of the usual store"), ...write },
    async run(h, a) {
      const stock = (await h.stock()).filter((s) => s.inStock);
      const p = stock.some((s) => s.id === a.item) ? { kind: "one" as const, value: stock.find((s) => s.id === a.item)! } : pick(a.item, stock, (s) => s.name);
      if (p.kind === "many") throw new ToolError("ITEM_AMBIGUOUS", `Did you mean ${p.values.map((s) => s.name).join(", or ")}?`, { options: p.values.map((s) => ({ id: s.id, name: s.name })) });
      if (p.kind === "none") throw new ToolError("ITEM_NOT_FOUND", `${a.item} isn't in Home Stock.`);
      const s = p.value, storeId = a.store ? h.findStore(a.store, h.local).id : h.local.some((x) => x.id === s.preferredStoreId) ? s.preferredStoreId : "any", ref = h.ref.collection("items").doc(), sref = h.ref.collection("homeStock").doc(s.id);
      const doc = h.newItem({ name: s.name, storeId, category: s.category });
      await db.runTransaction(async (tx) => {
        if ((await tx.get(sref)).get("inStock") !== true) throw new ToolError("SYNC_CONFLICT", `${s.name} is already back on the list.`);
        tx.update(sref, { inStock: false });
        tx.create(ref, doc);
      });
      return { item: { id: ref.id, name: s.name, store: h.storeName(storeId), status: "TO_BUY" }, spoken: `Moved ${s.name} back to To Buy at ${h.storeName(storeId)}.` };
    },
  }),
  search_items: tool({
    title: "Search items", scope: "items:read", readOnly: true, description: "Find an item on any list, including bought and skipped ones.",
    input: { query: text(120), limit: z.number().int().min(1).max(50).default(10) },
    async run(h, a) {
      const q = normalize(a.query);
      const rows = (await h.items(ALL)).map((i) => ({ i, s: normalize(i.name).includes(q) ? 1 : similarity(a.query, i.name) })).filter((x) => x.s >= MAYBE)
        .sort((x, y) => ALL.indexOf(x.i.status as never) - ALL.indexOf(y.i.status as never) || y.s - x.s).slice(0, a.limit).map((x) => h.view(x.i));
      const f = rows[0];
      return { results: rows, spoken: !f ? `I couldn't find ${a.query}.` : f.status === "BOUGHT" ? `${f.name} was bought by ${f.boughtBy} on ${f.boughtAt}.` : f.status === "NO_LONGER_NEEDED" ? `${f.name} was marked as no longer needed.` : `${f.name} is on your ${f.store} list, added by ${f.addedBy}.` };
    },
  }),
  get_store_list: tool({
    title: "Get shopping lists", scope: "items:read", readOnly: true, description: "What is left to buy at one store, or at every store.",
    input: { store: store.optional() },
    async run(h, a) {
      const only = a.store ? h.findStore(a.store) : null;
      const open = (await h.items(["TO_BUY"])).filter((i) => !only || i.storeId === only.id);
      const stores = [...Map.groupBy(open, (i) => i.storeId)].map(([id, rows]) => ({ store: h.storeName(id), items: rows.map(h.view) }));
      const count = `${open.length} ${open.length === 1 ? "item" : "items"}`;
      const spoken = !open.length ? `Nothing left to buy${only ? ` at ${only.name}` : ""}.`
        : only ? `${count}: ${list(open.map((i) => i.name))}.` : `${count} in all. ${stores.map((s) => `${s.store}: ${list(s.items.map((i) => i.name))}`).join(". ")}.`;
      return { stores, spoken };
    },
  }),
  get_nearby_stores: tool({
    title: "Find nearby stores", scope: "stores:read", readOnly: true, description: "Stores the home already uses, and others near its postal code with the kind of store each one is. Use it to work out where something is likely sold; it doesn't know what is in stock.",
    input: { radiusMeters: z.number().int().min(500).max(50_000).default(8000) },
    async run(h, a) {
      const r = await lookupStores(h.ctx.uid, { country: h.data.country, postalCode: h.data.postalCode, radiusMeters: a.radiusMeters }, mixed);
      const stores = r.stores.slice(0, 40).map(({ name, category: c, distanceMeters }) => ({ name, category: c, distanceMeters }));
      return { homeStores: h.local.filter((s) => s.id !== "any").map((s) => s.name), stores, spoken: stores.length ? `Nearby: ${list(stores.slice(0, 5).map((s) => s.name))}.` : "I found no stores nearby." };
    },
  }),
  get_recent_activity: tool({
    title: "Recent family activity", scope: "items:read", readOnly: true, description: "Who added, bought or changed what, and through which assistant.",
    input: { item: text(120).optional().describe("Only activity about this item"), limit: z.number().int().min(1).max(50).default(10) },
    async run(h, a) {
      const logs = (await h.ref.collection("activityLogs").orderBy("createdAt", "desc").limit(a.item ? 200 : a.limit).get()).docs.map((d) => d.data());
      const want = a.item ? normalize(a.item) : "";
      // Summaries are sentences, so look for the item's words in them in place of comparing whole names.
      const hits = logs.filter((l) => !want || normalize(l.summary).includes(want) || [...want.split(" ")].every((w) => normalize(l.summary).includes(w.replace(/s$/, "")))).slice(0, a.limit);
      const activity = hits.map((l) => ({ who: l.actorName, what: l.summary, via: l.source ?? "app", at: l.createdAt.toDate().toISOString() }));
      const line = (x: (typeof activity)[number]) => `${x.who} ${x.what}${VIA[x.via] ? ` via ${VIA[x.via]}` : ""} on ${x.at.slice(0, 10)}`;
      return { activity, spoken: activity.length ? `${activity.slice(0, 3).map(line).join(". ")}.` : "No recent activity." };
    },
  }),
} satisfies Record<string, Tool>;

export const VIA: Record<string, string> = { gemini: "Gemini", chatgpt: "ChatGPT", claude: "Claude", siri: "Siri", in_app_voice: "voice", assistant: "an assistant" };
export type ToolName = keyof typeof TOOLS;
export const isTool = (n: string): n is ToolName => Object.hasOwn(TOOLS, n);

/** The only way in for every assistant: limits, scope, validation, tenancy, and replay protection. */
export async function callTool(ctx: Ctx, name: string, args: unknown): Promise<Out> {
  if (!isTool(name)) throw new ToolError("VALIDATION_ERROR", "Unknown tool.");
  const t: Tool = TOOLS[name];
  try {
    await rateLimit(`tools:${ctx.uid}`, 60, MINUTE);
    if (!ctx.scopes.has(t.scope)) throw new ToolError("HOUSEHOLD_ACCESS_DENIED", `This assistant isn't allowed to do that. Reconnect it and allow: ${SCOPES[t.scope].toLowerCase()}.`, { requiredScope: t.scope });
    const parsed = t.input.safeParse(args ?? {});
    if (!parsed.success) throw new ToolError("VALIDATION_ERROR", parsed.error.issues.map((i) => `${i.path.join(".") || "input"}: ${i.message}`).join("; "));
    const home = await Home.load(ctx);
    const { idempotencyKey, ...input } = parsed.data as Record<string, unknown> & { idempotencyKey?: string };
    const run = async () => ({ ...(await t.run(home, input)), home: home.data.name as string });
    return idempotencyKey && !t.readOnly ? await once(ctx, name, idempotencyKey, input, run) : await run();
  } catch (e) {
    if (e instanceof HttpsError) {
      if (e.code === "resource-exhausted") throw new ToolError("RATE_LIMITED", e.message, e.details as Record<string, unknown>);
      if (e.code === "permission-denied") throw new ToolError("HOUSEHOLD_ACCESS_DENIED", e.message);
      if (e.code === "invalid-argument") throw new ToolError("VALIDATION_ERROR", e.message);
      if (e.code === "unavailable") throw new ToolError("SYNC_CONFLICT", e.message);
    }
    throw e;
  }
}

/** Replays the first answer for 24 hours, so a retry over a bad connection never adds twice. */
async function once(ctx: Ctx, name: string, key: string, input: unknown, run: () => Promise<Out>): Promise<Out> {
  const ref = db.doc(`idempotency/${sha256(`${ctx.uid}:${ctx.hid}:${key}`)}`), print = sha256(`${name}:${JSON.stringify(input)}`);
  const before = await db.runTransaction(async (tx) => {
    const d = (await tx.get(ref)).data();
    const live = d && d.purgeAt.toMillis() > Date.now();
    if (live) return d;
    // A crash part way frees the key after a minute.
    tx.set(ref, { print, result: null, purgeAt: Timestamp.fromMillis(Date.now() + MINUTE) });
    return null;
  });
  if (before) {
    if (before.print !== print) throw new ToolError("VALIDATION_ERROR", "That idempotency key was used for a different request.");
    if (before.result) return JSON.parse(before.result);
    throw new ToolError("SYNC_CONFLICT", "That request is still running. Try again in a moment.");
  }
  let result: Out;
  try {
    result = await run();
  } catch (e) {
    await ref.delete();
    throw e;
  }
  await ref.set({ print, result: JSON.stringify(result), purgeAt: Timestamp.fromMillis(Date.now() + DAY) });
  return result;
}

