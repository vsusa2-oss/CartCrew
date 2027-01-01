import { randomBytes } from "node:crypto";
import { getAuth } from "firebase-admin/auth";
import type { DocumentReference, DocumentSnapshot, Transaction } from "firebase-admin/firestore";
import { getStorage } from "firebase-admin/storage";
import { logger } from "firebase-functions";
import { onCall, type CallableRequest } from "firebase-functions/v2/https";
import { beforeSmsSent } from "firebase-functions/v2/identity";
import { onSchedule } from "firebase-functions/v2/scheduler";
import {
  DAY, FieldValue, HOUR, HttpsError, MINUTE, PHONE_HASH_SALT, TWILIO_ACCOUNT_SID, TWILIO_AUTH_TOKEN, TWILIO_FROM, Timestamp,
  baseUrl, db, freeCode, household, householdCode, inviteCode, maskPhone, optional, phoneHash, rateLimit, requireAdmin, requireId,
  requirePhone, requireString, requireUid, sha256, type Role,
} from "./common.js";
import { addLog } from "./activity.js";

export const MAX_MEMBERS = 15, MAX_INVITES_PER_DAY = 10, INVITE_TTL = 7 * DAY, MAX_HOMES = 5;
const SMS_SECRETS = [PHONE_HASH_SALT, TWILIO_ACCOUNT_SID, TWILIO_AUTH_TOKEN, TWILIO_FROM];

const POSTAL: Record<string, RegExp> = {
  US: /^\d{5}(-\d{4})?$/,
  GB: /^([A-Z]{1,2}\d[A-Z\d]? ?\d[A-Z]{2}|GIR ?0AA)$/,
  IN: /^[1-9]\d{2} ?\d{3}$/,
};

export function requirePostal(country: unknown, postal: unknown): { country: string; postalCode: string } {
  const c = typeof country === "string" ? country.toUpperCase() : "";
  const p = typeof postal === "string" ? postal.trim().toUpperCase() : "";
  if (!POSTAL[c]) throw new HttpsError("invalid-argument", "Country must be US, GB or IN.");
  if (!POSTAL[c].test(p)) throw new HttpsError("invalid-argument", "That postal code doesn't look right for the country.");
  return { country: c, postalCode: p };
}

const requireRole = (v: unknown): Role => {
  if (v !== "ADMIN" && v !== "MEMBER") throw new HttpsError("invalid-argument", "Role must be ADMIN or MEMBER.");
  return v;
};

/** Every home a person belongs to. `householdId` is the one they have open; profiles from before second homes have only that. */
function homesOf(user: DocumentSnapshot): string[] {
  return [...new Set([...((user.get("homeIds") as string[] | undefined) ?? []), user.get("householdId") as string | null | undefined])].filter((h): h is string => !!h);
}
function withHome(user: DocumentSnapshot, hid: string) {
  const homes = homesOf(user);
  if (homes.length >= MAX_HOMES) throw new HttpsError("failed-precondition", `You can belong to ${MAX_HOMES} homes. Leave one first.`);
  return { householdId: hid, homeIds: [...homes, hid] };
}

const tokenPhone = (req: CallableRequest) => req.auth?.token.phone_number as string | undefined;

function memberDoc(user: DocumentSnapshot, role: Role, phone: string | undefined) {
  const photo = user.get("photoUrl");
  return {
    role, displayName: (user.get("displayName") as string | undefined) || "Member",
    phoneMasked: phone ? maskPhone(phone) : "", joinedAt: FieldValue.serverTimestamp(),
    lastActiveAt: FieldValue.serverTimestamp(), ...(photo ? { avatarUrl: photo } : {}),
  };
}

