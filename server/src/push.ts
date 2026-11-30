// Push notifications: which phones to tell, and telling them.
//
//   PUT    /v1/push-token   { token, environment? }: register this phone's push token (and the account using it, when signed in)
//   DELETE /v1/push-token   forget it
//
// Two things are announced: a reading for two is ready (to the person who started it), and a friend has
// started a reading with you ("Read together").

import http from "node:http";
import type pg from "pg";
import { optionalUser } from "./accounts.ts";
import type { Apns, PushEnvironment, PushPayload } from "./apns.ts";
import { readJSON, requireDevice, sendJSON } from "./util.ts";

export interface PushDeps {
  db: () => Promise<pg.Pool>;
  apns: Apns;
}

/** Who to tell: every phone registered for this account, and this particular phone. */
export interface Recipient {
  user: string | null;
  device: string | null;
}

const TOKEN = /^[0-9a-f]{64,200}$/;

export function pushRoutes(deps: PushDeps) {
  /**
   * Sends one notification to every phone of the recipient. Never throws: a notification is a courtesy,
   * and the app shows the same news the next time it is opened.
   */
  async function notify(to: Recipient, payload: PushPayload): Promise<number> {
    if (!deps.apns.configured || (!to.user && !to.device)) return 0;
    try {
      const db = await deps.db();
      const tokens = await db.query<{ token: string; environment: PushEnvironment }>(
        "SELECT token, environment FROM push_tokens WHERE ($1::uuid IS NOT NULL AND user_id = $1) OR ($2::text IS NOT NULL AND device_id = $2)",
        [to.user, to.device],
      );
      let delivered = 0;
      await Promise.all(tokens.rows.map(async ({ token, environment }) => {
        const result = await deps.apns.send(token, environment, payload);
        if (result.ok) delivered++;
        else if (result.gone) await db.query("DELETE FROM push_tokens WHERE token = $1", [token]);
        else console.error(`Push not delivered (${result.status} ${result.reason}).`);
      }));
      return delivered;
    } catch (err) {
      console.error("Push failed:", err instanceof Error ? err.message : err);
      return 0;
    }
  }

  /** Reads `{ token, environment? }`. Answers 400 and returns null when the token isn't one. */
  async function body(req: http.IncomingMessage, res: http.ServerResponse): Promise<{ token: string; environment: PushEnvironment } | null> {
    let b: Record<string, unknown> = {};
    try {
      b = ((await readJSON(req)) as Record<string, unknown> | null) ?? {};
    } catch {
      // handled below
    }
    if (typeof b.token === "string" && TOKEN.test(b.token.toLowerCase())) {
      return { token: b.token.toLowerCase(), environment: b.environment === "sandbox" ? "sandbox" : "production" };
    }
    sendJSON(res, 400, { code: "bad_request", message: "token must be the device's push token in hex." });
    return null;
  }

  async function register(req: http.IncomingMessage, res: http.ServerResponse) {
    const device = requireDevice(req, res);
    if (!device) return;
    const db = await deps.db();
    const user = await optionalUser(db, req, res);
    if (user === undefined) return;
    const sent = await body(req, res);
    if (!sent) return;
    // A token belongs to one install: registering it again moves it to whoever is using the phone now,
    // so signing out stops that account's notifications arriving here.
    await db.query(
      `INSERT INTO push_tokens (token, device_id, user_id, environment) VALUES ($1, $2, $3, $4)
       ON CONFLICT (token) DO UPDATE SET device_id = EXCLUDED.device_id, user_id = EXCLUDED.user_id,
         environment = EXCLUDED.environment, updated_at = now()`,
      [sent.token, device, user?.id ?? null, sent.environment],
    );
    sendJSON(res, 200, { ok: true });
  }

  async function forget(req: http.IncomingMessage, res: http.ServerResponse) {
    const device = requireDevice(req, res);
    if (!device) return;
    const sent = await body(req, res);
    if (!sent) return;
    const db = await deps.db();
    // Only the phone that registered a token can remove it.
    await db.query("DELETE FROM push_tokens WHERE token = $1 AND device_id = $2", [sent.token, device]);
    sendJSON(res, 200, { ok: true });
  }

  /** Answers the request if it is one of the routes above; returns false if it isn't. */
  async function handle(req: http.IncomingMessage, res: http.ServerResponse, url: URL): Promise<boolean> {
    if (url.pathname !== "/v1/push-token") return false;
    if (req.method === "PUT") await register(req, res);
    else if (req.method === "DELETE") await forget(req, res);
    else return false;
    return true;
  }

  return { handle, notify };
}
