import { randomBytes } from "node:crypto";
import type { Response } from "express";
import { getAuth } from "firebase-admin/auth";
import { onCall, type Request } from "firebase-functions/v2/https";
import { DAY, FieldValue, HOUR, HttpsError, MINUTE, Timestamp, baseUrl, db, household, rateLimit, requireId, requireUid, sha256 } from "../common.js";
import { SCOPES, ToolError, type Ctx, type Scope, type Source } from "./engine.js";

const ACCESS_TTL = HOUR, REFRESH_TTL = 30 * DAY, CODE_TTL = 5 * MINUTE;
/** A retry this soon after a refresh is a lost reply, not a stolen token. */
const REFRESH_LEEWAY = 30_000;
const random = () => randomBytes(32).toString("base64url");
const at = (ms: number) => Timestamp.fromMillis(Date.now() + ms);
const tokenRef = (raw: string) => db.doc(`oauthTokens/${sha256(raw)}`);

/** Tokens are random and stored only as hashes. `grant` ties them to one approval, so connecting again after a disconnect never revives old ones. */
type Token = {
  type: "code" | "access" | "refresh"; app: string; grant: string; uid: string; hid: string; clientId: string; scopes: Scope[]; source: Source;
  redirectUri?: string; challenge?: string; usedAt?: Timestamp; purgeAt: Timestamp;
};
type Client = { id: string; name: string; redirectUris: string[] };

class OAuthError extends Error {
  constructor(readonly code: string, message: string, readonly status = 400) { super(message); }
}

/** ChatGPT keeps its access only where this is offered. Every connection gets a refresh token here, asked for or not. */
const OFFERED = [...Object.keys(SCOPES), "offline_access"];
const resource = () => `${baseUrl()}/mcp`;
export const protectedResource = () => ({
  resource: resource(), authorization_servers: [baseUrl()], scopes_supported: OFFERED, bearer_methods_supported: ["header"], resource_name: "CartCrew",
});
export const serverMetadata = () => ({
  issuer: baseUrl(), authorization_endpoint: `${baseUrl()}/oauth/authorize`, token_endpoint: `${baseUrl()}/oauth/token`,
  revocation_endpoint: `${baseUrl()}/oauth/revoke`, registration_endpoint: `${baseUrl()}/oauth/register`, scopes_supported: OFFERED,
  response_types_supported: ["code"], grant_types_supported: ["authorization_code", "refresh_token"], code_challenge_methods_supported: ["S256"],
  token_endpoint_auth_methods_supported: ["none"], revocation_endpoint_auth_methods_supported: ["none"], authorization_response_iss_parameter_supported: true,
});

const LOOPBACK = ["localhost", "127.0.0.1", "[::1]"];
function redirectUrl(raw: unknown): URL | null {
  if (typeof raw !== "string" || raw.length > 2000 || !URL.canParse(raw) || raw.includes("#")) return null;
  const u = new URL(raw);
  if (u.username || u.password) return null;
  return u.protocol === "https:" || (u.protocol === "http:" && LOOPBACK.includes(u.hostname)) ? u : null;
}
/** Apps on a computer listen on whichever port is free, so the port is ignored there and nowhere else (RFC 8252). */
function allowed(client: Client, raw: unknown): URL | null {
  const u = redirectUrl(raw);
  if (!u) return null;
  const portless = (x: URL) => `${x.hostname}${x.pathname}${x.search}`;
  const ok = client.redirectUris.some((r) => r === raw || (u.protocol === "http:" && r.startsWith("http:") && portless(new URL(r)) === portless(u)));
  return ok ? u : null;
}

const GOOGLE = /^oauth-redirect(-sandbox|-test)?\.googleusercontent\.com$/;
/** Known assistants are recognised by where the answer is sent. A client can call itself anything, so its name proves nothing. */
function identify(host: string, claimed: string): { source: Source; name: string } {
  const under = (d: string) => host === d || host.endsWith(`.${d}`);
  if (under("chatgpt.com") || under("openai.com")) return { source: "chatgpt", name: "ChatGPT" };
  if (under("claude.ai") || under("claude.com")) return { source: "claude", name: "Claude" };
  if (GOOGLE.test(host)) return { source: "gemini", name: "Gemini" };
  return { source: "assistant", name: claimed };
}