export const createHousehold = onCall(async (req) => {
  const uid = requireUid(req);
  const name = requireString(req.data?.name, "Name", 2, 60);
  const { country, postalCode } = requirePostal(req.data?.country, req.data?.postalCode);
  const address = req.data?.address ? requireString(req.data.address, "Address", 1, 200) : null;
  const photoUrl = req.data?.photoUrl ?? null;
  if (photoUrl !== null && !(typeof photoUrl === "string" && /^https:\/\/.{1,1990}$/.test(photoUrl))) {
    throw new HttpsError("invalid-argument", "photoUrl must be an https link.");
  }
  return db.runTransaction(async (tx) => {
    const userRef = db.doc(`users/${uid}`);
    const user = await tx.get(userRef);
    const { code, ref: codeRef } = await freeCode(tx, householdCode);
    const ref = db.collection("households").doc(), mine = withHome(user, ref.id);
    tx.create(ref, {
      name, country, postalCode, area: `${country}_${postalCode}`, address, photoUrl, backupCode: code, createdBy: uid, plan: "free",
      inviteCountToday: 0, inviteResetAt: Timestamp.fromMillis(Date.now() + DAY), createdAt: FieldValue.serverTimestamp(),
    });
    tx.create(codeRef, { householdId: ref.id, inviteId: null });
    tx.create(ref.collection("members").doc(uid), memberDoc(user, "ADMIN", tokenPhone(req)));
    tx.create(ref.collection("stores").doc("any"), { name: "Any store", category: "any", source: "custom", openCount: 0 });
    tx.set(userRef, mine, { merge: true });
    return { householdId: ref.id, backupCode: code };
  });
});

async function sendSms(to: string, body: string): Promise<boolean> {
  const sid = optional(TWILIO_ACCOUNT_SID.value()), token = optional(TWILIO_AUTH_TOKEN.value()), from = optional(TWILIO_FROM.value());
  if (!sid || !token || !from) return false;
  try {
    const res = await fetch(`https://api.twilio.com/2010-04-01/Accounts/${sid}/Messages.json`, {
      method: "POST", signal: AbortSignal.timeout(10_000),
      headers: { Authorization: "Basic " + Buffer.from(`${sid}:${token}`).toString("base64") },
      body: new URLSearchParams({ To: to, From: from, Body: body }),
    });
    if (!res.ok) logger.error("Invite SMS refused", { status: res.status });
    return res.ok;
  } catch (e) {
    logger.error("Invite SMS failed", { error: String(e) });
    return false;
  }
}

const inviteText = (home: unknown, url: string, code: string) => `Join "${home}" on CartCrew, our shared shopping list: ${url} (code ${code})`;

/** Counts an invite message against the household's daily cap. Returns the fields to write. */
function takeInviteQuota(home: DocumentSnapshot) {
  const resetAt = home.get("inviteResetAt")?.toMillis() ?? 0;
  const fresh = resetAt <= Date.now();
  const used = fresh ? 0 : (home.get("inviteCountToday") ?? 0);
  if (used >= MAX_INVITES_PER_DAY) {
    throw new HttpsError("resource-exhausted", "This home has sent its 10 invites for today.", { retryAfter: Math.ceil((resetAt - Date.now()) / 1000) });
  }
  return { inviteCountToday: used + 1, ...(fresh ? { inviteResetAt: Timestamp.fromMillis(Date.now() + DAY) } : {}) };
}

