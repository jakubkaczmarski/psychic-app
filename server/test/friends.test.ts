// Friends, end to end over HTTP against a real Postgres. Accounts are made straight in the database,
// since signing in is covered by accounts.test.ts.
// Needs a database: TEST_DATABASE_URL, or a local one called asfate_test. The tests empty every table.

import assert from "node:assert/strict";
import crypto from "node:crypto";
import http from "node:http";
import type { AddressInfo } from "node:net";
import { after, before, beforeEach, test } from "node:test";
import { openStore } from "../src/db.ts";
import { friendRoutes } from "../src/friends.ts";
import { pairRoutes } from "../src/pairs.ts";

const url = process.env.TEST_DATABASE_URL ?? "postgres://localhost/asfate_test";
const store = openStore(url);
const db = await store.ready().catch(() => null);
const skip = db ? false : `no test database at ${url}`;

const friends = friendRoutes({ db: store.ready, publicURL: "https://example.test" });
const pairs = pairRoutes({
  db: store.ready,
  generate: async (input) => `A reading for ${input.inviter.name} and ${input.friend.name}.`,
  requireAccount: true,
});

const server = http.createServer(async (req, res) => {
  const where = new URL(req.url ?? "/", "http://localhost");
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
  await db?.query("TRUNCATE pair_readings, reports, users CASCADE");
});

interface Person { id: string; name: string; token: string; device: string }
let people = 0;

async function person(name: string): Promise<Person> {
  const id = crypto.randomUUID();
  const token = crypto.randomBytes(32).toString("base64url");
  await db!.query("INSERT INTO users (id, apple_sub, display_name) VALUES ($1, $2, $3)", [id, `sub-${id}`, name]);
  await db!.query("INSERT INTO sessions (token_hash, user_id) VALUES ($1, $2)", [crypto.createHash("sha256").update(token).digest("hex"), id]);
  return { id, name, token, device: `friend-device-${Date.now()}-${++people}` };
}

async function call(method: string, path: string, who: Person | null, body?: object, device = who?.device ?? "some-device") {
  const res = await fetch(base + path, {
    method,
    headers: { "content-type": "application/json", "x-device-id": device, ...(who ? { authorization: `Bearer ${who.token}` } : {}) },
    body: body ? JSON.stringify(body) : undefined,
  });
  const text = await res.text();
  return { status: res.status, body: text.startsWith("{") ? JSON.parse(text) : text };
}

const today = () => new Date().toISOString().slice(0, 10);
const list = async (who: Person) => (await call("GET", "/v1/friends", who)).body;

async function makeFriends(a: Person, b: Person) {
  const { code } = (await call("POST", "/v1/friend-invites", a)).body;
  assert.equal((await call("POST", `/v1/friend-invites/${code}/accept`, b)).status, 200);
}

/** A whole reading for two between `a` and `b`, by link. Returns its code once it's done. */
async function readTogether(a: Person, b: Person, extra: object = {}) {
  const started = await call("POST", "/v1/pairs", a, { psychicId: "selene", userName: a.name, theme: "friendship", ...extra });
  assert.equal(started.status, 201, JSON.stringify(started.body));
  const { code } = started.body;
  assert.equal((await call("POST", `/v1/pairs/${code}/join`, b, { userName: b.name })).status, 200);
  for (let i = 0; i < 100; i++) {
    if ((await call("GET", `/v1/pairs/${code}`, a)).body.status === "done") {
      // Friendship is recorded just after the reading is stored.
      await new Promise((r) => setTimeout(r, 30));
      return code as string;
    }
    await new Promise((r) => setTimeout(r, 20));
  }
  throw new Error("the reading never finished");
}

