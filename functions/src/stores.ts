import { logger } from "firebase-functions";
import { onCall } from "firebase-functions/v2/https";
import { DAY, HOUR, HttpsError, PLACES_API_KEY, Timestamp, db, household, optional, rateLimit, requireUid } from "./common.js";
import { requirePostal } from "./households.js";

type Store = { placeId: string; name: string; category: string; source: "places" | "osm"; lat: number; lng: number };
type Point = { lat: number; lng: number };

const TYPES = ["supermarket", "grocery_store", "warehouse_store", "pharmacy", "drugstore", "department_store", "hardware_store",
  "home_improvement_store", "clothing_store", "shoe_store", "electronics_store", "discount_store", "convenience_store", "asian_grocery_store"];
export const UA = { "User-Agent": "CartCrew/1.0" };

export async function json(url: string, init: RequestInit = {}): Promise<any> {
  const res = await fetch(url, { ...init, signal: AbortSignal.timeout(12_000) });
  if (!res.ok) throw new Error(`${new URL(url).host} answered ${res.status}`);
  return res.json();
}

async function fromPlaces(key: string, where: Point | null, country: string, postal: string, radius: number): Promise<{ center: Point; stores: Store[] }> {
  const post = (path: string, mask: string, body: object) => json(`https://places.googleapis.com/v1/places:${path}`, {
    method: "POST", headers: { "Content-Type": "application/json", "X-Goog-Api-Key": key, "X-Goog-FieldMask": mask }, body: JSON.stringify(body),
  });
  let center = where;
  if (!center) {
    const g = await post("searchText", "places.location", { textQuery: `${postal}, ${country}`, regionCode: country, pageSize: 1 });
    const l = g.places?.[0]?.location;
    if (!l) throw new HttpsError("invalid-argument", "We couldn't find that postal code.");
    center = { lat: l.latitude, lng: l.longitude };
  }
  const r = await post("searchNearby", "places.id,places.displayName,places.primaryType,places.location", {
    includedTypes: TYPES, maxResultCount: 20, rankPreference: "DISTANCE",
    locationRestriction: { circle: { center: { latitude: center.lat, longitude: center.lng }, radius } },
  });
  return {
    center,
    stores: (r.places ?? []).filter((p: any) => p.displayName?.text && p.location).map((p: any) => ({
      placeId: p.id, name: p.displayName.text, category: p.primaryType ?? "store", source: "places", lat: p.location.latitude, lng: p.location.longitude,
    })),
  };
}

async function fromOsm(where: Point | null, country: string, postal: string, radius: number): Promise<{ center: Point; stores: Store[] }> {
  let center = where;
  if (!center) {
    const q = new URLSearchParams({ postalcode: postal, countrycodes: country.toLowerCase(), format: "json", limit: "1" });
    const [hit] = await json(`https://nominatim.openstreetmap.org/search?${q}`, { headers: UA });
    if (!hit) throw new HttpsError("invalid-argument", "We couldn't find that postal code.");
    center = { lat: Number(hit.lat), lng: Number(hit.lon) };
  }
  const shops = (r: number) => {
    const near = `(around:${r},${center!.lat},${center!.lng})`;
  return `(nwr["shop"~"^(supermarket|convenience|wholesale|chemist|department_store|clothes|hardware|doityourself|greengrocer|general|variety_store|shoes|electronics|butcher|bakery|sports|pet|baby_goods)$"]["name"]${near};nwr["amenity"="pharmacy"]["name"]${near};);out center 800;`;
  };
  // Results come in no useful order and are cut off, so a busy city needs its closest streets asked for by themselves.
  const query = `[out:json][timeout:10];${radius > 3000 ? shops(3000) : ""}${shops(radius)}`;
  const r = await json("https://overpass-api.de/api/interpreter", { method: "POST", headers: UA, body: new URLSearchParams({ data: query }) });
  return {
    center,
    stores: [...new Map<string, any>((r.elements ?? []).map((e: any) => [`${e.type}${e.id}`, e] as const)).values()].map((e: any) => ({
      placeId: `osm_${e.type}_${e.id}`, name: e.tags.name, category: e.tags.shop ?? "pharmacy", source: "osm" as const,
      lat: e.lat ?? e.center?.lat, lng: e.lon ?? e.center?.lon,
    })).filter((s: Store) => s.lat != null && s.lng != null),
  };
}

export function metersBetween(a: Point, b: Point): number {
  const rad = Math.PI / 180, dLat = (b.lat - a.lat) * rad, dLng = (b.lng - a.lng) * rad;
  const h = Math.sin(dLat / 2) ** 2 + Math.cos(a.lat * rad) * Math.cos(b.lat * rad) * Math.sin(dLng / 2) ** 2;
  return Math.round(2 * 6_371_000 * Math.asin(Math.sqrt(h)));
}

export const getNearbyStores = onCall({ secrets: [PLACES_API_KEY] }, async (req) => {
  const uid = requireUid(req), found = await lookupStores(uid, req.data ?? {});
  const hid = (await db.doc(`users/${uid}`).get()).get("householdId") as string | undefined;
  if (hid) await followHome(hid, uid).catch((e) => logger.warn("Stores didn't follow the home", { error: String(e) }));
  return found;
});