export const sendPhoneInvite = onCall({ secrets: SMS_SECRETS }, async (req) => {
  const uid = requireUid(req);
  const hid = requireId(req.data?.householdId, "householdId");
  const phone = requirePhone(req.data?.phoneE164);
  const role = requireRole(req.data?.role);
  if (phone === tokenPhone(req)) throw new HttpsError("invalid-argument", "That is your own number.");
  const token = randomBytes(32).toString("base64url");
  const hash = phoneHash(phone);
  const expiresAt = Timestamp.fromMillis(Date.now() + INVITE_TTL);
  const owner = await getAuth().getUserByPhoneNumber(phone).then((u) => u.uid, () => null);

  const r = await db.runTransaction(async (tx) => {
    await requireAdmin(hid, uid, tx);
    const ref = household(hid);
    const [home, members, previous] = await Promise.all([
      tx.get(ref), tx.get(ref.collection("members")),
      tx.get(ref.collection("invitations").where("phoneHash", "==", hash).where("status", "==", "PENDING")),
    ]);
    if (members.size >= MAX_MEMBERS) throw new HttpsError("failed-precondition", "This home already has 15 members.");
    if (members.docs.some((m) => m.id === owner)) throw new HttpsError("already-exists", "That person is already in this home.");
    const quota = takeInviteQuota(home);
    const { code, ref: codeRef } = await freeCode(tx, inviteCode);
    const invite = ref.collection("invitations").doc();
    for (const p of previous.docs) closeInvite(tx, p, "REVOKED");
    tx.update(ref, quota);
    tx.create(invite, {
      phoneHash: hash, phoneMasked: maskPhone(phone), role, status: "PENDING", tokenHash: sha256(token), backupCode: code,
      expiresAt, createdBy: uid, createdAt: FieldValue.serverTimestamp(), lastSentAt: FieldValue.serverTimestamp(),
    });
    tx.create(codeRef, { householdId: hid, inviteId: invite.id });
    return { inviteId: invite.id, code, home: home.get("name") };
  });
  const joinUrl = `${baseUrl()}/join/${token}`;
  const smsSent = await sendSms(phone, inviteText(r.home, joinUrl, r.code));
  return { inviteId: r.inviteId, joinUrl, backupCode: r.code, expiresAt: expiresAt.toMillis(), smsSent };
});

/** Only the phone's hash is stored, so the admin's app sends the number again when it has it. */
export const resendInvite = onCall({ secrets: SMS_SECRETS }, async (req) => {
  const uid = requireUid(req);
  const hid = requireId(req.data?.householdId, "householdId");
  const iid = requireId(req.data?.inviteId, "inviteId");
  const phone = req.data?.phoneE164 == null ? null : requirePhone(req.data.phoneE164);
  const token = randomBytes(32).toString("base64url");
  const expiresAt = Timestamp.fromMillis(Date.now() + INVITE_TTL);
  const r = await db.runTransaction(async (tx) => {
    await requireAdmin(hid, uid, tx);
    const ref = household(hid).collection("invitations").doc(iid);
    const [home, inv] = await Promise.all([tx.get(household(hid)), tx.get(ref)]);
    if (!inv.exists) throw new HttpsError("not-found", "That invite no longer exists.");
    if (inv.get("status") !== "PENDING") throw new HttpsError("failed-precondition", "That invite is no longer open.");
    if (phone && phoneHash(phone) !== inv.get("phoneHash")) throw new HttpsError("invalid-argument", "That number doesn't match the invite.");
    const wait = Math.ceil(((inv.get("lastSentAt")?.toMillis() ?? 0) + MINUTE - Date.now()) / 1000);
    if (wait > 0) throw new HttpsError("resource-exhausted", `Wait ${wait} seconds before resending.`, { retryAfter: wait });
    tx.update(household(hid), takeInviteQuota(home));
    tx.update(ref, { tokenHash: sha256(token), expiresAt, lastSentAt: FieldValue.serverTimestamp() });
    return { code: inv.get("backupCode") as string, home: home.get("name") };
  });
  const joinUrl = `${baseUrl()}/join/${token}`;
  const smsSent = phone ? await sendSms(phone, inviteText(r.home, joinUrl, r.code)) : false;
  return { inviteId: iid, joinUrl, backupCode: r.code, expiresAt: expiresAt.toMillis(), smsSent };
});

function closeInvite(tx: Transaction, inv: DocumentSnapshot, status: "ACCEPTED" | "REVOKED" | "EXPIRED") {
  tx.update(inv.ref, { status });
  tx.delete(db.doc(`joinCodes/${inv.get("backupCode")}`));
}

