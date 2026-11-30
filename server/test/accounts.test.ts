// Accounts, end to end over HTTP against a real Postgres, with Apple played by a key pair made here.
// Needs a database: TEST_DATABASE_URL, or a local one called asfate_test. The tests empty every table.

import assert from "node:assert/strict";
import crypto from "node:crypto";
import http from "node:http";
import type { AddressInfo } from "node:net";
import { after, before, beforeEach, test } from "node:test";
import { accountRoutes } from "../src/accounts.ts";
import { apple } from "../src/apple.ts";
import { openStore } from "../src/db.ts";
import { pairRoutes } from "../src/pairs.ts";

const url = process.env.TEST_DATABASE_URL ?? "postgres://localhost/asfate_test";
const store = openStore(url);
const db = await store.ready().catch(() => null);
const skip = db ? false : `no test database at ${url}`;

const BUNDLE = "com.example.asfate";

// ---- A stand-in for Apple: its signing key, its key list, and its token and revoke endpoints ----
const appleKey = crypto.generateKeyPairSync("rsa", { modulusLength: 2048 });
const strangerKey = crypto.generateKeyPairSync("rsa", { modulusLength: 2048 });
const appKey = crypto.generateKeyPairSync("ec", { namedCurve: "P-256" });
let revoked: string[] = [];
let exchanged: string[] = [];

const fakeApple: typeof fetch = async (input, init) => {
  const target = String(input);
  const form = new URLSearchParams(String(init?.body ?? ""));
  if (target.endsWith("/auth/keys")) {
    return Response.json({ keys: [{ ...appleKey.publicKey.export({ format: "jwk" }), kid: "apple-1", alg: "RS256", use: "sig" }] });
  }
  // Both endpoints must be called with a client secret signed by the app's key.
  const [head, body, signature] = (form.get("client_secret") ?? "").split(".");
  const signed = crypto.verify("sha256", Buffer.from(`${head}.${body}`), { key: appKey.publicKey, dsaEncoding: "ieee-p1363" }, Buffer.from(signature ?? "", "base64url"));
  if (!signed || form.get("client_id") !== BUNDLE) return new Response("{}", { status: 400 });
  if (target.endsWith("/auth/token")) {
    exchanged.push(form.get("code") ?? "");
    return Response.json({ refresh_token: `refresh-for-${form.get("code")}` });
  }
  if (target.endsWith("/auth/revoke")) {
    revoked.push(form.get("token") ?? "");
    return new Response("", { status: 200 });
  }
  return new Response("", { status: 404 });
};

function identityToken(sub: string, nonce: string, change: Record<string, unknown> = {}, key = appleKey.privateKey, kid = "apple-1") {
  const seconds = Math.floor(Date.now() / 1000);
  const head = Buffer.from(JSON.stringify({ alg: "RS256", kid })).toString("base64url");
  const claims = {
    iss: "https://appleid.apple.com", aud: BUNDLE, sub, iat: seconds, exp: seconds + 600,
    nonce: crypto.createHash("sha256").update(nonce).digest("hex"), ...change,
  };
  const body = Buffer.from(JSON.stringify(claims)).toString("base64url");
  const signature = crypto.sign("RSA-SHA256", Buffer.from(`${head}.${body}`), key).toString("base64url");
  return `${head}.${body}.${signature}`;
}

const signIn = apple({
  bundleId: BUNDLE, teamId: "TEAM123456", keyId: "KEY1234567",
  privateKey: appKey.privateKey.export({ format: "pem", type: "pkcs8" }) as string,
  fetch: fakeApple,
});
const accounts = accountRoutes({ db: store.ready, apple: signIn });
const pairs = pairRoutes({
  db: store.ready,
  generate: async (input) => `A reading for ${input.inviter.name} and ${input.friend.name}.`,
  requireAccount: true,
});

const server = http.createServer(async (req, res) => {
  const where = new URL(req.url ?? "/", "http://localhost");
  if (await accounts.handle(req, res, where)) return;
  if (await pairs.handle(req, res, where)) return;
  res.writeHead(404).end();
});
let base = "";

