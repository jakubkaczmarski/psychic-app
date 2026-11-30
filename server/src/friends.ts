// Friends: people become friends when a reading for two between them finishes, or by accepting an
// "add me" link. Either can remove, block or report the other. Everything here needs an account,
// except looking at an "add me" link and reporting an invitation.
//
//   GET    /v1/friends                        friends (with today's cards), invitations to read, blocked people
//   DELETE /v1/friends/<id>                   remove a friend
//   POST   /v1/friends/<id>/block             block someone (also removes the friendship)
//   POST   /v1/friends/<id>/report            report someone
//   DELETE /v1/blocks/<id>                    unblock
//   POST   /v1/friend-invites                 make an "add me" link
//   GET    /v1/friend-invites/<code>          who it is from
//   POST   /v1/friend-invites/<code>/accept   become friends
//   PUT    /v1/daily-card                     tell the server which card of the day was turned
//   POST   /v1/pairs/<code>/report            report the other person in a reading for two, or its invitation
//   POST   /v1/pairs/<code>/block             block the other person in a reading for two
//   GET    /f/<code>                          the page an "add me" link opens in a browser

import crypto from "node:crypto";
import http from "node:http";
import type pg from "pg";
import { type User, optionalUser } from "./accounts.ts";
import { findCard } from "./cards.ts";
import { friendPage } from "./invite.ts";
import { allow, clientIP, photoPath, readJSON, requireDevice, sendJSON } from "./util.ts";

export interface FriendDeps {
  db: () => Promise<pg.Pool>;
  publicURL?: string;
  appStoreURL?: string;
}

const ALPHABET = "ABCDEFGHJKMNPQRSTUVWXYZ23456789";
// Longer than a reading's code: an "add me" link is only ever tapped, never typed.
const CODE_LENGTH = 10;
const CODE = new RegExp(`^[${ALPHABET}]{${CODE_LENGTH}}$`);
const PAIR_CODE = new RegExp(`^[${ALPHABET}]{6}$`);
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const INVITE_DAYS = 30;
const REASONS = new Set(["harassment", "inappropriate", "spam", "other"]);
/** "Add me" links one account may make, and reports one IP may send, per rolling 24 hours. */
const INVITES_PER_DAY = 20;
const REPORTS_PER_DAY = 20;

const nameOr = (name: string | null) => name || "A friend";

/** Whether either of the two has blocked the other. */
export async function isBlocked(db: pg.Pool, a: string, b: string): Promise<boolean> {
  const found = await db.query(
    "SELECT 1 FROM blocks WHERE (blocker = $1 AND blocked = $2) OR (blocker = $2 AND blocked = $1) LIMIT 1",
    [a, b],
  );
  return found.rows.length > 0;
}

export async function areFriends(db: pg.Pool, a: string, b: string): Promise<boolean> {
  const found = await db.query(
    "SELECT 1 FROM friendships WHERE user_a = LEAST($1::uuid, $2::uuid) AND user_b = GREATEST($1::uuid, $2::uuid)",
    [a, b],
  );
  return found.rows.length > 0;
}

/** Makes two accounts friends, unless one has blocked the other. Safe to call again. */
export async function befriend(db: pg.Pool, a: string, b: string): Promise<boolean> {
  if (a === b || (await isBlocked(db, a, b))) return false;
  await db.query(
    `INSERT INTO friendships (user_a, user_b) VALUES (LEAST($1::uuid, $2::uuid), GREATEST($1::uuid, $2::uuid))
     ON CONFLICT DO NOTHING`,
    [a, b],
  );
  return true;
}

/** Friendships owed for readings for two that finished between two accounts. Run after an account adopts earlier readings. */
export async function befriendFromReadings(db: pg.Pool, user: string): Promise<void> {
  const others = await db.query<{ other: string }>(
    `SELECT DISTINCT CASE WHEN inviter_user = $1 THEN friend_user ELSE inviter_user END AS other
     FROM pair_readings
     WHERE status = 'done' AND inviter_user IS NOT NULL AND friend_user IS NOT NULL AND (inviter_user = $1 OR friend_user = $1)`,
    [user],
  );
  for (const { other } of others.rows) await befriend(db, user, other);
}