export const revokeInvite = onCall(async (req) => {
  const uid = requireUid(req);
  const hid = requireId(req.data?.householdId, "householdId");
  const iid = requireId(req.data?.inviteId, "inviteId");
  await db.runTransaction(async (tx) => {
    await requireAdmin(hid, uid, tx);
    const inv = await tx.get(household(hid).collection("invitations").doc(iid));
    if (!inv.exists) throw new HttpsError("not-found", "That invite no longer exists.");
    if (inv.get("status") === "ACCEPTED") throw new HttpsError("failed-precondition", "That invite was already accepted.");
    if (inv.get("status") === "PENDING") closeInvite(tx, inv, "REVOKED");
  });
  return { status: "REVOKED" };
});

/** Open invites for the caller's verified phone, shown right after sign-in. */
export const getPendingInvites = onCall({ secrets: [PHONE_HASH_SALT] }, async (req) => {
  requireUid(req);
  const phone = tokenPhone(req);
  if (!phone) return { invites: [] };
  const snap = await db.collectionGroup("invitations").where("phoneHash", "==", phoneHash(phone)).where("status", "==", "PENDING").limit(10).get();
  const live = snap.docs.filter((d) => d.get("expiresAt").toMillis() > Date.now());
  const invites = await Promise.all(live.map(async (d) => {
    const home = d.ref.parent.parent as DocumentReference;
    return { inviteId: d.id, householdId: home.id, householdName: (await home.get()).get("name") ?? "", role: d.get("role") };
  }));
  return { invites };
});

/** Accepts a link token, a 6-digit invite code, a home's 6-character code, or an invite found by phone. */
export const acceptInvite = onCall({ secrets: [PHONE_HASH_SALT] }, async (req) => {
  const uid = requireUid(req);
  const phone = tokenPhone(req);
  if (!phone) throw new HttpsError("failed-precondition", "Verify your phone number first.");
  await rateLimit(`accept:${uid}`, 10, HOUR);

  const { token, backupCode, householdId, inviteId } = req.data ?? {};
  let hid: string, iid: string | null;
  if (typeof token === "string" && token) {
    const found = await db.collectionGroup("invitations").where("tokenHash", "==", sha256(token)).limit(1).get();
    if (found.empty) throw new HttpsError("not-found", "This invite link isn't valid any more.");
    hid = found.docs[0].ref.parent.parent!.id;
    iid = found.docs[0].id;
  } else if (typeof backupCode === "string" && backupCode) {
    const code = backupCode.trim().toUpperCase();
    const entry = /^[A-Z0-9]{6}$/.test(code) ? await db.doc(`joinCodes/${code}`).get() : null;
    if (!entry?.exists) throw new HttpsError("not-found", "No home uses that code.");
    hid = entry.get("householdId");
    iid = entry.get("inviteId");
  } else {
    hid = requireId(householdId, "householdId");
    iid = requireId(inviteId, "inviteId");
  }

  return db.runTransaction(async (tx) => {
    const ref = household(hid), userRef = db.doc(`users/${uid}`);
    const [user, home, members] = await Promise.all([tx.get(userRef), tx.get(ref), tx.get(ref.collection("members"))]);
    if (!home.exists) throw new HttpsError("not-found", "That home no longer exists.");
    const mine = members.docs.find((m) => m.id === uid);
    if (mine) {
      tx.set(userRef, { householdId: hid }, { merge: true }); // opens it
      return { householdId: hid, role: mine.get("role") as Role };
    }
    const homes = withHome(user, hid);

    let role: Role = "MEMBER";
    const inv = iid ? await tx.get(ref.collection("invitations").doc(iid)) : null;
    if (inv) {
      if (!inv.exists || inv.get("status") === "REVOKED") throw new HttpsError("not-found", "This invite was withdrawn.");
      if (inv.get("phoneHash") !== phoneHash(phone)) throw new HttpsError("failed-precondition", "This invite was sent to a different phone number.");
      if (inv.get("status") === "ACCEPTED") throw new HttpsError("failed-precondition", "This invite was already used.");
      if (inv.get("status") === "EXPIRED" || inv.get("expiresAt").toMillis() <= Date.now()) {
        throw new HttpsError("deadline-exceeded", "This invite has expired. Ask for a new one.");
      }
      role = inv.get("role");
    }
    if (members.size >= MAX_MEMBERS) throw new HttpsError("resource-exhausted", "This home already has 15 members.");
    if (inv) closeInvite(tx, inv, "ACCEPTED");
    const member = memberDoc(user, role, phone);
    tx.create(ref.collection("members").doc(uid), member);
    tx.set(userRef, homes, { merge: true });
    addLog(tx, hid, `join_${uid}_${Date.now()}`, { type: "MEMBER_JOINED", actorUid: uid, actorName: member.displayName, summary: "joined the home", plan: home.get("plan") });
    return { householdId: hid, role };
  });
});