export async function register(req: Request, res: Response) {
  await rateLimit(`register:${req.ip}`, 20, HOUR);
  const uris = req.body?.redirect_uris;
  if (!Array.isArray(uris) || !uris.length || uris.length > 10 || !uris.every(redirectUrl)) {
    throw new OAuthError("invalid_redirect_uri", "Use https redirect addresses, or http on this computer.");
  }
  const name = (typeof req.body.client_name === "string" ? req.body.client_name : "").replace(/[\p{C}\s]+/gu, " ").trim().slice(0, 60) || "Assistant";
  const id = random();
  // Removed after a day unless someone approves it.
  await db.doc(`oauthClients/${id}`).create({ name, redirectUris: uris, purgeAt: at(DAY) });
  res.status(201).json({
    client_id: id, client_id_issued_at: Math.floor(Date.now() / 1000), client_name: name, redirect_uris: uris,
    grant_types: ["authorization_code", "refresh_token"], response_types: ["code"], token_endpoint_auth_method: "none",
  });
}

const one = (v: unknown) => (typeof v === "string" && v ? v : undefined);

async function readRequest(p: Record<string, unknown>) {
  const id = one(p.client_id);
  const doc = id && /^[\w-]{43}$/.test(id) ? await db.doc(`oauthClients/${id}`).get() : null;
  if (!doc?.exists) throw new OAuthError("invalid_client", "CartCrew doesn't know this assistant. Remove CartCrew there and add it again.");
  const client = { id: id!, name: doc.get("name"), redirectUris: doc.get("redirectUris") } as Client;
  const redirect = allowed(client, p.redirect_uri);
  // Without a trusted address the error must be shown here, never sent on.
  if (!redirect) throw new OAuthError("invalid_request", "The assistant asked to send you to an address it didn't register.");
  const back = (params: Record<string, string>) => {
    const u = new URL(redirect);
    for (const [k, v] of Object.entries({ ...params, iss: baseUrl(), ...(one(p.state) ? { state: p.state as string } : {}) })) u.searchParams.set(k, v);
    return u.href;
  };
  const asked = (one(p.scope) ?? "").split(" ").filter((s) => s && s !== "offline_access");
  const scopes = (Object.keys(SCOPES) as Scope[]).filter((s) => !asked.length || asked.includes(s));
  const problem =
    p.response_type !== "code" ? "unsupported_response_type"
    : p.code_challenge_method !== "S256" || !/^[\w-]{43}$/.test(one(p.code_challenge) ?? "") ? "invalid_request"
    : !rightResource(p.resource) ? "invalid_target"
    : !scopes.length ? "invalid_scope" : null;
  return { client, redirect, redirectUri: p.redirect_uri as string, back, scopes, challenge: p.code_challenge as string, problem, ...identify(redirect.hostname, client.name) };
}
const rightResource = (r: unknown) => r === undefined || (typeof r === "string" && [baseUrl(), resource()].includes(r.replace(/\/$/, "")));

