// Readings for two, end to end over HTTP against a real Postgres, with the psychic's reply stubbed.
// Needs a database: TEST_DATABASE_URL, or a local one called asfate_test (createdb asfate_test).
// The tests empty every table, so never point this at a database you care about.

import assert from "node:assert/strict";
import http from "node:http";
import type { AddressInfo } from "node:net";
import { after, before, beforeEach, test } from "node:test";
import { openStore } from "../src/db.ts";
import { type PairInput, pairRoutes } from "../src/pairs.ts";

const url = process.env.TEST_DATABASE_URL ?? "postgres://localhost/asfate_test";
const store = openStore(url);
const db = await store.ready().catch(() => null);
const skip = db ? false : `no test database at ${url}`;

let calls: PairInput[] = [];
let failNext = 0;
const pairs = pairRoutes({
  db: store.ready,
  generate: async (input) => {
    calls.push(input);
    if (failNext > 0) {
      failNext--;
      throw new Error("stubbed failure");
    }
    return `Reading ${calls.length} for ${input.inviter.name} and ${input.friend.name}.`;
  },
  publicURL: "https://example.test",
  appStoreURL: "https://apps.example.test/asfate",
  retryBaseSeconds: 0,
});

const server = http.createServer(async (req, res) => {
  const handled = await pairs.handle(req, res, new URL(req.url ?? "/", "http://localhost"));
  if (!handled) res.writeHead(404).end();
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
  calls = [];
  failNext = 0;
  await db?.query("TRUNCATE pair_readings, users CASCADE");
});

let devices = 0;
const device = () => `test-device-${Date.now()}-${++devices}`;

async function call(method: string, path: string, deviceID: string | null, body?: object) {
  const res = await fetch(base + path, {
    method,
    headers: { "content-type": "application/json", ...(deviceID ? { "x-device-id": deviceID } : {}) },
    body: body ? JSON.stringify(body) : undefined,
  });
  const text = await res.text();
  return { status: res.status, body: text.startsWith("{") ? JSON.parse(text) : text };
}

const start = (deviceID: string, extra: object = {}) =>
  call("POST", "/v1/pairs", deviceID, { psychicId: "selene", userName: "Ana", theme: "friendship", ...extra });

/** Polls until the reading is written. */
async function finished(code: string, deviceID: string) {
  for (let i = 0; i < 100; i++) {
    const res = await call("GET", `/v1/pairs/${code}`, deviceID);
    if (res.body.status === "done") return res.body;
    await new Promise((r) => setTimeout(r, 20));
  }
  throw new Error("the reading never finished");
}

test("two friends draw a card each and get the same reading", { skip }, async () => {
  const ana = device(), ben = device();

  const started = await start(ana);
  assert.equal(started.status, 201);
  const { code } = started.body;
  assert.match(code, /^[A-HJKMNP-Z2-9]{6}$/);
  assert.equal(started.body.link, `https://example.test/r/${code}`);
  assert.equal(started.body.role, "inviter");
  assert.equal(started.body.status, "waiting");
  assert.ok(started.body.inviter.card.name);
  assert.equal(started.body.friend, null);

  // Someone holding the code sees who invited them, but no cards.
  const peek = await call("GET", `/v1/pairs/${code.toLowerCase()}`, ben);
  assert.equal(peek.status, 200);
  assert.equal(peek.body.role, "guest");
  assert.equal(peek.body.inviter.name, "Ana");
  assert.equal(peek.body.inviter.card, undefined);

  const joined = await call("POST", `/v1/pairs/${code}/join`, ben, { userName: "  Ben\n" });
  assert.equal(joined.status, 200);
  assert.equal(joined.body.role, "friend");
  assert.equal(joined.body.friend.name, "Ben");
  assert.notEqual(joined.body.friend.card.name, joined.body.inviter.card.name);

  const forAna = await finished(code, ana);
  const forBen = await finished(code, ben);
  assert.equal(forAna.reading, "Reading 1 for Ana and Ben.");
  assert.equal(forBen.reading, forAna.reading);
  assert.deepEqual(forBen.friend.card, forAna.friend.card);
  assert.equal(calls.length, 1);
  assert.equal(calls[0].inviter.card.card.name, started.body.inviter.card.name);

  // Joining again from the same phone changes nothing.
  const again = await call("POST", `/v1/pairs/${code}/join`, ben, { userName: "Benjamin" });
  assert.equal(again.status, 200);
  assert.equal(again.body.friend.name, "Ben");
  assert.equal(calls.length, 1);
});