test("an add-me link makes two people friends, once", { skip }, async () => {
  const ana = await person("Ana"), ben = await person("Ben");
  assert.equal((await call("GET", "/v1/friends", null)).status, 401);

  const invite = await call("POST", "/v1/friend-invites", ana);
  assert.equal(invite.status, 201);
  assert.match(invite.body.code, /^[A-HJKMNP-Z2-9]{10}$/);
  assert.equal(invite.body.link, `https://example.test/f/${invite.body.code}`);

  // Anyone with the link sees who it is from, signed in or not.
  assert.equal((await call("GET", `/v1/friend-invites/${invite.body.code.toLowerCase()}`, null)).body.inviter.name, "Ana");
  assert.equal((await call("POST", `/v1/friend-invites/${invite.body.code}/accept`, null)).status, 401);
  assert.equal((await call("POST", `/v1/friend-invites/${invite.body.code}/accept`, ana)).body.code, "own_invite");

  const accepted = await call("POST", `/v1/friend-invites/${invite.body.code}/accept`, ben);
  assert.deepEqual(accepted.body.friend, { id: ana.id, name: "Ana" });
  await call("POST", `/v1/friend-invites/${invite.body.code}/accept`, ben);

  assert.deepEqual((await list(ana)).friends.map((f: { name: string }) => f.name), ["Ben"]);
  assert.deepEqual((await list(ben)).friends.map((f: { id: string }) => f.id), [ana.id]);
  assert.equal((await db!.query("SELECT 1 FROM friendships")).rows.length, 1);

  // Either side can end it.
  assert.equal((await call("DELETE", `/v1/friends/${ana.id}`, ben)).status, 200);
  assert.deepEqual((await list(ana)).friends, []);

  assert.equal((await call("GET", "/v1/friend-invites/ZZZZZZZZZZ", null)).status, 404);
  const page = await fetch(`${base}/f/${invite.body.code}`);
  const html = await page.text();
  assert.equal(page.status, 200);
  assert.ok(html.includes(`asfate://friend/${invite.body.code}`) && html.includes("Ana wants to read the cards with you"));
  assert.equal((await fetch(`${base}/f/ZZZZZZZZZZ`)).status, 404);
});

test("finishing a reading for two makes friends", { skip }, async () => {
  const ana = await person("Ana"), ben = await person("Ben");
  await readTogether(ana, ben);
  assert.deepEqual((await list(ana)).friends.map((f: { name: string }) => f.name), ["Ben"]);
  assert.deepEqual((await list(ben)).friends.map((f: { name: string }) => f.name), ["Ana"]);
});

test("a friend's card of the day shows once both have turned theirs", { skip }, async () => {
  const ana = await person("Ana"), ben = await person("Ben");
  await makeFriends(ana, ben);

  assert.equal((await call("PUT", "/v1/daily-card", ben, { day: today(), card: "the star" })).status, 200);
  // Ana hasn't turned hers: she learns nothing about Ben's.
  let bens = (await list(ana)).friends[0];
  assert.equal(bens.card, null);
  assert.equal(bens.turnedToday, false);

  assert.equal((await call("PUT", "/v1/daily-card", ana, { day: today(), card: "Two of Cups" })).status, 200);
  bens = (await list(ana)).friends[0];
  assert.equal(bens.card.name, "The Star");
  assert.equal(bens.card.numeral, "XVII");
  assert.equal((await list(ben)).friends[0].card.name, "Two of Cups");

  // Yesterday's card is not today's.
  await db!.query("UPDATE daily_cards SET day = '2020-01-01' WHERE user_id = $1", [ben.id]);
  assert.equal((await list(ana)).friends[0].card, null);

  assert.equal((await call("PUT", "/v1/daily-card", ana, { day: today(), card: "Queen of Hearts" })).status, 400);
  assert.equal((await call("PUT", "/v1/daily-card", ana, { day: "2020-01-01", card: "The Star" })).status, 400);
  assert.equal((await call("PUT", "/v1/daily-card", null, { day: today(), card: "The Star" })).status, 401);
});

test("Read together invites one friend, and only that friend can join", { skip }, async () => {
  const ana = await person("Ana"), ben = await person("Ben"), cleo = await person("Cleo");
  const start = { psychicId: "selene", userName: "Ana", theme: "love" };

  // Not friends yet.
  assert.equal((await call("POST", "/v1/pairs", ana, { ...start, friendId: ben.id })).body.code, "not_friends");
  await makeFriends(ana, ben);

  const started = await call("POST", "/v1/pairs", ana, { ...start, friendId: ben.id });
  assert.equal(started.status, 201);
  assert.equal(started.body.invited, "Ben");
  const { code } = started.body;

  // Ben finds it waiting; Cleo, holding the code, can neither see nor join it.
  assert.deepEqual((await list(ben)).incoming, [{ code, inviterName: "Ana", inviterAvatar: null, inviterPhoto: null, theme: "love", question: "", psychicId: "selene" }]);
  assert.deepEqual((await list(cleo)).incoming, []);
  assert.equal((await call("GET", `/v1/pairs/${code}`, cleo)).status, 409);
  assert.equal((await call("POST", `/v1/pairs/${code}/join`, cleo, { userName: "Cleo" })).status, 409);

  assert.equal((await call("POST", `/v1/pairs/${code}/join`, ben, { userName: "Ben" })).status, 200);
  assert.deepEqual((await list(ben)).incoming, []);
});