const esc = (s: string) => s.replace(/[&<>"']/g, (c) => `&#${c.charCodeAt(0)};`);
function page(res: Response, status: number, body: string) {
  res.status(status).set({
    "Content-Type": "text/html; charset=utf-8", "X-Frame-Options": "DENY", "Referrer-Policy": "no-referrer",
    "Content-Security-Policy": [
      "default-src 'none'", "script-src 'self' https://apis.google.com https://www.google.com https://www.gstatic.com https://www.recaptcha.net",
      "style-src 'self' 'unsafe-inline'", "img-src 'self' data: https://www.gstatic.com", "font-src 'self'", "base-uri 'none'", "form-action 'none'", "frame-ancestors 'none'",
      "connect-src 'self' https://identitytoolkit.googleapis.com https://securetoken.googleapis.com https://www.google.com",
      `frame-src https://${process.env.GCLOUD_PROJECT}.firebaseapp.com https://www.google.com https://www.recaptcha.net`,
    ].join("; "),
  }).send(`<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="robots" content="noindex"><title>Connect to CartCrew</title><link rel="stylesheet" href="/page.css"></head><body><main>${body}</main></body></html>`);
}

export async function authorizePage(req: Request, res: Response) {
  let r;
  try {
    r = await readRequest(req.query);
  } catch (e) {
    if (!(e instanceof OAuthError)) throw e;
    return page(res, 400, `<h1>This connection didn't work</h1><p>${esc(e.message)}</p>`);
  }
  if (r.problem) return void res.redirect(302, r.back({ error: r.problem }));
  // Served by Firebase Hosting from the project's own settings, so no keys are kept in the code.
  const sdk = "/__/firebase/12.19.0";
  page(res, 200, `
    <h1>Connect ${esc(r.name)} to CartCrew?</h1>
    <p>${r.source === "assistant" ? `This app calls itself ${esc(r.name)}. We can't confirm that. ` : r.source === "gemini" ? "Other apps can use this Google address too, so only allow it if you started this in Gemini yourself. " : ""}Your answer goes to <strong>${esc(r.redirect.host)}</strong>.</p>
    <p>It will be able to do this in the home you have open in CartCrew:</p>
    <ul>${r.scopes.map((s) => `<li>${esc(SCOPES[s])}</li>`).join("")}</ul>
    <section id="signed-out" hidden>
      <h2>Sign in first</h2>
      <form id="phone-form"><label for="phone">Phone number with country code</label><input id="phone" type="tel" autocomplete="tel" placeholder="+1 512 555 0100" required><button>Text me a code</button></form>
      <form id="code-form" hidden><label for="code">6-digit code</label><input id="code" inputmode="numeric" autocomplete="one-time-code" pattern="[0-9]{6}" required><button>Sign in</button></form>
      <button id="google" class="quiet">Continue with Google</button>
    </section>
    <section id="signed-in" hidden>
      <p>Signed in as <strong id="who"></strong>. <button id="switch" class="link">Use another account</button></p>
      <button id="allow">Allow</button><button id="deny" class="quiet" data-to="${esc(r.back({ error: "access_denied" }))}">Cancel</button>
    </section>
    <p id="message" role="alert"></p><div id="captcha"></div>
    <p class="small">You can disconnect it at any time in CartCrew, under AI assistants.</p>
    <script src="${sdk}/firebase-app-compat.js"></script><script src="${sdk}/firebase-auth-compat.js"></script><script src="/__/firebase/init.js"></script><script src="/connect.js"></script>`);
}

/** Called by the page with the person's fresh Firebase sign-in, which another site can't forge. */
export async function approve(req: Request, res: Response) {
  const r = await readRequest(req.body?.request ?? {});
  if (r.problem) throw new OAuthError(r.problem, "Start again from your assistant.");
  const user = await getAuth().verifyIdToken(String(req.body?.idToken ?? ""), true).catch(() => { throw new OAuthError("login_required", "Sign in again.", 401); });
  await rateLimit(`approve:${user.uid}`, 20, HOUR);
  const hid = (await db.doc(`users/${user.uid}`).get()).get("householdId");
  if (!hid || !(await household(hid).collection("members").doc(user.uid).get()).exists) {
    throw new OAuthError("access_denied", "This account has no home yet. Create or join one in the CartCrew app, then try again.", 403);
  }
  const code = random(), app = sha256(r.client.id).slice(0, 24);
  // Approving a working connection again keeps it working, because Gemini may never collect the new code. Allowing less cuts the old one.
  const old = await db.doc(`users/${user.uid}/connectedApps/${app}`).get();
  const keep = old.get("status") === "ACTIVE" && (old.get("scopes") as Scope[]).every((s) => r.scopes.includes(s));
  const grant: string = keep ? old.get("grant") : random();
  const batch = db.batch();
  batch.set(db.doc(`users/${user.uid}/connectedApps/${app}`), {
    clientName: r.name, source: r.source, scopes: r.scopes, hid, grant, status: "ACTIVE", createdAt: FieldValue.serverTimestamp(), lastUsedAt: null,
  });
  batch.update(db.doc(`oauthClients/${r.client.id}`), { purgeAt: FieldValue.delete() });
  batch.create(tokenRef(code), {
    type: "code", app, grant, uid: user.uid, hid, clientId: r.client.id, scopes: r.scopes, source: r.source, redirectUri: r.redirectUri, challenge: r.challenge, purgeAt: at(CODE_TTL),
  } satisfies Token);
  await batch.commit();
  res.json({ redirect: r.back({ code }) });
}

const appRef = (t: Token) => db.doc(`users/${t.uid}/connectedApps/${t.app}`);
const active = (app: FirebaseFirestore.DocumentSnapshot, t: Token) => app.get("status") === "ACTIVE" && app.get("grant") === t.grant;

export async function token(req: Request, res: Response) {
  const b = req.body ?? {}, grantType = b.grant_type;
  if (grantType !== "authorization_code" && grantType !== "refresh_token") throw new OAuthError("unsupported_grant_type", "Use authorization_code or refresh_token.");
  if (!rightResource(b.resource)) throw new OAuthError("invalid_target", "Unknown resource.");
  const raw = one(grantType === "refresh_token" ? b.refresh_token : b.code) ?? "";
  const clientId = one(b.client_id) ?? Buffer.from(/^Basic (.+)$/i.exec(req.get("authorization") ?? "")?.[1] ?? "", "base64").toString().split(":")[0];
  const access = random(); let refresh = random();
  const granted = await db.runTransaction(async (tx) => {
    const ref = tokenRef(raw), t = (await tx.get(ref)).data() as Token | undefined;
    if (!t || t.type !== (grantType === "refresh_token" ? "refresh" : "code") || t.clientId !== clientId) return null;
    const app = await tx.get(appRef(t));
    if (!active(app, t)) return null;
    // Asked of the client, as Gemini connections made before it was recognised carry another source.
    const google = t.type === "refresh" && ((await tx.get(db.doc(`oauthClients/${t.clientId}`))).get("redirectUris") ?? []).some((u: string) => GOOGLE.test(new URL(u).hostname));
    if (google && t.purgeAt.toMillis() > Date.now()) {
      // Google keeps one refresh token per connection and asks servers to extend it in place of replacing it.
      const { usedAt: _, ...same } = { ...t, source: "gemini" as const };
      tx.update(ref, { purgeAt: at(REFRESH_TTL), source: "gemini" });
      tx.update(app.ref, { source: "gemini", clientName: "Gemini" });
      tx.create(tokenRef(access), { ...same, type: "access", purgeAt: at(ACCESS_TTL) });
      refresh = raw;
      return t.scopes;
    }
    if (t.usedAt && (t.type === "code" || Date.now() - t.usedAt.toMillis() > REFRESH_LEEWAY)) {
      // Used twice means someone copied it, so the whole connection is cut.
      tx.update(app.ref, { status: "REVOKED" });
      return null;
    }
    if (t.purgeAt.toMillis() <= Date.now()) return null;
    if (t.type === "code" && (t.redirectUri !== b.redirect_uri || sha256url(one(b.code_verifier) ?? "") !== t.challenge)) return null;
    const { redirectUri: _r, challenge: _c, usedAt: _u, ...base } = t;
    // A used code must be remembered for as long as its tokens could live, or its reuse would go unnoticed.
    tx.update(ref, { usedAt: t.usedAt ?? Timestamp.now(), ...(t.type === "code" ? { purgeAt: at(REFRESH_TTL) } : {}) });
    tx.create(tokenRef(access), { ...base, type: "access", purgeAt: at(ACCESS_TTL) });
    tx.create(tokenRef(refresh), { ...base, type: "refresh", purgeAt: at(REFRESH_TTL) });
    return t.scopes;
  });
  if (!granted) throw new OAuthError("invalid_grant", "This sign-in has expired or was already used. Connect CartCrew again.");
  res.json({ access_token: access, token_type: "Bearer", expires_in: ACCESS_TTL / 1000, refresh_token: refresh, scope: granted.join(" ") });
}
const sha256url = (s: string) => Buffer.from(sha256(s), "hex").toString("base64url");

export async function revoke(req: Request, res: Response) {
  const t = (await tokenRef(one(req.body?.token) ?? "").get()).data() as Token | undefined;
  if (t && (await appRef(t).get()).get("grant") === t.grant) await appRef(t).update({ status: "REVOKED" });
  res.status(200).json({});
}

/** Checked on every call, so disconnecting in the app takes effect on the very next one. */
export async function authenticate(req: Request): Promise<Ctx> {
  const expired = new ToolError("AUTH_EXPIRED", "Connect CartCrew again to continue.");
  const raw = /^Bearer ([\w-]{43})$/i.exec(req.get("authorization") ?? "")?.[1];
  if (!raw) throw expired;
  const t = (await tokenRef(raw).get()).data() as Token | undefined;
  if (!t || t.type !== "access" || t.purgeAt.toMillis() <= Date.now()) throw expired;
  const app = await appRef(t).get();
  if (!active(app, t)) throw expired;
  if (Date.now() - (app.get("lastUsedAt")?.toMillis() ?? 0) > 5 * MINUTE) await app.ref.update({ lastUsedAt: FieldValue.serverTimestamp() });
  // Someone with two homes means the one they have open in the app. Each call checks that they belong to it.
  const hid = ((await db.doc(`users/${t.uid}`).get()).get("householdId") as string | null) ?? t.hid;
  return { uid: t.uid, hid, source: t.source, scopes: new Set(t.scopes) };
}

export function oauthFailure(e: unknown, res: Response): boolean {
  if (e instanceof OAuthError) res.status(e.status).json({ error: e.code, error_description: e.message });
  else if (e instanceof HttpsError && e.code === "resource-exhausted") res.status(429).json({ error: "temporarily_unavailable", error_description: e.message });
  else return false;
  return true;
}

export const disconnectAssistant = onCall(async (req) => {
  const ref = db.doc(`users/${requireUid(req)}/connectedApps/${requireId(req.data?.id, "id")}`);
  if (!(await ref.get()).exists) throw new HttpsError("not-found", "That assistant isn't connected.");
  await ref.update({ status: "REVOKED" });
  return { ok: true };
});