/** Promote, demote, remove, or leave (remove yourself). A home always keeps one admin. */
export const manageMember = onCall(async (req) => {
  const uid = requireUid(req);
  const hid = requireId(req.data?.householdId, "householdId");
  const target = requireId(req.data?.uid, "uid");
  const action = req.data?.action;
  if (!["promote", "demote", "remove"].includes(action)) throw new HttpsError("invalid-argument", "Unknown action.");
  const last = await db.runTransaction(async (tx) => {
    const ref = household(hid);
    const members = (await tx.get(ref.collection("members"))).docs;
    const me = members.find((m) => m.id === uid), them = members.find((m) => m.id === target);
    const leaving = action === "remove" && target === uid;
    if (!me || (!leaving && me.get("role") !== "ADMIN")) throw new HttpsError("permission-denied", "Only an admin can do this.");
    if (!them) throw new HttpsError("not-found", "That person is not in this home.");
    const admins = members.filter((m) => m.get("role") === "ADMIN");
    if (action !== "promote" && members.length > 1 && admins.length === 1 && admins[0].id === target) {
      throw new HttpsError("failed-precondition", "Make someone else an admin first.", { reason: "TRANSFER_ADMIN" });
    }
    if (action === "demote" && members.length === 1) throw new HttpsError("failed-precondition", "A home needs an admin.");
    // Someone who is removed knows the home code, so it is replaced. Otherwise they could walk straight back in.
    const swap = action === "remove" && !leaving ? { home: await tx.get(ref), next: await freeCode(tx, householdCode) } : null;
    const user = action === "remove" ? await tx.get(db.doc(`users/${target}`)) : null;
    if (!user) {
      tx.update(them.ref, { role: action === "promote" ? "ADMIN" : "MEMBER" });
      return false;
    }
    if (swap) {
      const old = swap.home.get("backupCode");
      if (old) tx.delete(db.doc(`joinCodes/${old}`));
      tx.create(swap.next.ref, { householdId: hid, inviteId: null });
      tx.update(ref, { backupCode: swap.next.code });
    }
    tx.delete(them.ref);
    const left = homesOf(user).filter((h) => h !== hid), open = user.get("householdId");
    tx.set(user.ref, { homeIds: left, householdId: open && open !== hid ? open : left[0] ?? null }, { merge: true });
    return members.length === 1;
  });
  if (last) await deleteHousehold(hid);
  return { ok: true };
});

async function deleteHousehold(hid: string) {
  const codes = await db.collection("joinCodes").where("householdId", "==", hid).get();
  await Promise.all(codes.docs.map((c) => c.ref.delete()));
  await db.recursiveDelete(household(hid));
}

const DELETED = "deleted";

