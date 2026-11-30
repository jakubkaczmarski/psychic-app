// Accounts: Sign in with Apple is the only way in, so there are no passwords here.
//
//   POST   /v1/auth/apple     sign in (or up) with Apple's identity token → a session token
//   GET    /v1/me             who this session is
//   PATCH  /v1/me             change the display name or psychic
//   POST   /v1/auth/signout   end this session
//   DELETE /v1/account        delete the account and everything tied to it
//
// The app keeps the session token and sends it as `Authorization: Bearer …` next to its device id.
// Only a hash of the token is stored, so a copy of the database can't be used to sign in as anyone.

import crypto from "node:crypto";
import http from "node:http";
import type pg from "pg";
import type { Apple } from "./apple.ts";
import { befriendFromReadings } from "./friends.ts";
import { getPsychic } from "./psychics.ts";
import { allow, cleanAvatar, clientIP, readJSON, requireDevice, sendJSON } from "./util.ts";

export interface User {
  id: string;
  name: string;
  psychicId: string | null;
  /** The id of the avatar they picked in the app, if any. */
  avatar: string | null;
}

export interface AccountDeps {
  db: () => Promise<pg.Pool>;
  apple: Apple;
}

const MAX_NAME = 40;
/** Sign-in attempts one IP may make per rolling 24 hours. */
const SIGN_INS_PER_DAY = 40;

const hash = (token: string) => crypto.createHash("sha256").update(token).digest("hex");

function cleanName(value: unknown): string {
  if (typeof value !== "string") return "";
  return value.replace(/[\p{Cc}\p{Cf}]/gu, " ").replace(/\s+/g, " ").trim().slice(0, MAX_NAME);
}

function bearer(req: http.IncomingMessage): string | null {
  const match = /^Bearer ([A-Za-z0-9_-]{20,200})$/.exec(String(req.headers.authorization ?? ""));
  return match ? match[1] : null;
}

/**
 * The signed-in user behind a request: null when it carries no session token, "invalid" when it carries
 * one that isn't (or is no longer) a session. An app holding an invalid token should sign in again.
 */
export async function sessionUser(db: pg.Pool, req: http.IncomingMessage): Promise<User | null | "invalid"> {
  const token = bearer(req);
  if (!token) return req.headers.authorization ? "invalid" : null;
  const found = await db.query<{ id: string; display_name: string; psychic_id: string | null; avatar: string | null }>(
    `UPDATE sessions SET last_used_at = now() FROM users
     WHERE sessions.token_hash = $1 AND users.id = sessions.user_id
     RETURNING users.id, users.display_name, users.psychic_id, users.avatar`,
    [hash(token)],
  );
  const row = found.rows[0];
  return row ? { id: row.id, name: row.display_name, psychicId: row.psychic_id, avatar: row.avatar } : "invalid";
}

/** Answers 401 and returns undefined when the request carries a session token that isn't valid. */
export async function optionalUser(db: pg.Pool, req: http.IncomingMessage, res: http.ServerResponse): Promise<User | null | undefined> {
  const user = await sessionUser(db, req);
  if (user === "invalid") {
    sendJSON(res, 401, { code: "signed_out", message: "You've been signed out. Sign in again to carry on." });
    return undefined;
  }
  return user;
}

