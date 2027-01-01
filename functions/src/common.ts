import { createHash, createHmac, randomInt } from "node:crypto";
import { initializeApp } from "firebase-admin/app";
import { FieldValue, Timestamp, getFirestore, type Transaction } from "firebase-admin/firestore";
import { defineSecret, defineString, expr, projectID } from "firebase-functions/params";
import { HttpsError, type CallableRequest } from "firebase-functions/v2/https";
import { isValidPhoneNumber, parsePhoneNumberFromString } from "libphonenumber-js";

initializeApp();
export const db = getFirestore();
export { FieldValue, HttpsError, Timestamp };

export const PHONE_HASH_SALT = defineSecret("PHONE_HASH_SALT");
export const TWILIO_ACCOUNT_SID = defineSecret("TWILIO_ACCOUNT_SID");
export const TWILIO_AUTH_TOKEN = defineSecret("TWILIO_AUTH_TOKEN");
export const TWILIO_FROM = defineSecret("TWILIO_FROM");
export const PLACES_API_KEY = defineSecret("PLACES_API_KEY");

/** Where people and assistants reach CartCrew. Set it once a domain is connected to Firebase Hosting. */
const PUBLIC_URL = defineString("PUBLIC_URL", { default: expr`https://${projectID}.web.app` });
export const baseUrl = () => PUBLIC_URL.value().replace(/\/$/, "");

/** Optional secrets are deployed with the value "unset" to switch the integration off. */
export const optional = (v: string) => (v && v !== "unset" ? v : null);

export type Role = "ADMIN" | "MEMBER";
export const MINUTE = 60_000, HOUR = 60 * MINUTE, DAY = 24 * HOUR;

export const sha256 = (s: string) => createHash("sha256").update(s).digest("hex");
export const phoneHash = (e164: string) => {
  const salt = PHONE_HASH_SALT.value();
  if (!salt) throw new HttpsError("failed-precondition", "PHONE_HASH_SALT is not configured.");
  return createHmac("sha256", salt).update(e164).digest("hex");
};

export function maskPhone(e164: string): string {
  const cc = parsePhoneNumberFromString(e164)?.countryCallingCode ?? "";
  return `+${cc} •••-•••-${e164.slice(-4)}`;
}

export function requirePhone(v: unknown): string {
  if (typeof v !== "string" || !/^\+\d{8,15}$/.test(v) || !isValidPhoneNumber(v)) {
    throw new HttpsError("invalid-argument", "Enter a valid phone number with country code.");
  }
  return v;
}

export function requireUid(req: CallableRequest): string {
  if (!req.auth) throw new HttpsError("unauthenticated", "Sign in first.");
  return req.auth.uid;
}

export function requireString(v: unknown, field: string, min: number, max: number): string {
  const s = typeof v === "string" ? v.trim() : "";
  if (s.length < min || s.length > max) throw new HttpsError("invalid-argument", `${field} must be ${min} to ${max} characters.`);
  return s;
}

/** Ids become document paths, so a slash must never get through. */
export function requireId(v: unknown, field: string): string {
  const s = requireString(v, field, 1, 300);
  if (s.includes("/") || s === "." || s === "..") throw new HttpsError("invalid-argument", `${field} is invalid.`);
  return s;
}

export const household = (hid: string) => db.doc(`households/${hid}`);

export async function requireMember(hid: string, uid: string, tx?: Transaction) {
  const ref = household(hid).collection("members").doc(uid);
  const snap = tx ? await tx.get(ref) : await ref.get();
  if (!snap.exists) throw new HttpsError("permission-denied", "You are not a member of this home.");
  return snap.data() as { role: Role; displayName: string };
}

export async function requireAdmin(hid: string, uid: string, tx?: Transaction) {
  const m = await requireMember(hid, uid, tx);
  if (m.role !== "ADMIN") throw new HttpsError("permission-denied", "Only an admin can do this.");
  return m;
}

/** Fixed-window limiter. Throws RESOURCE_EXHAUSTED with the seconds left in the window. */
export async function rateLimit(key: string, max: number, windowMs: number): Promise<void> {
  const ref = db.doc(`rateLimits/${sha256(key)}`);
  const retryAfter = await db.runTransaction(async (tx) => {
    const d = (await tx.get(ref)).data();
    const now = Date.now();
    if (!d || d.resetAt.toMillis() <= now) {
      const resetAt = Timestamp.fromMillis(now + windowMs);
      tx.set(ref, { count: 1, resetAt, purgeAt: resetAt });
      return 0;
    }
    if (d.count >= max) return Math.ceil((d.resetAt.toMillis() - now) / 1000);
    tx.update(ref, { count: FieldValue.increment(1) });
    return 0;
  });
  if (retryAfter) throw new HttpsError("resource-exhausted", `Too many attempts. Try again in ${retryAfter} seconds.`, { retryAfter });
}

const CODE_CHARS = "23456789ABCDEFGHJKMNPQRSTUVWXYZ";
/** Household codes admit anyone who has them, so they use letters too: about 1,000 times harder to guess than digits. */
export const householdCode = () => Array.from({ length: 6 }, () => CODE_CHARS[randomInt(CODE_CHARS.length)]).join("");
/** Invite codes only work for the invited phone number, so six digits are enough. */
export const inviteCode = () => String(randomInt(1_000_000)).padStart(6, "0");

/** Picks a code no other home or open invite uses. Call before any write in the transaction. */
export async function freeCode(tx: Transaction, make: () => string) {
  for (let i = 0; i < 10; i++) {
    const code = make();
    const ref = db.doc(`joinCodes/${code}`);
    if (!(await tx.get(ref)).exists) return { code, ref };
  }
  throw new HttpsError("unavailable", "Could not create a code. Try again.");
}

export const normalize = (name: string) => name.trim().replace(/\s+/g, " ").toLowerCase();
/** Must match stockId() in app/lib/data/models.dart. */
export const stockId = (nameLower: string) => sha256(nameLower).slice(0, 24);