const AWAY = 50_000;
/** Good enough to tell the three supported countries apart. */
const countryAt = (lng: number) => (lng < -30 ? "US" : lng > 60 ? "IN" : "GB");

/**
 * After a home changes its address: measures its stores from the new place, and marks those left behind as `away`
 * so that nothing offers them any more. They are kept, because items can still be on their lists, and come back if the home does.
 */
export async function followHome(hid: string, uid: string) {
  const ref = household(hid), home = await ref.get();
  const { country, postalCode, area } = home.data() ?? {};
  const now = `${country}_${postalCode}`;
  if (!home.exists || area === now) return;
  const { center } = await lookupStores(uid, { country, postalCode, radiusMeters: 12_000 });
  await db.runTransaction(async (tx) => {
    const [fresh, all] = await Promise.all([tx.get(ref), tx.get(ref.collection("stores"))]);
    if (`${fresh.get("country")}_${fresh.get("postalCode")}` !== now) return; // moved again meanwhile
    const stores = all.docs.filter((d) => d.id !== "any");
    // Typed names carry no place. Older ones don't say their country either, so they get the one the home came from.
    const first = stores.filter((d) => d.get("lng") != null).sort((a, b) => a.createTime.toMillis() - b.createTime.toMillis())[0];
    const from = area ? String(area).slice(0, 2) : first ? countryAt(first.get("lng")) : country;
    for (const d of stores) {
      if (d.get("lat") != null && d.get("lng") != null) {
        const distanceMeters = metersBetween(center, { lat: d.get("lat"), lng: d.get("lng") });
        tx.update(d.ref, { distanceMeters, away: distanceMeters > AWAY });
      } else {
        const its = d.get("country") ?? from;
        tx.update(d.ref, { country: its, away: its !== country });
      }
    }
    tx.update(ref, { area: now });
  });
}

type Near = Store & { distanceMeters: number };
const nearest = (stores: Near[]) => stores.slice(0, 40);
/** The closest few of each kind, one per name, so a street of corner shops never hides the only clothes shop. */
export function mixed(stores: Near[]): Near[] {
  const names = new Set<string>(), kinds = new Map<string, number>();
  return stores.filter((s) => {
    const n = kinds.get(s.category) ?? 0, name = s.name.toLowerCase();
    if (n >= 6 || names.has(name)) return false;
    names.add(name); kinds.set(s.category, n + 1);
    return true;
  }).slice(0, 50);
}

/** `choose` gets every store found, nearest first. */
export async function lookupStores(uid: string, data: Record<string, any>, choose = nearest) {
  const { lat, lng } = data;
  const radius = Number(data.radiusMeters ?? 8000);
  if (!(radius >= 500 && radius <= 50_000)) throw new HttpsError("invalid-argument", "radiusMeters must be 500 to 50000.");
  const gps = lat != null || lng != null;
  if (gps && !(typeof lat === "number" && typeof lng === "number" && Math.abs(lat) <= 90 && Math.abs(lng) <= 180)) {
    throw new HttpsError("invalid-argument", "lat and lng are invalid.");
  }
  let country = String(data.country ?? "").toUpperCase(), postalCode = "";
  if (!gps) ({ country, postalCode } = requirePostal(country, data.postalCode));
  else if (!["US", "GB", "IN"].includes(country)) throw new HttpsError("invalid-argument", "Country must be US, GB or IN.");

  // GPS is rounded to about 1 km, so the cache is shared and holds nobody's exact position.
  const where = gps ? { lat: Math.round(lat * 100) / 100, lng: Math.round(lng * 100) / 100 } : null;
  const place = where ? `GPS_${where.lat}_${where.lng}` : postalCode.replace(/\s/g, "");
  const ref = db.doc(`storeCache/${country}_${place}_${Math.round(radius)}`);
  const reply = (center: Point, stores: Store[], cached: boolean) => ({
    cached, center,
    stores: choose(stores.map((s) => ({ ...s, distanceMeters: metersBetween(gps ? { lat, lng } : center, s) })).sort((a, b) => a.distanceMeters - b.distanceMeters)),
  });

  const hit = (await ref.get()).data();
  if (hit && hit.expiresAt.toMillis() > Date.now()) return reply(hit.center, hit.stores, true);

  await rateLimit(`stores:${uid}`, 30, HOUR); // each miss costs a paid lookup
  const key = optional(PLACES_API_KEY.value());
  let found: { center: Point; stores: Store[] } | null = null;
  for (const source of [...(key ? [() => fromPlaces(key, where, country, postalCode, radius)] : []), () => fromOsm(where, country, postalCode, radius)]) {
    try {
      found = await source();
      if (found.stores.length) break;
    } catch (e) {
      if (e instanceof HttpsError) throw e;
      logger.warn("Store lookup failed", { error: String(e) });
    }
  }
  if (!found) {
    if (hit) return reply(hit.center, hit.stores, true); // stale beats nothing
    throw new HttpsError("unavailable", "Store search is down. Add your store by name instead.");
  }
  await ref.set({ country, postalCode, radiusMeters: radius, ...found, expiresAt: Timestamp.fromMillis(Date.now() + DAY) });
  return reply(found.center, found.stores, false);
}