test("each person's chosen avatar travels with the reading", { skip }, async () => {
  const ana = device(), ben = device();
  const { body } = await start(ana, { avatar: "moon" });
  assert.equal(body.inviter.avatar, "moon");
  // The invitation shows who it is from, avatar included.
  assert.equal((await call("GET", `/v1/pairs/${body.code}`, ben)).body.inviter.avatar, "moon");
  await call("POST", `/v1/pairs/${body.code}/join`, ben, { userName: "Ben", avatar: "sun" });
  const forAna = await finished(body.code, ana);
  assert.equal(forAna.friend.avatar, "sun");
  assert.equal(forAna.inviter.avatar, "moon");

  // No avatar, or something that isn't an avatar id, means none.
  assert.equal((await start(device())).body.inviter.avatar, null);
  assert.equal((await start(device(), { avatar: "../../etc" })).body.inviter.avatar, null);
  // Someone without an account has no uploaded photo to appear as.
  const anonymous = (await start(device(), { avatar: "photo" })).body.inviter;
  assert.deepEqual([anonymous.avatar, anonymous.photo], [null, null]);
});

test("the friend never draws the inviter's card", { skip }, async () => {
  for (let i = 0; i < 40; i++) {
    const { body } = await start(device());
    const joined = await call("POST", `/v1/pairs/${body.code}/join`, device(), { userName: "Ben" });
    assert.notEqual(joined.body.friend.card.name, body.inviter.card.name);
  }
});

test("only one friend can join, and not the inviter", { skip }, async () => {
  const ana = device();
  const { body } = await start(ana);

  const own = await call("POST", `/v1/pairs/${body.code}/join`, ana, { userName: "Ana" });
  assert.equal(own.status, 409);
  assert.equal(own.body.code, "own_invite");

  // Several people open the link at once: exactly one gets in.
  const results = await Promise.all(
    [1, 2, 3, 4, 5].map((n) => call("POST", `/v1/pairs/${body.code}/join`, device(), { userName: `Friend ${n}` })),
  );
  assert.equal(results.filter((r) => r.status === 200).length, 1);
  assert.ok(results.filter((r) => r.status !== 200).every((r) => r.status === 409 && r.body.code === "taken"));

  const stranger = await call("GET", `/v1/pairs/${body.code}`, device());
  assert.equal(stranger.status, 409);
  await finished(body.code, ana);
  assert.equal(calls.length, 1);
});

test("a failed reading is written again, once, and both still match", { skip }, async () => {
  const ana = device(), ben = device();
  failNext = 1;
  const { body } = await start(ana);
  await call("POST", `/v1/pairs/${body.code}/join`, ben, { userName: "Ben" });

  const forBen = await finished(body.code, ben);
  const forAna = await finished(body.code, ana);
  assert.equal(calls.length, 2);
  assert.equal(forBen.reading, "Reading 2 for Ana and Ben.");
  assert.equal(forAna.reading, forBen.reading);
});

test("a reading that keeps failing ends as failed", { skip }, async () => {
  const ana = device(), ben = device();
  failNext = 99;
  const { body } = await start(ana);
  await call("POST", `/v1/pairs/${body.code}/join`, ben, { userName: "Ben" });

  let last = "";
  for (let i = 0; i < 200 && last !== "failed"; i++) {
    last = (await call("GET", `/v1/pairs/${body.code}`, ana)).body.status;
    await new Promise((r) => setTimeout(r, 10));
  }
  assert.equal(last, "failed");
  assert.equal(calls.length, 8);
});