before(() => new Promise<void>((resolve) => server.listen(0, () => {
  base = `http://localhost:${(server.address() as AddressInfo).port}`;
  resolve();
})));
after(async () => {
  server.close();
  await store.close().catch(() => {});
});
beforeEach(async () => {
  revoked = [];
  exchanged = [];
  await db?.query("TRUNCATE pair_readings, users CASCADE");
});

let devices = 0;
const device = () => `acct-device-${Date.now()}-${++devices}`;

/** Something shaped like a small JPEG: the right first bytes, then filler. */
const jpeg = (size = 2000, fill = 7) => Buffer.concat([Buffer.from([0xff, 0xd8, 0xff, 0xe0]), Buffer.alloc(size, fill)]);

async function upload(token: string | undefined, bytes: Buffer) {
  const res = await fetch(`${base}/v1/me/avatar`, {
    method: "PUT",
    headers: { "content-type": "image/jpeg", ...(token ? { authorization: `Bearer ${token}` } : {}) },
    body: new Uint8Array(bytes),
  });
  return { status: res.status, body: (await res.json()) as { code?: string; user?: { avatar: string; photo: string } } };
}

async function call(method: string, path: string, o: { device?: string; token?: string; body?: object } = {}) {
  const res = await fetch(base + path, {
    method,
    headers: {
      "content-type": "application/json",
      ...(o.device ? { "x-device-id": o.device } : {}),
      ...(o.token ? { authorization: `Bearer ${o.token}` } : {}),
    },
    body: o.body ? JSON.stringify(o.body) : undefined,
  });
  const text = await res.text();
  return { status: res.status, body: text.startsWith("{") ? JSON.parse(text) : text };
}

const appleSignIn = (sub: string, onDevice: string, extra: object = {}) =>
  call("POST", "/v1/auth/apple", {
    device: onDevice,
    body: { identityToken: identityToken(sub, "nonce-1"), nonce: "nonce-1", name: "Ana", psychicId: "selene", authorizationCode: `code-${sub}`, ...extra },
  });

test("signing in creates the account once and returns a working session", { skip }, async () => {
  const phone = device();
  const first = await appleSignIn("apple-ana", phone);
  assert.equal(first.status, 201);
  assert.equal(first.body.user.name, "Ana");
  assert.equal(first.body.user.psychicId, "selene");
  assert.deepEqual(exchanged, ["code-apple-ana"]);

  const me = await call("GET", "/v1/me", { token: first.body.token });
  assert.equal(me.status, 200);
  assert.equal(me.body.user.id, first.body.user.id);

  // The token itself is not in the database, only its hash.
  const stored = await db!.query("SELECT token_hash FROM sessions");
  assert.equal(stored.rows.length, 1);
  assert.notEqual(stored.rows[0].token_hash, first.body.token);

  // Signing in again, on another phone and with another name, is the same account with the name it had.
  const again = await appleSignIn("apple-ana", device(), { name: "Someone else", psychicId: "kaz" });
  assert.equal(again.status, 200);
  assert.equal(again.body.user.id, first.body.user.id);
  assert.equal(again.body.user.name, "Ana");
  assert.equal(again.body.user.psychicId, "selene");
  assert.notEqual(again.body.token, first.body.token);

  const renamed = await call("PATCH", "/v1/me", { token: again.body.token, body: { name: " Anastasia ", psychicId: "kaz", avatar: "moon" } });
  assert.deepEqual(renamed.body.user, { id: first.body.user.id, name: "Anastasia", psychicId: "kaz", avatar: "moon", photo: null });
  // Leaving the avatar out keeps it; null or something that isn't an avatar id clears it.
  assert.equal((await call("PATCH", "/v1/me", { token: again.body.token, body: { name: "Ana" } })).body.user.avatar, "moon");
  assert.equal((await call("PATCH", "/v1/me", { token: again.body.token, body: { avatar: "<script>" } })).body.user.avatar, null);
  assert.equal((await call("PATCH", "/v1/me", { token: again.body.token, body: { psychicId: "nobody" } })).status, 400);
});