export function friendRoutes(deps: FriendDeps) {
  const linkBase = (req: http.IncomingMessage) => {
    if (deps.publicURL) return deps.publicURL.replace(/\/+$/, "");
    const proto = String(req.headers["x-forwarded-proto"] ?? "http").split(",")[0].trim() === "https" ? "https" : "http";
    return `${proto}://${req.headers.host ?? "localhost"}`;
  };

  /** Answers 401 and returns null unless the request is signed in. */
  async function signedIn(db: pg.Pool, req: http.IncomingMessage, res: http.ServerResponse): Promise<User | null> {
    const user = await optionalUser(db, req, res);
    if (user === null) sendJSON(res, 401, { code: "sign_in_required", message: "Sign in to do that." });
    return user ?? null;
  }

  async function body(req: http.IncomingMessage): Promise<Record<string, unknown>> {
    try {
      const parsed = await readJSON(req);
      return parsed && typeof parsed === "object" ? (parsed as Record<string, unknown>) : {};
    } catch {
      return {};
    }
  }

  async function list(req: http.IncomingMessage, res: http.ServerResponse) {
    const db = await deps.db();
    const me = await signedIn(db, req, res);
    if (!me) return;

    const mine = (await db.query<{ day: string }>("SELECT day FROM daily_cards WHERE user_id = $1", [me.id])).rows[0]?.day ?? null;
    const friends = await db.query<{
      id: string; display_name: string; psychic_id: string | null; avatar: string | null; has_photo: boolean; avatar_photo_version: number; created_at: Date; day: string | null; card_name: string | null;
    }>(
      `SELECT u.id, u.display_name, u.psychic_id, u.avatar, (u.avatar_photo IS NOT NULL) AS has_photo, u.avatar_photo_version,
              f.created_at, d.day, d.card_name
       FROM friendships f
       JOIN users u ON u.id = CASE WHEN f.user_a = $1 THEN f.user_b ELSE f.user_a END
       LEFT JOIN daily_cards d ON d.user_id = u.id
       WHERE f.user_a = $1 OR f.user_b = $1
       ORDER BY lower(u.display_name), u.id`,
      [me.id],
    );
    // Invitations to read together that a friend addressed to this account and nobody has joined yet.
    const incoming = await db.query<{
      code: string; inviter_name: string; inviter_avatar: string | null; theme: string; question: string; psychic_id: string;
      uid: string | null; uavatar: string | null; has_photo: boolean | null; avatar_photo_version: number | null;
    }>(
      `SELECT p.code, p.inviter_name, p.inviter_avatar, p.theme, p.question, p.psychic_id,
              u.id AS uid, u.avatar AS uavatar, (u.avatar_photo IS NOT NULL) AS has_photo, u.avatar_photo_version
       FROM pair_readings p LEFT JOIN users u ON u.id = p.inviter_user
       WHERE p.invited_user = $1 AND p.status = 'waiting' AND p.expires_at > now()
       ORDER BY p.created_at DESC`,
      [me.id],
    );
    const blocked = await db.query<{ id: string; display_name: string }>(
      "SELECT u.id, u.display_name FROM blocks b JOIN users u ON u.id = b.blocked WHERE b.blocker = $1 ORDER BY b.created_at DESC",
      [me.id],
    );

    sendJSON(res, 200, {
      friends: friends.rows.map((f) => {
        // A friend's card of the day shows only once both have turned theirs for the same day.
        const card = mine && f.day === mine && f.card_name ? findCard("tarot", f.card_name) : undefined;
        return {
          id: f.id,
          name: nameOr(f.display_name),
          avatar: f.avatar,
          photo: photoPath(f.id, f.avatar, f.has_photo, f.avatar_photo_version),
          psychicId: f.psychic_id,
          since: f.created_at.toISOString(),
          turnedToday: Boolean(mine && f.day === mine),
          card: card ? { name: card.name, numeral: card.numeral, meaning: card.upright } : null,
        };
      }),
      incoming: incoming.rows.map((p) => ({
        code: p.code, inviterName: p.inviter_name, inviterAvatar: p.inviter_avatar, inviterPhoto: p.inviter_avatar === "photo" && p.uid ? photoPath(p.uid, p.uavatar, Boolean(p.has_photo), p.avatar_photo_version ?? 0) : null,
        theme: p.theme, question: p.question, psychicId: p.psychic_id,
      })),
      blocked: blocked.rows.map((b) => ({ id: b.id, name: nameOr(b.display_name) })),
      turnedToday: mine,
    });
  }

  async function remove(req: http.IncomingMessage, res: http.ServerResponse, other: string) {
    const db = await deps.db();
    const me = await signedIn(db, req, res);
    if (!me) return;
    await db.query("DELETE FROM friendships WHERE user_a = LEAST($1::uuid, $2::uuid) AND user_b = GREATEST($1::uuid, $2::uuid)", [me.id, other]);
    sendJSON(res, 200, { ok: true });
  }

  /** Blocks `other`: ends the friendship and withdraws any invitation still open between the two. */
  async function blockUser(db: pg.Pool, me: string, other: string) {
    await db.query("INSERT INTO blocks (blocker, blocked) VALUES ($1, $2) ON CONFLICT DO NOTHING", [me, other]);
    await db.query("DELETE FROM friendships WHERE user_a = LEAST($1::uuid, $2::uuid) AND user_b = GREATEST($1::uuid, $2::uuid)", [me, other]);
    await db.query(
      `DELETE FROM pair_readings WHERE status = 'waiting'
       AND ((inviter_user = $1 AND invited_user = $2) OR (inviter_user = $2 AND invited_user = $1))`,
      [me, other],
    );
  }

  async function block(req: http.IncomingMessage, res: http.ServerResponse, other: string) {
    const db = await deps.db();
    const me = await signedIn(db, req, res);
    if (!me) return;
    if (other === me.id) return sendJSON(res, 400, { code: "bad_request", message: "You can't block yourself." });
    const exists = await db.query("SELECT 1 FROM users WHERE id = $1", [other]);
    if (!exists.rows.length) return sendJSON(res, 404, { code: "not_found", message: "That person isn't here any more." });
    await blockUser(db, me.id, other);
    sendJSON(res, 200, { ok: true });
  }

  async function unblock(req: http.IncomingMessage, res: http.ServerResponse, other: string) {
    const db = await deps.db();
    const me = await signedIn(db, req, res);
    if (!me) return;
    await db.query("DELETE FROM blocks WHERE blocker = $1 AND blocked = $2", [me.id, other]);
    sendJSON(res, 200, { ok: true });
  }

  /** Stores a report for a person to look at. Nothing happens automatically. */
  async function file(
    db: pg.Pool, req: http.IncomingMessage, res: http.ServerResponse,
    o: { reporter: User | null; device: string; reported: string | null; pairCode: string | null; context: string; reason: unknown },
  ) {
    if (typeof o.reason !== "string" || !REASONS.has(o.reason)) {
      return sendJSON(res, 400, { code: "bad_request", message: `reason must be one of: ${[...REASONS].join(", ")}.` });
    }
    if (!allow(`report:${clientIP(req)}`, REPORTS_PER_DAY)) {
      return sendJSON(res, 429, { code: "daily_limit", message: "That's a lot of reports for one day. Try again tomorrow." });
    }
    const id = crypto.randomUUID();
    await db.query(
      `INSERT INTO reports (id, reporter_user, reporter_device, reported_user, pair_code, reason, context)
       VALUES ($1, $2, $3, $4, $5, $6, $7)`,
      [id, o.reporter?.id ?? null, o.device, o.reported, o.pairCode, o.reason, o.context.slice(0, 1000)],
    );
    console.warn(`Report ${id}: ${o.reason}${o.pairCode ? ` (reading ${o.pairCode})` : ""}. See the reports table.`);
    sendJSON(res, 201, { ok: true });
  }

  async function reportFriend(req: http.IncomingMessage, res: http.ServerResponse, other: string) {
    const device = requireDevice(req, res);
    if (!device) return;
    const db = await deps.db();
    const me = await signedIn(db, req, res);
    if (!me) return;
    const them = (await db.query<{ display_name: string }>("SELECT display_name FROM users WHERE id = $1", [other])).rows[0];
    // Only someone who can actually reach you can be reported: a friend, or someone you read with.
    const shared = await db.query(
      "SELECT 1 FROM pair_readings WHERE (inviter_user = $1 AND friend_user = $2) OR (inviter_user = $2 AND friend_user = $1) LIMIT 1",
      [me.id, other],
    );
    if (!them || other === me.id || !((await areFriends(db, me.id, other)) || shared.rows.length)) {
      return sendJSON(res, 404, { code: "not_found", message: "That person isn't one of your friends." });
    }
    await file(db, req, res, {
      reporter: me, device, reported: other, pairCode: null, context: `name: ${them.display_name}`, reason: (await body(req)).reason,
    });
  }

  interface PairRow {
    code: string; status: string; question: string;
    inviter_device: string; inviter_user: string | null; inviter_name: string;
    friend_device: string | null; friend_user: string | null; friend_name: string | null;
    invited_user: string | null;
  }

  /** The reading with this code and who the other person in it is, from the caller's side. */
  async function otherInPair(db: pg.Pool, code: string, device: string, me: User | null) {
    const row = (await db.query<PairRow>("SELECT * FROM pair_readings WHERE code = $1", [code])).rows[0];
    if (!row) return null;
    const inviter = row.inviter_device === device || (me !== null && row.inviter_user === me.id);
    const friend = row.friend_device === device || (me !== null && row.friend_user === me.id);
    // Someone who only holds the invitation can still report it; they aren't in it yet.
    const guest = !inviter && !friend && row.status === "waiting" && (!row.invited_user || row.invited_user === me?.id);
    if (!inviter && !friend && !guest) return null;
    return inviter
      ? { row, user: row.friend_user, name: row.friend_name ?? "" }
      : { row, user: row.inviter_user, name: row.inviter_name };
  }

  async function reportPair(req: http.IncomingMessage, res: http.ServerResponse, code: string) {
    const device = requireDevice(req, res);
    if (!device) return;
    const db = await deps.db();
    const me = await optionalUser(db, req, res);
    if (me === undefined) return;
    const other = await otherInPair(db, code, device, me);
    if (!other) return sendJSON(res, 404, { code: "not_found", message: "No reading with that code." });
    await file(db, req, res, {
      reporter: me, device, reported: other.user, pairCode: code,
      context: `name: ${other.name}; question: ${other.row.question}`, reason: (await body(req)).reason,
    });
  }

  async function blockPair(req: http.IncomingMessage, res: http.ServerResponse, code: string) {
    const device = requireDevice(req, res);
    if (!device) return;
    const db = await deps.db();
    const me = await signedIn(db, req, res);
    if (!me) return;
    const other = await otherInPair(db, code, device, me);
    if (!other) return sendJSON(res, 404, { code: "not_found", message: "No reading with that code." });
    if (!other.user || other.user === me.id) {
      return sendJSON(res, 409, { code: "no_account", message: "They don't have an account, so there is nobody to block. You can still report this." });
    }
    await blockUser(db, me.id, other.user);
    sendJSON(res, 200, { ok: true });
  }

  async function makeInvite(req: http.IncomingMessage, res: http.ServerResponse) {
    const db = await deps.db();
    const me = await signedIn(db, req, res);
    if (!me) return;
    if (!allow(`friendinvite:${me.id}`, INVITES_PER_DAY)) {
      return sendJSON(res, 429, { code: "daily_limit", message: "That's enough links for one day. Come back tomorrow." });
    }
    let code = "";
    for (let i = 0; i < CODE_LENGTH; i++) code += ALPHABET[crypto.randomInt(ALPHABET.length)];
    await db.query(
      `INSERT INTO friend_invites (code, user_id, expires_at) VALUES ($1, $2, now() + interval '${INVITE_DAYS} days')`,
      [code, me.id],
    );
    sendJSON(res, 201, { code, link: `${linkBase(req)}/f/${code}` });
  }

  const findInvite = async (db: pg.Pool, code: string) =>
    (
      await db.query<{ user_id: string; display_name: string }>(
        `SELECT i.user_id, u.display_name FROM friend_invites i JOIN users u ON u.id = i.user_id
         WHERE i.code = $1 AND i.expires_at > now()`,
        [code],
      )
    ).rows[0];

  function noInvite(req: http.IncomingMessage, res: http.ServerResponse) {
    if (!allow(`friendmiss:${clientIP(req)}`, 30)) {
      return sendJSON(res, 429, { code: "daily_limit", message: "Too many wrong links. Try again tomorrow." });
    }
    sendJSON(res, 404, { code: "not_found", message: "This link is no longer open. Ask your friend for a new one." });
  }

  async function seeInvite(req: http.IncomingMessage, res: http.ServerResponse, code: string) {
    if (!requireDevice(req, res)) return;
    const db = await deps.db();
    const invite = await findInvite(db, code);
    if (!invite) return noInvite(req, res);
    sendJSON(res, 200, { code, inviter: { name: nameOr(invite.display_name) } });
  }

  async function accept(req: http.IncomingMessage, res: http.ServerResponse, code: string) {
    const db = await deps.db();
    const me = await signedIn(db, req, res);
    if (!me) return;
    const invite = await findInvite(db, code);
    if (!invite) return noInvite(req, res);
    if (invite.user_id === me.id) return sendJSON(res, 409, { code: "own_invite", message: "This is your own link. Send it to a friend." });
    // A blocked person gets the same answer as for a link that has closed.
    if (!(await befriend(db, me.id, invite.user_id))) return noInvite(req, res);
    sendJSON(res, 200, { friend: { id: invite.user_id, name: nameOr(invite.display_name) } });
  }

  async function dailyCard(req: http.IncomingMessage, res: http.ServerResponse) {
    const db = await deps.db();
    const me = await signedIn(db, req, res);
    if (!me) return;
    const b = await body(req);
    const card = typeof b.card === "string" ? findCard("tarot", b.card) : undefined;
    // The day is the phone's own calendar day, so it can be a day either side of the server's.
    const day = typeof b.day === "string" && /^\d{4}-\d{2}-\d{2}$/.test(b.day) ? b.day : "";
    const off = day ? Math.abs(Date.parse(`${day}T12:00:00Z`) - Date.now()) : NaN;
    if (!card || !(off < 36 * 60 * 60 * 1000)) {
      return sendJSON(res, 400, { code: "bad_request", message: "A tarot card and today's date are needed." });
    }
    await db.query(
      `INSERT INTO daily_cards (user_id, day, card_name) VALUES ($1, $2, $3)
       ON CONFLICT (user_id) DO UPDATE SET day = EXCLUDED.day, card_name = EXCLUDED.card_name, updated_at = now()`,
      [me.id, day, card.name],
    );
    sendJSON(res, 200, { ok: true });
  }

  async function page(req: http.IncomingMessage, res: http.ServerResponse, code: string | null) {
    let inviter: string | null = null;
    if (code && allow(`friendpage:${clientIP(req)}`, 300)) {
      const invite = await deps.db().then((db) => findInvite(db, code)).catch(() => undefined);
      if (invite) inviter = nameOr(invite.display_name);
    }
    res.writeHead(inviter ? 200 : 404, {
      "content-type": "text/html; charset=utf-8",
      "cache-control": "no-store",
      "content-security-policy": "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'",
      "x-content-type-options": "nosniff",
      "referrer-policy": "no-referrer",
    });
    res.end(friendPage({ code: inviter ? code : null, inviter, appStoreURL: deps.appStoreURL ?? "" }));
  }

  /** Answers the request if it is one of the routes above; returns false if it isn't. */
  async function handle(req: http.IncomingMessage, res: http.ServerResponse, url: URL): Promise<boolean> {
    const method = req.method ?? "";
    const path = url.pathname;
    let m: RegExpMatchArray | null;

    if ((m = path.match(/^\/f\/([^/]{1,32})$/)) && method === "GET") {
      const code = m[1].toUpperCase();
      await page(req, res, CODE.test(code) ? code : null);
    } else if (path === "/v1/friends" && method === "GET") {
      await list(req, res);
    } else if (path === "/v1/friend-invites" && method === "POST") {
      await makeInvite(req, res);
    } else if (path === "/v1/daily-card" && method === "PUT") {
      await dailyCard(req, res);
    } else if ((m = path.match(/^\/v1\/friend-invites\/([^/]{1,32})(\/accept)?$/))) {
      const code = m[1].toUpperCase();
      if (!CODE.test(code)) noInvite(req, res);
      else if (m[2] && method === "POST") await accept(req, res, code);
      else if (!m[2] && method === "GET") await seeInvite(req, res, code);
      else return false;
    } else if ((m = path.match(/^\/v1\/friends\/([^/]{1,40})(\/block|\/report)?$/))) {
      if (!UUID.test(m[1])) sendJSON(res, 404, { code: "not_found", message: "Not found." });
      else if (!m[2] && method === "DELETE") await remove(req, res, m[1]);
      else if (m[2] === "/block" && method === "POST") await block(req, res, m[1]);
      else if (m[2] === "/report" && method === "POST") await reportFriend(req, res, m[1]);
      else return false;
    } else if ((m = path.match(/^\/v1\/blocks\/([^/]{1,40})$/)) && method === "DELETE") {
      if (!UUID.test(m[1])) sendJSON(res, 404, { code: "not_found", message: "Not found." });
      else await unblock(req, res, m[1]);
    } else if ((m = path.match(/^\/v1\/pairs\/([^/]{1,32})\/(report|block)$/)) && method === "POST") {
      const code = m[1].toUpperCase();
      if (!PAIR_CODE.test(code)) sendJSON(res, 404, { code: "not_found", message: "No reading with that code." });
      else if (m[2] === "report") await reportPair(req, res, code);
      else await blockPair(req, res, code);
    } else {
      return false;
    }
    return true;
  }

  return { handle };
}
