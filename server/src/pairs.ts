// Readings for two: one person starts a reading and draws a card, a friend joins with a code and draws
// theirs, and the psychic reads the pair. The reading is written once and stored, so both see the same text.
//
//   POST /v1/pairs              start one             → the pair, with the invite code and link
//   POST /v1/pairs/:code/join   join as the friend    → the pair
//   GET  /v1/pairs/:code        where it stands       → the pair (a short preview for someone yet to join)
//   DELETE /v1/pairs/:code      withdraw an invitation nobody has joined (only the person who made it)
//   GET  /r/:code               the page an invite link opens in a browser

import crypto from "node:crypto";
import http from "node:http";
import type pg from "pg";
import { type DeckId, type DrawnCard, deal, findCard, isDeck, publicCard } from "./cards.ts";
import { type User, optionalUser } from "./accounts.ts";
import { areFriends, befriend, isBlocked } from "./friends.ts";
import { invitePage } from "./invite.ts";
import { type PairTheme, getPsychic } from "./psychics.ts";
import { allow, cleanAvatar, clientIP, photoPath, readJSON, requireDevice, sendJSON } from "./util.ts";

/** What the psychic needs to write the reading. */
export interface PairInput {
  psychicId: string;
  deck: DeckId;
  theme: PairTheme;
  question: string;
  inviter: { name: string; card: DrawnCard };
  friend: { name: string; card: DrawnCard };
}

export interface PairDeps {
  db: () => Promise<pg.Pool>;
  /** Writes the reading. Throws if it can't; the reading is then retried when a participant next asks. */
  generate: (input: PairInput) => Promise<string>;
  /** Where invite links point, e.g. https://example.com. Empty: use the host the request came to. */
  publicURL?: string;
  /** Shown on the invite page for people who don't have the app. */
  appStoreURL?: string;
  /** Sends a push notification to someone's phones. Optional; must not throw. */
  notify?: (to: { user: string | null; device: string | null }, message: { title: string; body: string; data: Record<string, string> }) => Promise<unknown>;
  /** Starting or joining a reading for two needs a signed-in account. Reading one you are part of never does. */
  requireAccount?: boolean;
  /** Seconds before the first retry of a failed reading (doubling after that). Tests set 0. */
  retryBaseSeconds?: number;
}

// No I, L, O, 0 or 1: codes get read aloud and typed by hand.
const ALPHABET = "ABCDEFGHJKMNPQRSTUVWXYZ23456789";
const CODE_LENGTH = 6;
const CODE = new RegExp(`^[${ALPHABET}]{${CODE_LENGTH}}$`);

const THEMES = new Set<PairTheme>(["friendship", "love", "question"]);
const MAX_NAME = 40;
const MAX_QUESTION = 300;
const INVITE_DAYS = 7;
/** Pair readings one device may start per rolling 24 hours. */
const STARTS_PER_DAY = 10;
/** Wrong codes one IP may try per rolling 24 hours, so codes can't be guessed. */
const MISSES_PER_DAY = 30;
/** Tries at writing one reading before it stays failed. With the waits between them, that is about 40 minutes. */
const MAX_ATTEMPTS = 8;
/** A failed try is repeated after this many seconds, doubling each time, so a short outage doesn't use them all up. */
const RETRY_BASE_SECONDS = 10;
/** A reading still being written after this long is taken to be lost (the server restarted) and written again. */
const STALE = "3 minutes";

interface StoredCard {
  name: string;
  reversed: boolean;
}

interface Row {
  id: string;
  code: string;
  psychic_id: string;
  deck: string;
  theme: PairTheme;
  question: string;
  inviter_device: string;
  inviter_user: string | null;
  inviter_name: string;
  inviter_avatar: string | null;
  /** Not stored: where their photo is served now, filled in by `withPhotos` when the reading is sent out. */
  inviter_photo?: string | null;
  inviter_card: StoredCard;
  friend_device: string | null;
  friend_user: string | null;
  friend_name: string | null;
  friend_avatar: string | null;
  friend_photo?: string | null;
  friend_card: StoredCard | null;
  /** Set when the reading was started with "Read together": the only account that may join. */
  invited_user: string | null;
  invited_name: string | null;
  status: "waiting" | "reading" | "done" | "failed";
  reading_text: string | null;
  attempts: number;
  created_at: Date;
  expires_at: Date;
}

