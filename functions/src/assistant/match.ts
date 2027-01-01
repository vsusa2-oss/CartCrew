/** Fuzzy matching for spoken names. Names are compared as data only and never interpreted. */
const STOP = new Set(["the", "a", "an", "some", "of", "my", "our"]);

/** Gives one and many the same ending, for comparing only: "cookie" and "cookies", "shoe" and "shoes", "berry" and "berries". */
const stem = (w: string) => {
  const one = w.length > 3 && w.endsWith("s") && !/(ss|us|is)$/.test(w) ? w.slice(0, -1) : w;
  return one.replace(/([sxzoi]|ch|sh)e$/, "$1").replace(/(.)y$/, "$1i");
};
/** "Crème" is "creme". Only Latin accents go, because Indic vowel signs are part of the word. */
const plain = (s: string) => s.normalize("NFKD").replace(/[\u0300-\u036f]/g, "").normalize("NFKC").toLowerCase();

export function tokens(s: string): Set<string> {
  // \p{M} keeps vowel signs, so Hindi and other Indic names stay whole words.
  const words = plain(s).replace(/['’]/g, "").replace(/[^\p{L}\p{M}\p{N}]+/gu, " ").trim().split(" ").filter(Boolean);
  const kept = words.filter((w) => !STOP.has(w));
  return new Set((kept.length ? kept : words).map(stem));
}

export function similarity(a: string, b: string): number {
  const x = tokens(a), y = tokens(b);
  const both = [...x].filter((t) => y.has(t)).length;
  return x.size + y.size === 0 ? 0 : both / (x.size + y.size - both);
}

/** "Eggs", "egg" and "the eggs" are one thing to buy, "milk 1 gallon" and "milk 2 gallons" are two. The app's itemKey() must match. */
export const itemKey = (s: string) => [...tokens(s)].join("") || s.trim().toLowerCase();

export const MATCH = 0.75, MAYBE = 0.5;

export type Pick<T> = { kind: "one"; value: T } | { kind: "many"; values: T[] } | { kind: "none" };

/** One clear winner at 0.75 or more, otherwise the close ones to ask about. */
export function pick<T>(query: string, options: T[], name: (t: T) => string): Pick<T> {
  const scored = options.map((value) => ({ value, score: similarity(query, name(value)) })).filter((s) => s.score >= MAYBE).sort((a, b) => b.score - a.score);
  if (!scored.length) return { kind: "none" };
  const top = scored.filter((s) => s.score === scored[0].score);
  if (scored[0].score >= MATCH && top.length === 1) return { kind: "one", value: top[0].value };
  return { kind: "many", values: (scored[0].score >= MATCH ? top : scored).slice(0, 5).map((s) => s.value) };
}

export const compact = (s: string) => s.normalize("NFKC").toLowerCase().replace(/[^\p{L}\p{M}\p{N}]/gu, "");
const ALIASES: Record<string, string> = {
  heb: "H-E-B", indianstore: "Indian Bazaar", indiangrocery: "Indian Bazaar", walmart: "Walmart", cvspharmacy: "CVS", cvs: "CVS",
};
const GENERIC: Record<string, RegExp> = {
  pharmacy: /pharmacy|drugstore|chemist/, chemist: /pharmacy|drugstore|chemist/, drugstore: /pharmacy|drugstore|chemist/,
};

export type StoreRow = { id: string; name: string; category?: string; distanceMeters?: number; away?: boolean };

/** Same letters first ("heb"), then an alias or a brand prefix ("cvs" → "CVS Pharmacy"), then a kind of store, then word overlap. */
export function pickStore(query: string, stores: StoreRow[]): Pick<StoreRow> {
  const q = compact(query);
  if (["any", "anystore", "anywhere"].includes(q)) {
    const any = stores.find((s) => s.id === "any");
    if (any) return { kind: "one", value: any };
  }
  const named = stores.filter((s) => s.id !== "any");
  const nearest = (list: StoreRow[]) => [...list].sort((a, b) => (a.distanceMeters ?? Infinity) - (b.distanceMeters ?? Infinity))[0];
  for (const want of [q, compact(ALIASES[q] ?? "")].filter((w) => w.length > 1)) {
    const same = named.filter((s) => compact(s.name) === want);
    if (same.length) return { kind: "one", value: nearest(same) };
  }
  const kind = GENERIC[q] && named.filter((s) => GENERIC[q].test(`${s.category ?? ""} ${s.name}`.toLowerCase()));
  if (kind && kind.length) return { kind: "one", value: nearest(kind) };
  const brand = compact(ALIASES[q] ?? query);
  const starts = brand.length >= 3 ? named.filter((s) => compact(s.name).startsWith(brand)) : [];
  if (starts.length) return { kind: "one", value: nearest(starts) };
  return pick(query, named, (s) => s.name);
}