test("tokens that aren't fresh, genuine and for this app are refused", { skip }, async () => {
  const phone = device();
  const attempt = (identityToken: string, nonce = "nonce-1") =>
    call("POST", "/v1/auth/apple", { device: phone, body: { identityToken, nonce } });
  const old = Math.floor(Date.now() / 1000) - 3600;

  assert.equal((await attempt(identityToken("x", "nonce-1"))).status, 201);
  assert.equal((await attempt(identityToken("x", "nonce-1"), "another-nonce")).status, 401);
  assert.equal((await attempt(identityToken("x", "nonce-1", { aud: "com.someone.else" }))).status, 401);
  assert.equal((await attempt(identityToken("x", "nonce-1", { iss: "https://evil.example" }))).status, 401);
  assert.equal((await attempt(identityToken("x", "nonce-1", { exp: old + 600, iat: old }))).status, 401);
  assert.equal((await attempt(identityToken("x", "nonce-1", { iat: old }))).status, 401);
  assert.equal((await attempt(identityToken("x", "nonce-1", {}, strangerKey.privateKey))).status, 401);
  assert.equal((await attempt(identityToken("x", "nonce-1", {}, strangerKey.privateKey, "unknown-key"))).status, 401);
  // An unsigned token claiming "alg: none".
  const none = `${Buffer.from('{"alg":"none","kid":"apple-1"}').toString("base64url")}.${identityToken("x", "nonce-1").split(".")[1]}.`;
  assert.equal((await attempt(none)).status, 401);
  assert.equal((await attempt("not-a-token")).status, 401);
  assert.equal((await call("POST", "/v1/auth/apple", { device: phone, body: {} })).status, 400);
  assert.equal((await call("POST", "/v1/auth/apple", { body: { identityToken: identityToken("x", "n"), nonce: "n" } })).status, 400);
  assert.equal((await db!.query("SELECT 1 FROM users")).rows.length, 1);
});

test("signing out ends that session only", { skip }, async () => {
  const one = (await appleSignIn("apple-ana", device())).body.token;
  const two = (await appleSignIn("apple-ana", device())).body.token;
  assert.equal((await call("POST", "/v1/auth/signout", { token: one })).status, 200);
  const gone = await call("GET", "/v1/me", { token: one });
  assert.equal(gone.status, 401);
  assert.equal(gone.body.code, "signed_out");
  assert.equal((await call("GET", "/v1/me", { token: two })).status, 200);
  assert.equal((await call("GET", "/v1/me")).body.code, "sign_in_required");
});

test("readings for two need an account, and follow it to another phone", { skip }, async () => {
  const anaPhone = device(), benPhone = device();
  const start = { psychicId: "selene", userName: "Ana", theme: "friendship" };

  const refused = await call("POST", "/v1/pairs", { device: anaPhone, body: start });
  assert.equal(refused.status, 401);
  assert.equal(refused.body.code, "sign_in_required");

  const ana = (await appleSignIn("apple-ana", anaPhone)).body.token;
  const { code } = (await call("POST", "/v1/pairs", { device: anaPhone, token: ana, body: start })).body;
  assert.ok(code);

  // Looking at the invitation needs no account; joining does.
  assert.equal((await call("GET", `/v1/pairs/${code}`, { device: benPhone })).body.role, "guest");
  assert.equal((await call("POST", `/v1/pairs/${code}/join`, { device: benPhone, body: { userName: "Ben" } })).body.code, "sign_in_required");

  // Ana can't join her own reading from a second phone either.
  const anaTablet = device();
  const anaAgain = (await appleSignIn("apple-ana", anaTablet)).body.token;
  assert.equal((await call("POST", `/v1/pairs/${code}/join`, { device: anaTablet, token: anaAgain, body: { userName: "Ana" } })).body.code, "own_invite");

  const ben = (await appleSignIn("apple-ben", benPhone, { name: "Ben" })).body.token;
  assert.equal((await call("POST", `/v1/pairs/${code}/join`, { device: benPhone, token: ben, body: { userName: "Ben" } })).status, 200);

  // On the second phone, signed in, it is still Ana's reading; signed out there, it is nobody's.
  const onTablet = await call("GET", `/v1/pairs/${code}`, { device: anaTablet, token: anaAgain });
  assert.equal(onTablet.body.role, "inviter");
  assert.equal((await call("GET", `/v1/pairs/${code}`, { device: anaTablet })).status, 409);
  // A token that is no longer a session is told so, not treated as signed out.
  assert.equal((await call("GET", `/v1/pairs/${code}`, { device: anaPhone, token: "x".repeat(43) })).body.code, "signed_out");
});

