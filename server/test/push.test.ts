// Push notifications: who gets told what, against a real Postgres, with Apple's push service replaced
// by a recorder. Needs a database: TEST_DATABASE_URL, or a local one called asfate_test. Empties every table.

import assert from "node:assert/strict";
import crypto from "node:crypto";
import http from "node:http";
import type { AddressInfo } from "node:net";
import { after, before, beforeEach, test } from "node:test";
import { type Apns, type PushPayload, apnsBody, providerToken } from "../src/apns.ts";
import { openStore } from "../src/db.ts";
import { friendRoutes } from "../src/friends.ts";
import { pairRoutes } from "../src/pairs.ts";
import { pushRoutes } from "../src/push.ts";

const url = process.env.TEST_DATABASE_URL ?? "postgres://localhost/asfate_test";
const store = openStore(url);
const db = await store.ready().catch(() => null);
const skip = db ? false : `no test database at ${url}`;

let sent: { token: string; environment: string; payload: PushPayload }[] = [];
let dead = new Set<string>();
const recorder: Apns = {
  configured: true,
  async send(token, environment, payload) {
    if (dead.has(token)) return { ok: false, gone: true, status: 410, reason: "Unregistered" };
    sent.push({ token, environment, payload });
    return { ok: true, gone: false, status: 200, reason: "" };
  },
  close() {},
};

const push = pushRoutes({ db: store.ready, apns: recorder });
const friends = friendRoutes({ db: store.ready });
const pairs = pairRoutes({
  db: store.ready,
  generate: async (input) => `A reading for ${input.inviter.name} and ${input.friend.name}.`,
  notify: push.notify,
});

const server = http.createServer(async (req, res) => {
  const where = new URL(req.url ?? "/", "http://localhost");
  if (await push.handle(req, res, where)) return;
  if (await friends.handle(req, res, where)) return;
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
  sent = [];
  dead = new Set();
  await db?.query("TRUNCATE pair_readings, reports, push_tokens, users CASCADE");
});

interface Person { id: string; name: string; token: string; device: string }
let made = 0;
const pushToken = () => crypto.randomBytes(32).toString("hex");
const phone = () => `push-device-${Date.now()}-${++made}`;

async function person(name: string): Promise<Person> {
  const id = crypto.randomUUID();
  const token = crypto.randomBytes(32).toString("base64url");
  await db!.query("INSERT INTO users (id, apple_sub, display_name) VALUES ($1, $2, $3)", [id, `sub-${id}`, name]);
  await db!.query("INSERT INTO sessions (token_hash, user_id) VALUES ($1, $2)", [crypto.createHash("sha256").update(token).digest("hex"), id]);
  return { id, name, token, device: phone() };
}

async function call(method: string, path: string, o: { device: string; session?: string; body?: object }) {
  const res = await fetch(base + path, {
    method,
    headers: { "content-type": "application/json", "x-device-id": o.device, ...(o.session ? { authorization: `Bearer ${o.session}` } : {}) },
    body: o.body ? JSON.stringify(o.body) : undefined,
  });
  const text = await res.text();
  return { status: res.status, body: text.startsWith("{") ? JSON.parse(text) : text };
}

/** Polls until the reading is done, then gives the notification a moment to go out. */
async function finished(code: string, device: string) {
  for (let i = 0; i < 100; i++) {
    if ((await call("GET", `/v1/pairs/${code}`, { device })).body.status === "done") {
      await new Promise((r) => setTimeout(r, 40));
      return;
    }
    await new Promise((r) => setTimeout(r, 20));
  }
  throw new Error("the reading never finished");
}

test("the person who started a reading is told when it is ready", { skip }, async () => {
  const ana = phone(), ben = phone();
  const anaPush = pushToken(), benPush = pushToken();
  assert.equal((await call("PUT", "/v1/push-token", { device: ana, body: { token: anaPush.toUpperCase(), environment: "sandbox" } })).status, 200);
  assert.equal((await call("PUT", "/v1/push-token", { device: ben, body: { token: benPush } })).status, 200);

  const { code } = (await call("POST", "/v1/pairs", { device: ana, body: { psychicId: "selene", userName: "Ana", theme: "love" } })).body;
  assert.equal(sent.length, 0);
  await call("POST", `/v1/pairs/${code}/join`, { device: ben, body: { userName: "Ben" } });
  await finished(code, ana);

  // Only Ana: Ben is looking at the app, having just drawn.
  assert.equal(sent.length, 1);
  assert.equal(sent[0].token, anaPush);
  assert.equal(sent[0].environment, "sandbox");
  assert.deepEqual(sent[0].payload, {
    title: "Ben drew their card",
    body: "Your reading for two is ready, Ana.",
    data: { action: "pair", code },
  });
});