test("an invitation nobody joined expires", { skip }, async () => {
  const ana = device();
  const { body } = await start(ana);
  await db!.query("UPDATE pair_readings SET expires_at = now() - interval '1 minute' WHERE code = $1", [body.code]);

  assert.equal((await call("GET", `/v1/pairs/${body.code}`, device())).status, 410);
  assert.equal((await call("POST", `/v1/pairs/${body.code}/join`, device(), { userName: "Ben" })).status, 410);
  assert.equal((await call("GET", `/v1/pairs/${body.code}`, ana)).body.status, "expired");

  await db!.query("UPDATE pair_readings SET expires_at = now() - interval '2 days' WHERE code = $1", [body.code]);
  await pairs.prune();
  assert.equal((await call("GET", `/v1/pairs/${body.code}`, ana)).status, 404);
});

test("an invitation can be withdrawn by the person who made it, until someone joins", { skip }, async () => {
  const ana = device(), ben = device();
  const { body } = await start(ana);
  // Not by someone else.
  assert.equal((await call("DELETE", `/v1/pairs/${body.code}`, ben)).status, 404);
  assert.equal((await call("DELETE", `/v1/pairs/${body.code}`, ana)).status, 200);
  assert.equal((await call("GET", `/v1/pairs/${body.code}`, ben)).status, 404);
  assert.equal((await call("POST", `/v1/pairs/${body.code}/join`, ben, { userName: "Ben" })).status, 404);

  // Once it is a reading two people share, neither can delete it for the other.
  const shared = (await start(ana)).body.code;
  await call("POST", `/v1/pairs/${shared}/join`, ben, { userName: "Ben" });
  assert.equal((await call("DELETE", `/v1/pairs/${shared}`, ana)).body.code, "joined");
  assert.equal((await call("DELETE", `/v1/pairs/${shared}`, ben)).status, 404);
  await finished(shared, ben);
});

test("bad requests are turned away", { skip }, async () => {
  const ana = device();
  assert.equal((await call("POST", "/v1/pairs", null, { psychicId: "selene", userName: "Ana", theme: "love" })).status, 400);
  assert.equal((await start(ana, { psychicId: "nobody" })).status, 400);
  assert.equal((await start(ana, { userName: "   " })).status, 400);
  assert.equal((await start(ana, { theme: "money" })).status, 400);
  assert.equal((await start(ana, { theme: "question" })).status, 400);
  assert.equal((await start(ana, { theme: "question", question: "Should we move in together?" })).status, 201);
  assert.equal((await call("GET", "/v1/pairs/ZZZZZZ", ana)).status, 404);
  assert.equal((await call("GET", "/v1/pairs/not-a-code", ana)).status, 404);

  const { body } = await start(ana);
  assert.equal((await call("POST", `/v1/pairs/${body.code}/join`, device(), {})).status, 400);
});

test("the invite page shows the code, and escapes the inviter's name", { skip }, async () => {
  const { body } = await start(device(), { userName: `<script>alert(1)</script>` });
  const page = await fetch(`${base}/r/${body.code}`);
  const html = await page.text();
  assert.equal(page.status, 200);
  assert.match(page.headers.get("content-security-policy") ?? "", /default-src 'none'/);
  assert.ok(html.includes(`asfate://pair/${body.code}`));
  assert.ok(html.includes("https://apps.example.test/asfate"));
  assert.ok(html.includes("&lt;script&gt;alert(1)&lt;/script&gt;"));
  assert.ok(!html.includes("<script>"));

  const gone = await fetch(`${base}/r/ZZZZZZ`);
  assert.equal(gone.status, 404);
  assert.ok((await gone.text()).includes("no longer open"));
});