test("a reading started before signing in joins the account", { skip }, async () => {
  const open = pairRoutes({ db: store.ready, generate: async () => "text" });
  const earlier = http.createServer(async (req, res) => {
    await open.handle(req, res, new URL(req.url ?? "/", "http://localhost"));
  });
  await new Promise<void>((resolve) => earlier.listen(0, resolve));
  const phone = device();
  const made = await fetch(`http://localhost:${(earlier.address() as AddressInfo).port}/v1/pairs`, {
    method: "POST",
    headers: { "content-type": "application/json", "x-device-id": phone },
    body: JSON.stringify({ psychicId: "selene", userName: "Ana", theme: "love" }),
  });
  const { code } = (await made.json()) as { code: string };
  earlier.close();

  const signedIn = await appleSignIn("apple-ana", phone);
  const row = (await db!.query("SELECT inviter_user FROM pair_readings WHERE code = $1", [code])).rows[0];
  assert.equal(row.inviter_user, signedIn.body.user.id);
});

test("deleting the account removes everything of theirs and revokes the sign-in", { skip }, async () => {
  const anaPhone = device(), benPhone = device();
  const ana = (await appleSignIn("apple-ana", anaPhone)).body.token;
  const ben = (await appleSignIn("apple-ben", benPhone, { name: "Ben" })).body.token;
  const { code } = (await call("POST", "/v1/pairs", { device: anaPhone, token: ana, body: { psychicId: "selene", userName: "Ana", theme: "love" } })).body;
  await call("POST", `/v1/pairs/${code}/join`, { device: benPhone, token: ben, body: { userName: "Ben" } });
  const bensOwn = (await call("POST", "/v1/pairs", { device: benPhone, token: ben, body: { psychicId: "kaz", userName: "Ben", theme: "love" } })).body.code;

  assert.equal((await call("DELETE", "/v1/account", { device: anaPhone })).status, 401);
  assert.equal((await call("DELETE", "/v1/account", { device: anaPhone, token: ana })).status, 200);

  assert.deepEqual(revoked, ["refresh-for-code-apple-ana"]);
  assert.equal((await call("GET", "/v1/me", { token: ana })).status, 401);
  assert.equal((await db!.query("SELECT 1 FROM users WHERE apple_sub = 'apple-ana'")).rows.length, 0);
  assert.equal((await db!.query("SELECT 1 FROM sessions")).rows.length, 1);
  assert.equal((await db!.query("SELECT 1 FROM user_devices WHERE device_id = $1", [anaPhone])).rows.length, 0);
  // The reading they shared is gone for both; Ben's own invitation and account are untouched.
  assert.equal((await call("GET", `/v1/pairs/${code}`, { device: benPhone, token: ben })).status, 404);
  assert.equal((await call("GET", `/v1/pairs/${bensOwn}`, { device: benPhone, token: ben })).body.role, "inviter");

  // Signing in afterwards is a brand-new account.
  assert.equal((await appleSignIn("apple-ana", anaPhone)).status, 201);
});