test("a notification reaches every phone of the account, and dead tokens are forgotten", { skip }, async () => {
  const ana = await person("Ana");
  const tablet = phone();
  const onPhone = pushToken(), onTablet = pushToken(), oldPhone = pushToken();
  await call("PUT", "/v1/push-token", { device: ana.device, session: ana.token, body: { token: onPhone } });
  await call("PUT", "/v1/push-token", { device: tablet, session: ana.token, body: { token: onTablet } });
  await call("PUT", "/v1/push-token", { device: phone(), session: ana.token, body: { token: oldPhone } });
  dead.add(oldPhone);

  const { code } = (await call("POST", "/v1/pairs", { device: ana.device, session: ana.token, body: { psychicId: "selene", userName: "Ana", theme: "love" } })).body;
  await call("POST", `/v1/pairs/${code}/join`, { device: phone(), body: { userName: "Ben" } });
  await finished(code, ana.device);

  assert.deepEqual(sent.map((s) => s.token).sort(), [onPhone, onTablet].sort());
  assert.deepEqual(sent.map((s) => s.environment), ["production", "production"]);
  assert.equal((await db!.query("SELECT 1 FROM push_tokens WHERE token = $1", [oldPhone])).rows.length, 0);
  assert.equal((await db!.query("SELECT 1 FROM push_tokens")).rows.length, 2);
});

test("Read together tells the friend it was addressed to", { skip }, async () => {
  const ana = await person("Ana"), ben = await person("Ben");
  const benPush = pushToken();
  await call("PUT", "/v1/push-token", { device: ben.device, session: ben.token, body: { token: benPush } });
  const link = (await call("POST", "/v1/friend-invites", { device: ana.device, session: ana.token })).body.code;
  await call("POST", `/v1/friend-invites/${link}/accept`, { device: ben.device, session: ben.token });

  const started = await call("POST", "/v1/pairs", {
    device: ana.device, session: ana.token,
    body: { psychicId: "selene", userName: "Ana", theme: "question", question: "Shall we go?", friendId: ben.id },
  });
  assert.equal(started.status, 201);
  await new Promise((r) => setTimeout(r, 40));
  assert.deepEqual(sent, [{
    token: benPush, environment: "production",
    payload: { title: "Ana drew a card and saved one for you", body: "Shall we go?", data: { action: "pair", code: started.body.code } },
  }]);
});

test("a token follows whoever is using the phone, and only that phone can remove it", { skip }, async () => {
  const ana = await person("Ana");
  const token = pushToken();
  const owner = async () => (await db!.query("SELECT user_id, device_id FROM push_tokens WHERE token = $1", [token])).rows[0];

  await call("PUT", "/v1/push-token", { device: ana.device, session: ana.token, body: { token } });
  assert.equal((await owner()).user_id, ana.id);
  // Signed out: the same phone registers again without a session, and Ana's notifications stop arriving there.
  await call("PUT", "/v1/push-token", { device: ana.device, body: { token } });
  assert.equal((await owner()).user_id, null);
  assert.equal((await db!.query("SELECT 1 FROM push_tokens")).rows.length, 1);

  assert.equal((await call("DELETE", "/v1/push-token", { device: phone(), body: { token } })).status, 200);
  assert.ok(await owner());
  assert.equal((await call("DELETE", "/v1/push-token", { device: ana.device, body: { token } })).status, 200);
  assert.equal(await owner(), undefined);

  assert.equal((await call("PUT", "/v1/push-token", { device: ana.device, body: { token: "not-a-token" } })).status, 400);
  assert.equal((await call("PUT", "/v1/push-token", { device: ana.device, body: {} })).status, 400);
  assert.equal((await call("PUT", "/v1/push-token", { device: ana.device, session: "x".repeat(43), body: { token } })).status, 401);
});

test("the provider token and the notification body are what Apple expects", () => {
  const key = crypto.generateKeyPairSync("ec", { namedCurve: "P-256" });
  const pem = key.privateKey.export({ format: "pem", type: "pkcs8" }) as string;
  const [head, body, signature] = providerToken("TEAM123456", "KEY1234567", pem, 1_800_000_000_000).split(".");
  assert.deepEqual(JSON.parse(Buffer.from(head, "base64url").toString()), { alg: "ES256", kid: "KEY1234567" });
  assert.deepEqual(JSON.parse(Buffer.from(body, "base64url").toString()), { iss: "TEAM123456", iat: 1_800_000_000 });
  assert.ok(crypto.verify("sha256", Buffer.from(`${head}.${body}`), { key: key.publicKey, dsaEncoding: "ieee-p1363" }, Buffer.from(signature, "base64url")));

  assert.deepEqual(JSON.parse(apnsBody({ title: "T", body: "B", data: { action: "pair", code: "ABC234" } })), {
    action: "pair", code: "ABC234", aps: { alert: { title: "T", body: "B" }, sound: "default" },
  });
});