export function accountRoutes(deps: AccountDeps) {
  async function body(req: http.IncomingMessage, res: http.ServerResponse): Promise<Record<string, unknown> | null> {
    try {
      const parsed = await readJSON(req);
      if (parsed && typeof parsed === "object") return parsed as Record<string, unknown>;
    } catch {
      // fall through
    }
    sendJSON(res, 400, { code: "bad_request", message: "Body must be a JSON object under 200 KB." });
    return null;
  }

  /** Answers 401 and returns null unless the request is signed in. */
  async function signedIn(db: pg.Pool, req: http.IncomingMessage, res: http.ServerResponse): Promise<User | null> {
    const user = await optionalUser(db, req, res);
    if (user === null) sendJSON(res, 401, { code: "sign_in_required", message: "Sign in to do that." });
    return user ?? null;
  }

  async function signIn(req: http.IncomingMessage, res: http.ServerResponse) {
    const device = requireDevice(req, res);
    if (!device) return;
    if (!allow(`auth:${clientIP(req)}`, SIGN_INS_PER_DAY)) {
      return sendJSON(res, 429, { code: "daily_limit", message: "Too many sign-in attempts. Try again tomorrow." });
    }
    const b = await body(req, res);
    if (!b) return;
    if (typeof b.identityToken !== "string" || typeof b.nonce !== "string") {
      return sendJSON(res, 400, { code: "bad_request", message: "identityToken and nonce are needed." });
    }

    let sub: string;
    try {
      ({ sub } = await deps.apple.verify(b.identityToken, b.nonce));
    } catch (err) {
      console.error("Sign in with Apple refused:", err instanceof Error ? err.message : err);
      return sendJSON(res, 401, { code: "apple_rejected", message: "Apple couldn't confirm that sign-in. Try again." });
    }

    const name = cleanName(b.name);
    const psychicId = typeof b.psychicId === "string" && getPsychic(b.psychicId) ? b.psychicId : null;
    const refresh = typeof b.authorizationCode === "string" ? await deps.apple.exchange(b.authorizationCode) : null;

    const db = await deps.db();
    // A returning person keeps the name and psychic they had; what the app sends only fills gaps.
    const user = (
      await db.query<{ id: string; display_name: string; psychic_id: string | null; avatar: string | null; created: boolean }>(
        `INSERT INTO users (id, apple_sub, display_name, psychic_id, apple_refresh_token, avatar)
         VALUES ($1, $2, $3, $4, $5, $6)
         ON CONFLICT (apple_sub) DO UPDATE SET
           display_name = CASE WHEN users.display_name = '' THEN EXCLUDED.display_name ELSE users.display_name END,
           psychic_id = COALESCE(users.psychic_id, EXCLUDED.psychic_id),
           avatar = COALESCE(users.avatar, EXCLUDED.avatar),
           apple_refresh_token = COALESCE(EXCLUDED.apple_refresh_token, users.apple_refresh_token)
         RETURNING id, display_name, psychic_id, avatar, (xmax = 0) AS created`,
        [crypto.randomUUID(), sub, name, psychicId, refresh, cleanAvatar(b.avatar)],
      )
    ).rows[0];

    // This phone now belongs to the account, and so do the readings for two it took part in before signing in.
    await db.query(
      `INSERT INTO user_devices (device_id, user_id) VALUES ($1, $2)
       ON CONFLICT (device_id) DO UPDATE SET user_id = EXCLUDED.user_id, linked_at = now()`,
      [device, user.id],
    );
    await db.query("UPDATE pair_readings SET inviter_user = $2 WHERE inviter_device = $1 AND inviter_user IS NULL", [device, user.id]);
    await db.query("UPDATE pair_readings SET friend_user = $2 WHERE friend_device = $1 AND friend_user IS NULL", [device, user.id]);

    // Readings finished before signing in count towards friendships too.
    await befriendFromReadings(db, user.id);

    const token = crypto.randomBytes(32).toString("base64url");
    await db.query("INSERT INTO sessions (token_hash, user_id) VALUES ($1, $2)", [hash(token), user.id]);

    sendJSON(res, user.created ? 201 : 200, {
      token,
      user: { id: user.id, name: user.display_name, psychicId: user.psychic_id, avatar: user.avatar },
    });
  }

  async function me(req: http.IncomingMessage, res: http.ServerResponse) {
    const db = await deps.db();
    const user = await signedIn(db, req, res);
    if (user) sendJSON(res, 200, { user });
  }

  async function update(req: http.IncomingMessage, res: http.ServerResponse) {
    const db = await deps.db();
    const user = await signedIn(db, req, res);
    if (!user) return;
    const b = await body(req, res);
    if (!b) return;
    const name = b.name === undefined ? user.name : cleanName(b.name);
    if (!name) return sendJSON(res, 400, { code: "bad_request", message: "A name can't be empty." });
    let psychicId = user.psychicId;
    if (b.psychicId !== undefined) {
      if (typeof b.psychicId !== "string" || !getPsychic(b.psychicId)) return sendJSON(res, 400, { code: "bad_request", message: "Unknown psychic." });
      psychicId = b.psychicId;
    }
    // null clears the avatar (back to their initial); leaving it out keeps it.
    const avatar = b.avatar === undefined ? user.avatar : cleanAvatar(b.avatar);
    await db.query("UPDATE users SET display_name = $2, psychic_id = $3, avatar = $4 WHERE id = $1", [user.id, name, psychicId, avatar]);
    sendJSON(res, 200, { user: { id: user.id, name, psychicId, avatar } });
  }

  async function signOut(req: http.IncomingMessage, res: http.ServerResponse) {
    const db = await deps.db();
    const token = bearer(req);
    if (token) await db.query("DELETE FROM sessions WHERE token_hash = $1", [hash(token)]);
    sendJSON(res, 200, { ok: true });
  }

  async function remove(req: http.IncomingMessage, res: http.ServerResponse) {
    const db = await deps.db();
    const user = await signedIn(db, req, res);
    if (!user) return;

    const refresh = (await db.query<{ apple_refresh_token: string | null }>("SELECT apple_refresh_token FROM users WHERE id = $1", [user.id]))
      .rows[0]?.apple_refresh_token ?? null;

    // Everything of theirs goes in one step: readings for two they were part of, then the account,
    // which takes its sessions and linked phones with it.
    const conn = await db.connect();
    try {
      await conn.query("BEGIN");
      await conn.query("DELETE FROM pair_readings WHERE inviter_user = $1 OR friend_user = $1 OR invited_user = $1", [user.id]);
      await conn.query("DELETE FROM users WHERE id = $1", [user.id]);
      await conn.query("COMMIT");
    } catch (err) {
      await conn.query("ROLLBACK").catch(() => {});
      throw err;
    } finally {
      conn.release();
    }

    // The data is gone either way; if Apple can't be reached the sign-in simply lapses on its own.
    await deps.apple.revoke(refresh).catch((err) => console.error(err instanceof Error ? err.message : err));
    sendJSON(res, 200, { ok: true });
  }

  /** Answers the request if it is one of the routes above; returns false if it isn't. */
  async function handle(req: http.IncomingMessage, res: http.ServerResponse, url: URL): Promise<boolean> {
    const route = `${req.method} ${url.pathname}`;
    if (route === "POST /v1/auth/apple") await signIn(req, res);
    else if (route === "GET /v1/me") await me(req, res);
    else if (route === "PATCH /v1/me") await update(req, res);
    else if (route === "POST /v1/auth/signout") await signOut(req, res);
    else if (route === "DELETE /v1/account") await remove(req, res);
    else return false;
    return true;
  }

  return { handle };
}