test("an uploaded photo becomes the avatar, is served, and goes when it is no longer used", { skip }, async () => {
  const anaPhone = device(), benPhone = device();
  const ana = (await appleSignIn("apple-ana", anaPhone)).body;
  const ben = (await appleSignIn("apple-ben", benPhone, { name: "Ben" })).body;

  assert.equal((await upload(undefined, jpeg())).status, 401);
  assert.equal((await upload(ana.token, Buffer.from("<html>not a photo, but long enough to pass the size check, padded out a little more to be sure of it</html>".repeat(2)))).status, 400);
  assert.equal((await upload(ana.token, jpeg(400_000))).status, 413);
  // Asking for "photo" without one doesn't make it so.
  assert.equal((await call("PATCH", "/v1/me", { token: ana.token, body: { avatar: "photo" } })).body.user.avatar, null);

  const first = await upload(ana.token, jpeg(2000, 1));
  assert.equal(first.status, 200);
  assert.equal(first.body.user!.avatar, "photo");
  assert.equal(first.body.user!.photo, `/v1/avatars/${ana.user.id}?v=1`);
  assert.equal((await call("GET", "/v1/me", { token: ana.token })).body.user.photo, `/v1/avatars/${ana.user.id}?v=1`);

  const served = await fetch(base + first.body.user!.photo);
  assert.equal(served.status, 200);
  assert.equal(served.headers.get("content-type"), "image/jpeg");
  assert.match(served.headers.get("cache-control") ?? "", /immutable/);
  assert.deepEqual(Buffer.from(await served.arrayBuffer()), jpeg(2000, 1));

  // A new photo gets a new address, so cached copies of the old one are never shown for it.
  const second = await upload(ana.token, jpeg(2000, 2));
  assert.equal(second.body.user!.photo, `/v1/avatars/${ana.user.id}?v=2`);
  assert.equal((await fetch(`${base}/v1/avatars/${ana.user.id}?v=1`)).headers.get("cache-control"), "no-cache");

  // It travels with a reading, for both people.
  await upload(ben.token, jpeg(2000, 3));
  const started = (await call("POST", "/v1/pairs", { device: anaPhone, token: ana.token, body: { psychicId: "selene", userName: "Ana", theme: "love", avatar: "photo" } })).body;
  assert.equal(started.inviter.photo, `/v1/avatars/${ana.user.id}?v=2`);
  assert.equal((await call("GET", `/v1/pairs/${started.code}`, { device: benPhone })).body.inviter.photo, started.inviter.photo);
  const joined = (await call("POST", `/v1/pairs/${started.code}/join`, { device: benPhone, token: ben.token, body: { userName: "Ben", avatar: "photo" } })).body;
  assert.equal(joined.friend.photo, `/v1/avatars/${ben.user.id}?v=1`);
  // The reading always points at the current photo: replacing it changes what both people are sent,
  // and removing it leaves them with no photo, not a stale one.
  await upload(ana.token, jpeg(2000, 9));
  assert.equal((await call("GET", `/v1/pairs/${started.code}`, { device: benPhone, token: ben.token })).body.inviter.photo, `/v1/avatars/${ana.user.id}?v=3`);

  // Picking a built-in avatar removes the photo from the server.
  assert.deepEqual((await call("PATCH", "/v1/me", { token: ana.token, body: { avatar: "moon" } })).body.user.photo, null);
  assert.equal((await fetch(`${base}/v1/avatars/${ana.user.id}`)).status, 404);
  const afterRemoval = (await call("GET", `/v1/pairs/${started.code}`, { device: benPhone, token: ben.token })).body;
  assert.deepEqual([afterRemoval.inviter.avatar, afterRemoval.inviter.photo], ["photo", null]);
  assert.equal((await db!.query("SELECT avatar_photo FROM users WHERE id = $1", [ana.user.id])).rows[0].avatar_photo, null);

  // So does removing it outright, and deleting the account.
  assert.equal((await call("DELETE", "/v1/me/avatar", { token: ben.token })).status, 200);
  assert.equal((await call("GET", "/v1/me", { token: ben.token })).body.user.avatar, null);
  assert.equal((await fetch(`${base}/v1/avatars/${ben.user.id}`)).status, 404);
  assert.equal((await fetch(`${base}/v1/avatars/not-an-id`)).status, 404);
});