/** Requires a sign-in from the last five minutes. Safe to call again if it stops half way. */
export const deleteAccount = onCall({ timeoutSeconds: 300 }, async (req) => {
  const uid = requireUid(req);
  if (Date.now() / 1000 - (req.auth!.token.auth_time ?? 0) > 300) {
    throw new HttpsError("failed-precondition", "Confirm it's you first.", { reason: "REAUTH" });
  }
  const userRef = db.doc(`users/${uid}`);
  const homes = await Promise.all(homesOf(await userRef.get()).map(async (hid) => ({ hid, members: (await household(hid).collection("members").get()).docs })));
  // All homes are checked before any is touched.
  for (const { members } of homes) {
    const admins = members.filter((m) => m.get("role") === "ADMIN");
    if (members.length > 1 && admins.length === 1 && admins[0].id === uid) {
      throw new HttpsError("failed-precondition", "Make someone else an admin first.", { reason: "TRANSFER_ADMIN" });
    }
  }
  for (const { hid, members } of homes) {
    if (members.every((m) => m.id === uid)) {
      await deleteHousehold(hid);
    } else if (members.some((m) => m.id === uid)) {
      await anonymize(hid, uid);
      // Re-checks the admin rule in a transaction, in case roles changed meanwhile.
      await manageMember.run({ ...req, data: { householdId: hid, uid, action: "remove" } } as CallableRequest);
    }
  }
  await getStorage().bucket().deleteFiles({ prefix: `uploads/${uid}/` }).catch((e) => logger.warn("Upload cleanup failed", { error: String(e) }));
  await db.recursiveDelete(userRef);
  for (;;) {
    const tokens = (await db.collection("oauthTokens").where("uid", "==", uid).limit(400).get()).docs;
    if (!tokens.length) break;
    const batch = db.batch();
    tokens.forEach((t) => batch.delete(t.ref));
    await batch.commit();
  }
  await getAuth().deleteUser(uid).catch((e) => { if (e.code !== "auth/user-not-found") throw e; });
  return { ok: true };
});

async function anonymize(hid: string, uid: string) {
  const h = household(hid);
  const writer = db.bulkWriter();
  const swap = async (col: string, field: string, extra = {}) => {
    for (const d of (await h.collection(col).where(field, "==", uid).get()).docs) writer.update(d.ref, { [field]: DELETED, ...extra });
  };
  for (const f of ["addedBy", "boughtBy", "updatedBy", "dismissedBy"]) await swap("items", f);
  await swap("homeStock", "lastBoughtBy");
  await swap("activityLogs", "actorUid", { actorName: "Deleted Member" });
  await swap("invitations", "createdBy");
  // itemMerges was used for one day. Its rows expire by themselves, and this can go after January 2027.
  for (const f of ["addedBy", "updatedBy", "boughtBy", "dismissedBy"]) await swap("itemMerges", f);
  for (const col of ["items", "itemMerges"]) for (const d of (await h.collection(col).where("askedBy", "array-contains", uid).get()).docs) {
    writer.update(d.ref, { askedBy: FieldValue.arrayRemove(uid) });
  }
  for (const d of (await h.collection("items").where("alsoTappedBy", "array-contains", uid).get()).docs) {
    writer.update(d.ref, { alsoTappedBy: FieldValue.arrayRemove(uid) });
  }
  await writer.close();
}

export const cleanupExpiredInvites = onSchedule("every 1 hours", async () => {
  for (;;) {
    const snap = await db.collectionGroup("invitations").where("status", "==", "PENDING").where("expiresAt", "<", Timestamp.now()).limit(200).get();
    if (snap.empty) return;
    const batch = db.batch();
    for (const d of snap.docs) {
      batch.update(d.ref, { status: "EXPIRED" });
      batch.delete(db.doc(`joinCodes/${d.get("backupCode")}`));
    }
    await batch.commit();
  }
});

/** Runs before Firebase Auth sends any code, so a modified app can't get around it. Needs Identity Platform. */
export const limitOtpSms = beforeSmsSent(async (event) => {
  const phone = event.additionalUserInfo?.phoneNumber;
  if (phone) await rateLimit(`otp:phone:${phone}`, 5, HOUR);
  // A whole family often registers on one Wi-Fi.
  if (event.ipAddress) await rateLimit(`otp:ip:${event.ipAddress}`, 30, HOUR);
});