function newCode(): string {
  let code = "";
  for (let i = 0; i < CODE_LENGTH; i++) code += ALPHABET[crypto.randomInt(ALPHABET.length)];
  return code;
}

/** A first name as typed: one line, no control characters, at most 40 characters. */
function cleanName(value: unknown): string {
  if (typeof value !== "string") return "";
  return value.replace(/[\p{Cc}\p{Cf}]/gu, " ").replace(/\s+/g, " ").trim().slice(0, MAX_NAME);
}

const stored = (d: DrawnCard): StoredCard => ({ name: d.card.name, reversed: d.reversed });

function drawn(deck: DeckId, c: StoredCard): DrawnCard {
  const card = findCard(deck, c.name);
  if (!card) throw new Error(`Stored card "${c.name}" is not in the ${deck} deck.`);
  return { card, reversed: c.reversed };
}

const deckOf = (row: Row): DeckId => (isDeck(row.deck) ? row.deck : "tarot");
const expired = (row: Row) => row.status === "waiting" && row.expires_at.getTime() <= Date.now();

export function pairRoutes(deps: PairDeps) {
  const linkBase = (req: http.IncomingMessage) => {
    if (deps.publicURL) return deps.publicURL.replace(/\/+$/, "");
    const proto = String(req.headers["x-forwarded-proto"] ?? "http").split(",")[0].trim() === "https" ? "https" : "http";
    return `${proto}://${req.headers.host ?? "localhost"}`;
  };

  /** What a participant sees. */
  const full = (row: Row, role: "inviter" | "friend", req: http.IncomingMessage) => {
    const deck = deckOf(row);
    // A failed attempt is tried again when either of them next asks, so the app keeps waiting
    // until the attempts run out.
    const status = row.status === "failed" && row.attempts < MAX_ATTEMPTS ? "reading" : row.status;
    return {
      id: row.id,
      code: row.code,
      link: `${linkBase(req)}/r/${row.code}`,
      role,
      status,
      psychicId: row.psychic_id,
      deck,
      theme: row.theme,
      question: row.question,
      inviter: { name: row.inviter_name, avatar: row.inviter_avatar, photo: row.inviter_photo ?? null, card: publicCard(drawn(deck, row.inviter_card), row.inviter_name) },
      friend: row.friend_card
        ? { name: row.friend_name ?? "", avatar: row.friend_avatar, photo: row.friend_photo ?? null, card: publicCard(drawn(deck, row.friend_card), row.friend_name ?? "") }
        : null,
      // Who it is waiting for, when it was addressed to a friend rather than shared as a link.
      invited: row.invited_name,
      reading: row.reading_text,
      createdAt: row.created_at.toISOString(),
      expiresAt: row.expires_at.toISOString(),
    };
  };

  /** What someone holding the code sees before they join: enough to decide, no cards. */
  const preview = (row: Row) => ({
    code: row.code,
    role: "guest",
    status: row.status,
    psychicId: row.psychic_id,
    theme: row.theme,
    question: row.question,
    inviter: { name: row.inviter_name, avatar: row.inviter_avatar, photo: row.inviter_photo ?? null },
    expiresAt: row.expires_at.toISOString(),
  });

  /** Which of the two the caller is: by account when signed in, and by phone either way. */
  const roleOf = (row: Row, device: string, user: User | null): "inviter" | "friend" | null =>
    row.inviter_device === device || (user !== null && row.inviter_user === user.id) ? "inviter"
    : row.friend_device === device || (user !== null && row.friend_user === user.id) ? "friend"
    : null;

  /** Answers 401 and returns undefined when an account is needed and the caller has none. */
  async function caller(db: pg.Pool, req: http.IncomingMessage, res: http.ServerResponse, needAccount: boolean): Promise<User | null | undefined> {
    const user = await optionalUser(db, req, res);
    if (user === null && needAccount && deps.requireAccount) {
      sendJSON(res, 401, { code: "sign_in_required", message: "Sign in to read with a friend." });
      return undefined;
    }
    return user;
  }

  /** How someone appears in a reading: the avatar they sent. Only an account with an uploaded photo can appear as one. */
  const look = (avatar: unknown, user: User | null): string | null => {
    const id = cleanAvatar(avatar);
    return id === "photo" && !user?.photo ? null : id;
  };

  /**
   * Fills in where each person's photo is served. It is looked up every time and never stored with
   * the reading, so a changed or removed photo shows the same everywhere at once.
   */
  async function withPhotos(db: pg.Pool, row: Row): Promise<Row> {
    const inviter = row.inviter_avatar === "photo" ? row.inviter_user : null;
    const friend = row.friend_avatar === "photo" ? row.friend_user : null;
    row.inviter_photo = null;
    row.friend_photo = null;
    const ids = [inviter, friend].filter((id): id is string => id !== null);
    if (!ids.length) return row;
    const found = await db.query<{ id: string; avatar: string | null; has_photo: boolean; avatar_photo_version: number }>(
      "SELECT id, avatar, (avatar_photo IS NOT NULL) AS has_photo, avatar_photo_version FROM users WHERE id = ANY($1::uuid[])",
      [ids],
    );
    const path = (id: string | null) => {
      const u = found.rows.find((r) => r.id === id);
      return u ? photoPath(u.id, u.avatar, u.has_photo, u.avatar_photo_version) : null;
    };
    row.inviter_photo = path(inviter);
    row.friend_photo = path(friend);
    return row;
  }

  const find = async (db: pg.Pool, code: string): Promise<Row | undefined> =>
    (await db.query<Row>("SELECT * FROM pair_readings WHERE code = $1", [code])).rows[0];

  /** Writes the reading for a pair whose row is already marked as being read, and stores it. */
  async function write(db: pg.Pool, row: Row) {
    try {
      if (!row.friend_card || !row.friend_name) throw new Error("no second card");
      const deck = deckOf(row);
      const text = (
        await deps.generate({
          psychicId: row.psychic_id,
          deck,
          theme: row.theme,
          question: row.question,
          inviter: { name: row.inviter_name, card: drawn(deck, row.inviter_card) },
          friend: { name: row.friend_name, card: drawn(deck, row.friend_card) },
        })
      ).trim();
      if (!text) throw new Error("empty reading");
      // Only the first text to arrive is kept, so two attempts can never leave the friends with different readings.
      await db.query(
        "UPDATE pair_readings SET status = 'done', reading_text = $2, completed_at = now() WHERE id = $1 AND reading_text IS NULL",
        [row.id, text],
      );
      // Tell the person who started it: they drew their card some time ago and aren't watching.
      void deps.notify?.(
        { user: row.inviter_user, device: row.inviter_device },
        {
          title: `${row.friend_name} drew their card`,
          body: `Your reading for two is ready, ${row.inviter_name}.`,
          data: { action: "pair", code: row.code },
        },
      );
      // Two people with accounts who finish a reading together become friends.
      if (row.inviter_user && row.friend_user) await befriend(db, row.inviter_user, row.friend_user).catch(() => false);
    } catch (err) {
      console.error(`Pair reading ${row.code} failed:`, err instanceof Error ? err.message : err);
      await db
        .query("UPDATE pair_readings SET status = 'failed' WHERE id = $1 AND status = 'reading' AND reading_text IS NULL", [row.id])
        .catch(() => {});
    }
  }

  /** Starts another attempt if the last one failed or was lost. At most one caller wins the claim. */
  async function retryIfNeeded(db: pg.Pool, row: Row): Promise<Row> {
    if (row.reading_text !== null || (row.status !== "failed" && row.status !== "reading")) return row;
    const claimed = (
      await db.query<Row>(
        `UPDATE pair_readings SET status = 'reading', reading_started_at = now(), attempts = attempts + 1
         WHERE id = $1 AND reading_text IS NULL AND attempts < $2
           AND ((status = 'failed' AND reading_started_at <= now() - make_interval(secs => $3 * power(2, attempts - 1)))
             OR (status = 'reading' AND reading_started_at < now() - interval '${STALE}'))
         RETURNING *`,
        [row.id, MAX_ATTEMPTS, deps.retryBaseSeconds ?? RETRY_BASE_SECONDS],
      )
    ).rows[0];
    if (!claimed) return row;
    void write(db, claimed);
    return claimed;
  }

  async function start(req: http.IncomingMessage, res: http.ServerResponse) {
    const device = requireDevice(req, res);
    if (!device) return;

    let body: Record<string, unknown>;
    try {
      const parsed = await readJSON(req);
      if (!parsed || typeof parsed !== "object") throw new Error("not an object");
      body = parsed as Record<string, unknown>;
    } catch {
      return sendJSON(res, 400, { code: "bad_request", message: "Body must be a JSON object under 200 KB." });
    }

    const persona = typeof body.psychicId === "string" ? getPsychic(body.psychicId) : undefined;
    if (!persona) return sendJSON(res, 400, { code: "bad_request", message: "Unknown psychic." });
    const name = cleanName(body.userName);
    if (!name) return sendJSON(res, 400, { code: "bad_request", message: "Your first name is needed for a reading for two." });
    const theme = body.theme as PairTheme;
    if (!THEMES.has(theme)) return sendJSON(res, 400, { code: "bad_request", message: "theme must be friendship, love or question." });
    const question = typeof body.question === "string" ? body.question.replace(/\s+/g, " ").trim().slice(0, MAX_QUESTION) : "";
    if (theme === "question" && !question) return sendJSON(res, 400, { code: "bad_request", message: "Write the question you share." });

    if (!allow(`pair:${device}`, STARTS_PER_DAY)) {
      return sendJSON(res, 429, { code: "daily_limit", message: "That's enough invitations for one day. Come back tomorrow." });
    }

    const db = await deps.db();
    const user = await caller(db, req, res, true);
    if (user === undefined) return;
    // "Read together": addressed to one friend, who finds it in the app, so no link is needed.
    let invited: { id: string; name: string } | null = null;
    if (body.friendId !== undefined && body.friendId !== null) {
      const friend = typeof body.friendId === "string" && /^[0-9a-f-]{36}$/.test(body.friendId)
        ? (await db.query<{ id: string; display_name: string }>("SELECT id, display_name FROM users WHERE id = $1", [body.friendId])).rows[0]
        : undefined;
      if (!user || !friend || !(await areFriends(db, user.id, friend.id))) {
        return sendJSON(res, 403, { code: "not_friends", message: "You can only read together with a friend." });
      }
      invited = { id: friend.id, name: friend.display_name || "your friend" };
    }
    const deck = persona.deck ?? "tarot";
    const card = stored(deal(deck, 1)[0]);
    const values = [body.psychicId, deck, theme, question, device, name, JSON.stringify(card), user?.id ?? null, invited?.id ?? null, invited?.name ?? null, look(body.avatar, user)];
    // A new code can collide with an existing one; try again with another.
    for (let tries = 0; tries < 5; tries++) {
      const inserted = await db.query<Row>(
        `INSERT INTO pair_readings (id, code, psychic_id, deck, theme, question, inviter_device, inviter_name, inviter_card, inviter_user, invited_user, invited_name, inviter_avatar, expires_at)
         VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13, now() + interval '${INVITE_DAYS} days')
         ON CONFLICT (code) DO NOTHING RETURNING *`,
        [crypto.randomUUID(), newCode(), ...values],
      );
      if (inserted.rows[0]) {
        // "Read together": there is no link to send, so the friend hears about it from a notification.
        if (invited) {
          void deps.notify?.(
            { user: invited.id, device: null },
            {
              title: `${name} drew a card and saved one for you`,
              body: question || "Draw yours and the psychic reads the two together.",
              data: { action: "pair", code: inserted.rows[0].code },
            },
          );
        }
        return sendJSON(res, 201, full(await withPhotos(db, inserted.rows[0]), "inviter", req));
      }
    }
    throw new Error("Could not find a free invite code.");
  }

  async function join(req: http.IncomingMessage, res: http.ServerResponse, code: string) {
    const device = requireDevice(req, res);
    if (!device) return;

    let name = "";
    let avatar: unknown = null;
    try {
      const parsed = await readJSON(req);
      if (parsed && typeof parsed === "object") {
        name = cleanName((parsed as Record<string, unknown>).userName);
        avatar = (parsed as Record<string, unknown>).avatar;
      }
    } catch {
      return sendJSON(res, 400, { code: "bad_request", message: "Body must be valid JSON under 200 KB." });
    }
    if (!name) return sendJSON(res, 400, { code: "bad_request", message: "Your first name is needed for a reading for two." });

    const db = await deps.db();
    const row = await find(db, code);
    if (!row) return missing(req, res);
    // Someone already in the reading gets it back without needing to sign in again.
    const known = await optionalUser(db, req, res);
    if (known === undefined) return;
    const role = roleOf(row, device, known);
    if (role === "friend") return sendJSON(res, 200, full(await withPhotos(db, await retryIfNeeded(db, row)), "friend", req));
    if (role === "inviter") {
      return sendJSON(res, 409, { code: "own_invite", message: "This is your own invitation. Send it to a friend." });
    }
    if (expired(row)) return sendJSON(res, 410, { code: "expired", message: "This invitation has expired. Ask your friend for a new one." });
    if (row.status !== "waiting") return sendJSON(res, 409, { code: "taken", message: "Someone has already joined this reading." });

    const user = await caller(db, req, res, true);
    if (user === undefined) return;

    // An invitation addressed to one friend is closed to everyone else, and so is one from someone
    // who has blocked the caller (or been blocked by them). Both look like an invitation already taken.
    if ((row.invited_user && row.invited_user !== user?.id) || (user && row.inviter_user && (await isBlocked(db, user.id, row.inviter_user)))) {
      return sendJSON(res, 409, { code: "taken", message: "This invitation isn't open to you." });
    }

    // The friend draws from what is left of the deck: never the card the inviter holds.
    const deck = deckOf(row);
    const card = deal(deck, 2).find((d) => d.card.name !== row.inviter_card.name)!;
    const claimed = (
      await db.query<Row>(
        `UPDATE pair_readings
         SET friend_device = $2, friend_name = $3, friend_card = $4, friend_user = $5, friend_avatar = $6, status = 'reading',
             joined_at = now(), reading_started_at = now(), attempts = 1
         WHERE id = $1 AND status = 'waiting' AND friend_device IS NULL AND expires_at > now()
         RETURNING *`,
        [row.id, device, name, JSON.stringify(stored(card)), user?.id ?? null, look(avatar, user)],
      )
    ).rows[0];
    // Two people joined at the same moment and the other one got there first.
    if (!claimed) return sendJSON(res, 409, { code: "taken", message: "Someone has already joined this reading." });

    void write(db, claimed);
    sendJSON(res, 200, full(await withPhotos(db, claimed), "friend", req));
  }

  async function state(req: http.IncomingMessage, res: http.ServerResponse, code: string) {
    const device = requireDevice(req, res);
    if (!device) return;
    const db = await deps.db();
    const row = await find(db, code);
    if (!row) return missing(req, res);

    const user = await optionalUser(db, req, res);
    if (user === undefined) return;
    const role = roleOf(row, device, user);
    if (role) {
      if (expired(row)) return sendJSON(res, 200, { ...full(await withPhotos(db, row), role, req), status: "expired" });
      return sendJSON(res, 200, full(await withPhotos(db, await retryIfNeeded(db, row)), role, req));
    }
    if (expired(row)) return sendJSON(res, 410, { code: "expired", message: "This invitation has expired. Ask your friend for a new one." });
    if (row.status !== "waiting") return sendJSON(res, 409, { code: "taken", message: "Someone has already joined this reading." });
    if (row.invited_user && row.invited_user !== user?.id) {
      return sendJSON(res, 409, { code: "taken", message: "This invitation isn't open to you." });
    }
    sendJSON(res, 200, preview(await withPhotos(db, row)));
  }

  /** Withdraws an invitation nobody has joined yet. A reading two people share can't be deleted by one of them. */
  async function withdraw(req: http.IncomingMessage, res: http.ServerResponse, code: string) {
    const device = requireDevice(req, res);
    if (!device) return;
    const db = await deps.db();
    const row = await find(db, code);
    if (!row) return missing(req, res);
    const user = await optionalUser(db, req, res);
    if (user === undefined) return;
    if (roleOf(row, device, user) !== "inviter") return missing(req, res);
    const gone = await db.query("DELETE FROM pair_readings WHERE id = $1 AND status = 'waiting' AND friend_device IS NULL", [row.id]);
    if (!gone.rowCount) {
      return sendJSON(res, 409, { code: "joined", message: "Someone has already joined this reading, so it can't be withdrawn." });
    }
    sendJSON(res, 200, { ok: true });
  }

  function missing(req: http.IncomingMessage, res: http.ServerResponse) {
    if (!allow(`pairmiss:${clientIP(req)}`, MISSES_PER_DAY)) {
      return sendJSON(res, 429, { code: "daily_limit", message: "Too many wrong codes. Try again tomorrow." });
    }
    sendJSON(res, 404, { code: "not_found", message: "No reading with that code. Check it and try again." });
  }

  async function page(req: http.IncomingMessage, res: http.ServerResponse, code: string | null) {
    let inviter: string | null = null;
    if (code && allow(`pairpage:${clientIP(req)}`, 300)) {
      const row = await deps.db().then((db) => find(db, code)).catch(() => undefined);
      if (row && row.status === "waiting" && !expired(row)) inviter = row.inviter_name;
    }
    const html = invitePage({ code: inviter ? code : null, inviter, appStoreURL: deps.appStoreURL ?? "" });
    res.writeHead(inviter ? 200 : 404, {
      "content-type": "text/html; charset=utf-8",
      "cache-control": "no-store",
      "content-security-policy": "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'",
      "x-content-type-options": "nosniff",
      "referrer-policy": "no-referrer",
    });
    res.end(html);
  }

  /** Removes invitations nobody joined, a day after they expire. */
  async function prune() {
    try {
      const db = await deps.db();
      await db.query("DELETE FROM pair_readings WHERE status = 'waiting' AND expires_at < now() - interval '1 day'");
    } catch (err) {
      console.error("Could not prune expired invitations:", err instanceof Error ? err.message : err);
    }
  }

  /** Answers the request if it is one of the routes above; returns false if it isn't. */
  async function handle(req: http.IncomingMessage, res: http.ServerResponse, url: URL): Promise<boolean> {
    const pageMatch = url.pathname.match(/^\/r\/([^/]{1,32})$/);
    if (req.method === "GET" && pageMatch) {
      const code = pageMatch[1].toUpperCase();
      await page(req, res, CODE.test(code) ? code : null);
      return true;
    }
    if (url.pathname === "/v1/pairs") {
      if (req.method !== "POST") return false;
      await start(req, res);
      return true;
    }
    const match = url.pathname.match(/^\/v1\/pairs\/([^/]{1,32})(\/join)?$/);
    if (!match) return false;
    const code = match[1].toUpperCase();
    if (!CODE.test(code)) {
      missing(req, res);
      return true;
    }
    if (req.method === "POST" && match[2]) await join(req, res, code);
    else if (req.method === "GET" && !match[2]) await state(req, res, code);
    else if (req.method === "DELETE" && !match[2]) await withdraw(req, res, code);
    else return false;
    return true;
  }

  return { handle, prune };
}
