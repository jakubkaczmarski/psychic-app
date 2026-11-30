// Request helpers shared by every endpoint.

import http from "node:http";

// Optional shared token the app sends in `x-moonlit-key`. It deters casual misuse
// but is not real authentication: anyone can extract it from the app.
const APP_KEY = process.env.MOONLIT_APP_KEY ?? "";

const DAY_MS = 24 * 60 * 60 * 1000;

// ---- In-memory rate limiting (resets on restart; fine for a single instance) ----
const hits = new Map<string, number[]>();

/** Counts one use of `key` and says whether it is still within `limit` uses per rolling 24 hours. */
export function allow(key: string, limit: number): boolean {
  const now = Date.now();
  const recent = (hits.get(key) ?? []).filter((t) => now - t < DAY_MS);
  if (recent.length >= limit) {
    hits.set(key, recent);
    return false;
  }
  recent.push(now);
  hits.set(key, recent);
  return true;
}

setInterval(() => {
  const now = Date.now();
  for (const [key, times] of hits) {
    const recent = times.filter((t) => now - t < DAY_MS);
    if (recent.length) hits.set(key, recent);
    else hits.delete(key);
  }
}, 60 * 60 * 1000).unref();

export async function readJSON(req: http.IncomingMessage): Promise<unknown> {
  let size = 0;
  const chunks: Buffer[] = [];
  for await (const chunk of req) {
    size += (chunk as Buffer).length;
    if (size > 200_000) throw new Error("too_large");
    chunks.push(chunk as Buffer);
  }
  return JSON.parse(Buffer.concat(chunks).toString("utf8"));
}

export function sendJSON(res: http.ServerResponse, status: number, body: object) {
  res.writeHead(status, { "content-type": "application/json" });
  res.end(JSON.stringify(body));
}

export function clientIP(req: http.IncomingMessage): string {
  const forwarded = req.headers["x-forwarded-for"];
  const first = (Array.isArray(forwarded) ? forwarded[0] : forwarded)?.split(",")[0]?.trim();
  return first || req.socket.remoteAddress || "unknown";
}

/**
 * Checks the app key and reads the device id every app request carries.
 * Answers the request itself and returns null when either is missing.
 */
export function requireDevice(req: http.IncomingMessage, res: http.ServerResponse): string | null {
  if (APP_KEY && req.headers["x-moonlit-key"] !== APP_KEY) {
    sendJSON(res, 401, { code: "unauthorized", message: "Missing or wrong app key." });
    return null;
  }
  const deviceID = String(req.headers["x-device-id"] ?? "").slice(0, 64);
  if (!deviceID) {
    sendJSON(res, 400, { code: "bad_request", message: "Missing x-device-id header." });
    return null;
  }
  return deviceID;
}

/** The id of one of the app's built-in avatars, or null. The server doesn't know the set, only the shape of an id. */
export function cleanAvatar(value: unknown): string | null {
  return typeof value === "string" && /^[a-z0-9-]{1,24}$/.test(value) ? value : null;
}

/**
 * Reads a request body as bytes, refusing anything over `limit`. An oversized body is read to the end
 * and thrown away (up to ten times the limit), so the client gets an answer instead of a dropped connection.
 */
export async function readBytes(req: http.IncomingMessage, limit: number): Promise<Buffer> {
  let size = 0;
  const chunks: Buffer[] = [];
  for await (const chunk of req) {
    size += (chunk as Buffer).length;
    if (size > limit * 10) break;
    if (size <= limit) chunks.push(chunk as Buffer);
  }
  if (size > limit) throw new Error("too_large");
  return Buffer.concat(chunks);
}

/** Where the app fetches someone's uploaded avatar photo, or null when they aren't using one. */
export function photoPath(userID: string, avatar: string | null, hasPhoto: boolean, version: number): string | null {
  return avatar === "photo" && hasPhoto ? `/v1/avatars/${userID}?v=${version}` : null;
}