test("blocking ends the friendship and closes every way back in", { skip }, async () => {
  const ana = await person("Ana"), ben = await person("Ben");
  await makeFriends(ana, ben);
  const waiting = (await call("POST", "/v1/pairs", ben, { psychicId: "selene", userName: "Ben", theme: "love", friendId: ana.id })).body.code;

  assert.equal((await call("POST", `/v1/friends/${ana.id}/block`, ana)).status, 400);
  assert.equal((await call("POST", `/v1/friends/${ben.id}/block`, ana)).status, 200);

  assert.deepEqual((await list(ana)).friends, []);
  assert.deepEqual((await list(ana)).blocked, [{ id: ben.id, name: "Ben" }]);
  assert.deepEqual((await list(ana)).incoming, []);
  // Ben is not told he was blocked: his list is just empty.
  assert.deepEqual((await list(ben)).friends, []);
  assert.deepEqual((await list(ben)).blocked, []);
  assert.equal((await call("GET", `/v1/pairs/${waiting}`, ben)).status, 404);

  // Neither an add-me link nor a reading's invite link works between them, in either direction.
  const bensLink = (await call("POST", "/v1/friend-invites", ben)).body.code;
  assert.equal((await call("POST", `/v1/friend-invites/${bensLink}/accept`, ana)).status, 404);
  const anasLink = (await call("POST", "/v1/friend-invites", ana)).body.code;
  assert.equal((await call("POST", `/v1/friend-invites/${anasLink}/accept`, ben)).status, 404);
  const bensReading = (await call("POST", "/v1/pairs", ben, { psychicId: "selene", userName: "Ben", theme: "love" })).body.code;
  assert.equal((await call("POST", `/v1/pairs/${bensReading}/join`, ana, { userName: "Ana" })).status, 409);
  const anasReading = (await call("POST", "/v1/pairs", ana, { psychicId: "selene", userName: "Ana", theme: "love" })).body.code;
  assert.equal((await call("POST", `/v1/pairs/${anasReading}/join`, ben, { userName: "Ben" })).status, 409);
  assert.equal((await call("POST", "/v1/pairs", ben, { psychicId: "selene", userName: "Ben", theme: "love", friendId: ana.id })).status, 403);

  // Unblocking opens the door again but doesn't restore the friendship.
  assert.equal((await call("DELETE", `/v1/blocks/${ben.id}`, ana)).status, 200);
  assert.deepEqual((await list(ana)).blocked, []);
  assert.deepEqual((await list(ana)).friends, []);
  assert.equal((await call("POST", `/v1/friend-invites/${anasLink}/accept`, ben)).status, 200);
});

test("people and invitations can be reported, and a reading's other person blocked", { skip }, async () => {
  const ana = await person("Ana"), ben = await person("Ben"), cleo = await person("Cleo");
  const code = await readTogether(ana, ben, { theme: "question", question: "Something rude?" });

  assert.equal((await call("POST", `/v1/friends/${ben.id}/report`, ana, { reason: "harassment" })).status, 201);
  assert.equal((await call("POST", `/v1/friends/${ben.id}/report`, ana, { reason: "because" })).status, 400);
  // Cleo has never had anything to do with Ben, so she can't report him.
  assert.equal((await call("POST", `/v1/friends/${ben.id}/report`, cleo, { reason: "spam" })).status, 404);

  assert.equal((await call("POST", `/v1/pairs/${code}/report`, ben, { reason: "inappropriate" })).status, 201);
  assert.equal((await call("POST", `/v1/pairs/${code}/report`, cleo, { reason: "spam" })).status, 404);

  // Someone who only received an invitation can report it without an account.
  const invitation = (await call("POST", "/v1/pairs", ana, { psychicId: "selene", userName: "Ana", theme: "love" })).body.code;
  assert.equal((await call("POST", `/v1/pairs/${invitation}/report`, null, { reason: "spam" }, "a-strangers-phone")).status, 201);

  const reports = (await db!.query("SELECT reporter_user, reported_user, pair_code, reason, context FROM reports ORDER BY created_at")).rows;
  assert.equal(reports.length, 3);
  assert.deepEqual([reports[0].reporter_user, reports[0].reported_user, reports[0].reason], [ana.id, ben.id, "harassment"]);
  assert.deepEqual([reports[1].reporter_user, reports[1].reported_user, reports[1].pair_code], [ben.id, ana.id, code]);
  assert.ok(reports[1].context.includes("Something rude?"));
  assert.deepEqual([reports[2].reporter_user, reports[2].reported_user], [null, ana.id]);

  // Blocking from the reading itself.
  assert.equal((await call("POST", `/v1/pairs/${code}/block`, ben)).status, 200);
  assert.deepEqual((await list(ben)).blocked, [{ id: ana.id, name: "Ana" }]);
  assert.deepEqual((await list(ana)).friends, []);
  assert.equal((await call("POST", `/v1/pairs/${code}/block`, cleo)).status, 404);
});
