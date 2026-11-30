import http from "node:http";
import Anthropic from "@anthropic-ai/sdk";
import {
  STAR_SIGNS, getPsychic, pairPrompt, personaPrompt, personaStatus, psychicListing, psychicPhoto, readerPrompt, startPersonaSync,
} from "./psychics.ts";
import { type Spread, SPREADS, drawSpread, isSpread, openSpread, pairNote, publicCard, spreadNote } from "./cards.ts";
import { accountRoutes } from "./accounts.ts";
import { apns } from "./apns.ts";
import { apple } from "./apple.ts";
import { openStore } from "./db.ts";
import { friendRoutes } from "./friends.ts";
import { type PairInput, pairRoutes } from "./pairs.ts";
import { pushRoutes } from "./push.ts";
import { allow, clientIP, readJSON, requireDevice, sendJSON } from "./util.ts";

// ---- Config (environment variables) ----
const PORT = Number(process.env.PORT ?? 8787);
const MODEL = process.env.MOONLIT_MODEL ?? "claude-opus-5-5";
// Readings each device may request per rolling 24 hours.
const DEVICE_DAILY_LIMIT = Number(process.env.DEVICE_DAILY_LIMIT ?? 40);
// Readings each IP address may request per rolling 24 hours.
const IP_DAILY_LIMIT = Number(process.env.IP_DAILY_LIMIT ?? 200);

// Postgres, for readings for two. Without it those are switched off and everything else works as before.
const DATABASE_URL = process.env.DATABASE_URL ?? "";
// Where invite links point, e.g. https://example.com. Empty: the host the request came to.
const PUBLIC_URL = process.env.PUBLIC_URL ?? "";
// The app's App Store page, offered on the invite page to people who don't have the app yet.
const APP_STORE_URL = /^https:\/\//.test(process.env.APP_STORE_URL ?? "") ? process.env.APP_STORE_URL! : "";

// Sign in with Apple. The bundle id is the audience of the identity tokens the app sends.
const APPLE_BUNDLE_ID = process.env.APPLE_BUNDLE_ID ?? "com.jakubkaczmarski.asfate";
// Optional: a Sign in with Apple key, so the sign-in can be revoked at Apple when an account is deleted.
const APPLE_TEAM_ID = process.env.APPLE_TEAM_ID ?? "";
const APPLE_KEY_ID = process.env.APPLE_KEY_ID ?? "";
// The .p8 file's contents; "\n" is accepted in place of line breaks so it fits in one variable.
const APPLE_PRIVATE_KEY = (process.env.APPLE_PRIVATE_KEY ?? "").replace(/\\n/g, "\n");
// Optional: an APNs key, for push notifications. The team id is APPLE_TEAM_ID.
const APNS_KEY_ID = process.env.APNS_KEY_ID ?? "";
const APNS_PRIVATE_KEY = (process.env.APNS_PRIVATE_KEY ?? "").replace(/\\n/g, "\n");
// Set to 1 once the app with sign-in is out: starting or joining a reading for two then needs an account.
const PAIRS_REQUIRE_ACCOUNT = process.env.PAIRS_REQUIRE_ACCOUNT === "1";

const MAX_TURNS = 40;
const MAX_CHARS = 2000;

if (!process.env.ANTHROPIC_API_KEY) {
  console.warn("ANTHROPIC_API_KEY is not set: readings will fail until it is.");
}
const client = new Anthropic();

// ---- Request validation ----
interface Turn {
  role: "user" | "assistant";
  content: string;
}

interface ReadingRequest {
  psychicId: string;
  userName: string;
  sign: string | null;
  messages: Turn[];
  /** Short notes about earlier readings with this psychic, written by the app. */
  memory: string[];
  /** Today's mood for this psychic, chosen by the app. */
  mood: string | null;
  /** Cards to draw for this message: a new spread, or the next card of one in progress. */
  draw: { spread: Spread; turned: number } | null;
}

const MAX_MEMORY = 10;
const MAX_MEMORY_CHARS = 200;

function parseReading(body: unknown): ReadingRequest | string {
  if (!body || typeof body !== "object") return "Body must be a JSON object.";
  const b = body as Record<string, unknown>;

  if (typeof b.psychicId !== "string" || !getPsychic(b.psychicId)) return "Unknown psychic.";

  const userName = typeof b.userName === "string" ? b.userName.trim().slice(0, 40) : "";
  const sign = typeof b.sign === "string" && STAR_SIGNS.has(b.sign) ? b.sign : null;

  if (!Array.isArray(b.messages) || b.messages.length === 0) return "messages must be a non-empty array.";
  const messages: Turn[] = [];
  for (const m of b.messages.slice(-MAX_TURNS)) {
    if (!m || typeof m !== "object") return "Each message must be an object.";
    const { role, content } = m as Record<string, unknown>;
    if (role !== "user" && role !== "assistant") return "Message role must be user or assistant.";
    if (typeof content !== "string" || !content.trim()) return "Message content must be text.";
    if (content.length > MAX_CHARS) return `Messages are limited to ${MAX_CHARS} characters.`;
    // Merge consecutive turns from the same side.
    const last = messages.at(-1);
    if (last && last.role === role) last.content += "\n\n" + content;
    else messages.push({ role, content });
  }
  if (messages[0].role !== "user") messages.unshift({ role: "user", content: "(The user opens a reading with you.)" });
  if (messages.at(-1)!.role !== "user") return "The last message must come from the user.";

  const memory = Array.isArray(b.memory)
    ? b.memory
        .filter((m): m is string => typeof m === "string" && m.trim().length > 0)
        .slice(-MAX_MEMORY)
        .map((m) => m.replace(/\s+/g, " ").trim().slice(0, MAX_MEMORY_CHARS))
    : [];

  const mood = typeof b.mood === "string" && b.mood.trim() ? b.mood.replace(/\s+/g, " ").trim().slice(0, 80) : null;

  let draw: ReadingRequest["draw"] = null;
  if (b.draw !== undefined && b.draw !== null) {
    const d = b.draw as Record<string, unknown>;
    if (typeof d !== "object") return "draw must be an object.";
    if (typeof d.token === "string") {
      // The next card of a spread drawn earlier.
      const spread = openSpread(d.token);
      if (!spread || spread.psychicId !== b.psychicId) return "That spread can't be continued. Draw new cards.";
      const total = SPREADS[spread.spread].positions.length;
      const turned = typeof d.turn === "number" && Number.isInteger(d.turn) ? d.turn : NaN;
      if (!(turned >= 1 && turned <= total)) return `turn must be a whole number from 1 to ${total}.`;
      draw = { spread, turned };
    } else if (isSpread(d.spread)) {
      const persona = getPsychic(b.psychicId)!;
      draw = { spread: drawSpread(b.psychicId, persona.deck ?? "tarot", d.spread), turned: 1 };
    } else {
      return `draw needs a spread (${Object.keys(SPREADS).join(", ")}) or a token and turn.`;
    }
  }

  return { psychicId: b.psychicId, userName, sign, messages, memory, mood, draw };
}

// ---- The reading endpoint: streams newline-delimited JSON events ----
//   {"type":"text","text":"..."}  a piece of the reply
//   {"type":"done"}               the reply finished
//   {"type":"error","code":"...","message":"..."}
async function handleReading(req: http.IncomingMessage, res: http.ServerResponse) {
  const deviceID = requireDevice(req, res);
  if (!deviceID) return;

  let parsed: ReadingRequest | string;
  try {
    parsed = parseReading(await readJSON(req));
  } catch {
    return sendJSON(res, 400, { code: "bad_request", message: "Body must be valid JSON under 200 KB." });
  }
  if (typeof parsed === "string") return sendJSON(res, 400, { code: "bad_request", message: parsed });

  if (!allow(`ip:${clientIP(req)}`, IP_DAILY_LIMIT) || !allow(`device:${deviceID}`, DEVICE_DAILY_LIMIT)) {
    return sendJSON(res, 429, {
      code: "daily_limit",
      message: "The spirits need rest. You've used today's readings; come back tomorrow.",
    });
  }

  if (!process.env.ANTHROPIC_API_KEY) {
    console.error("Reading refused: ANTHROPIC_API_KEY is not set on the server.");
    return sendJSON(res, 503, { code: "server_config", message: "Readings are unavailable right now." });
  }

  const persona = getPsychic(parsed.psychicId)!;
  res.writeHead(200, {
    "content-type": "application/x-ndjson; charset=utf-8",
    "cache-control": "no-cache",
    "x-accel-buffering": "no",
  });
  const emit = (event: object) => res.write(JSON.stringify(event) + "\n");

  // Cards come first, so the app can lay them on the table while the psychic "reads" them.
  // The note is added to the question here, so the reading always matches the real draw;
  // the app keeps it with the question so later turns remember what came up.
  if (parsed.draw) {
    const { spread, turned } = parsed.draw;
    const note = spreadNote(spread, turned, persona.cardMeanings);
    const { name, positions } = SPREADS[spread.spread];
    emit({
      type: "cards",
      token: spread.token,
      deck: spread.deck,
      spread: { id: spread.spread, name, positions },
      turned,
      cards: spread.cards.slice(0, turned).map((c, i) => publicCard(c, positions[i])),
      note,
    });
    parsed.messages.at(-1)!.content += "\n\n" + note;
  }

  const stream = client.beta.messages.stream({
    model: MODEL,
    max_tokens: 2000,
    system: [
      // The persona is identical for every reading with this psychic, so it's cached:
      // later readings pay about a twentieth of the input price for it.
      { type: "text", text: personaPrompt(persona), cache_control: { type: "ephemeral" } },
      { type: "text", text: readerPrompt(parsed.userName, parsed.sign, parsed.memory, parsed.mood) },
    ],
    messages: parsed.messages,
    output_config: { effort: "low" },
    // If Claude declines, the API re-runs the request on a fallback model automatically.
    betas: ["server-side-fallback-2026-07-01"],
    fallbacks: "default",
  });

  // Stop paying for tokens if the user leaves mid-reading.
  res.on("close", () => {
    if (!res.writableFinished) stream.abort();
  });

  stream.on("text", (delta) => emit({ type: "text", text: delta }));

  try {
    const final = await stream.finalMessage();
    if (final.stop_reason === "refusal") {
      emit({ type: "error", code: "refused", message: "This question can't be answered here. Try asking something else." });
    } else {
      emit({ type: "done" });
    }
  } catch (err) {
    if (res.destroyed) return;
    let code = "upstream_error";
    let message = "The reading was interrupted. Please try again.";
    if (err instanceof Anthropic.RateLimitError) {
      code = "busy";
      message = "Too many readings right now. Try again in a minute.";
    } else if (err instanceof Anthropic.AuthenticationError || err instanceof Anthropic.PermissionDeniedError) {
      console.error("Anthropic rejected the server's API key:", err.message);
      code = "server_config";
      message = "Readings are unavailable right now.";
    } else if (err instanceof Anthropic.APIError && err.status === 529) {
      code = "busy";
      message = "The spirits are busy right now. Try again in a minute.";
    } else if (err instanceof Anthropic.APIError) {
      console.error(`Anthropic API error ${err.status}:`, err.message);
    } else {
      console.error("Reading failed:", err);
    }
    emit({ type: "error", code, message });
  }
  res.end();
}

// ---- Readings for two ----
// One reply for both friends, written once when the second card is drawn. Nobody is waiting on a stream,
// so the whole text is collected and handed back to be stored.
async function writePairReading(input: PairInput): Promise<string> {
  const persona = getPsychic(input.psychicId);
  if (!persona) throw new Error(`psychic ${input.psychicId} is no longer available`);
  if (!process.env.ANTHROPIC_API_KEY) throw new Error("ANTHROPIC_API_KEY is not set");

  const final = await client.beta.messages
    .stream({
      model: MODEL,
      max_tokens: 2000,
      system: [
        { type: "text", text: personaPrompt(persona), cache_control: { type: "ephemeral" } },
        { type: "text", text: pairPrompt(input.inviter.name, input.friend.name, input.theme, input.question) },
      ],
      messages: [{ role: "user", content: pairNote(input.deck, input.inviter.card, input.friend.card, persona.cardMeanings) }],
      output_config: { effort: "low" },
      betas: ["server-side-fallback-2026-07-01"],
      fallbacks: "default",
    })
    .finalMessage();
  if (final.stop_reason === "refusal") throw new Error("the model declined");
  return final.content.map((block) => (block.type === "text" ? block.text : "")).join("");
}

const store = DATABASE_URL ? openStore(DATABASE_URL) : null;
const pushService = apns({ bundleId: APPLE_BUNDLE_ID, teamId: APPLE_TEAM_ID, keyId: APNS_KEY_ID, privateKey: APNS_PRIVATE_KEY });
const push = store ? pushRoutes({ db: store.ready, apns: pushService }) : null;
const pairs = store
  ? pairRoutes({
      db: store.ready, generate: writePairReading, publicURL: PUBLIC_URL, appStoreURL: APP_STORE_URL,
      requireAccount: PAIRS_REQUIRE_ACCOUNT, notify: push?.notify,
    })
  : null;
if (store && !pushService.configured) {
  console.warn("APPLE_TEAM_ID, APNS_KEY_ID and APNS_PRIVATE_KEY are not all set: no push notifications will be sent.");
}
const signIn = apple({ bundleId: APPLE_BUNDLE_ID, teamId: APPLE_TEAM_ID, keyId: APPLE_KEY_ID, privateKey: APPLE_PRIVATE_KEY });
const accounts = store ? accountRoutes({ db: store.ready, apple: signIn }) : null;
const friends = store ? friendRoutes({ db: store.ready, publicURL: PUBLIC_URL, appStoreURL: APP_STORE_URL }) : null;
if (!store) console.warn("DATABASE_URL is not set: readings for two and accounts are switched off.");
else if (!signIn.canRevoke) {
  console.warn("APPLE_TEAM_ID, APPLE_KEY_ID and APPLE_PRIVATE_KEY are not all set: deleting an account won't revoke its sign-in at Apple.");
}

const server = http.createServer(async (req, res) => {
  const url = new URL(req.url ?? "/", "http://localhost");
  try {
    if (req.method === "GET" && url.pathname === "/health") {
      return sendJSON(res, 200, { ok: true, model: MODEL, personas: personaStatus() });
    }
    // Every psychic with its app profile and photo version: the app shows new psychics from here,
    // and only downloads photos that changed.
    if (req.method === "GET" && url.pathname === "/v1/psychics") {
      res.writeHead(200, { "content-type": "application/json", "cache-control": "no-cache" });
      return res.end(JSON.stringify({ psychics: psychicListing() }));
    }
    const photoMatch = url.pathname.match(/^\/v1\/psychics\/([a-z0-9-]{1,32})\/photo$/);
    if (req.method === "GET" && photoMatch) {
      const photo = await psychicPhoto(photoMatch[1]).catch((err) => {
        console.error(err.message);
        return undefined;
      });
      if (photo === undefined) return sendJSON(res, 502, { code: "photo_unavailable", message: "Photo unavailable right now." });
      if (!photo) return sendJSON(res, 404, { code: "not_found", message: "No photo for this psychic." });
      res.writeHead(200, {
        "content-type": photo.mime,
        "content-length": photo.data.byteLength,
        etag: `"${photo.version}"`,
        "x-photo-version": photo.version,
        // A URL that names the current version never changes, so it can be cached for good.
        "cache-control": url.searchParams.get("v") === photo.version ? "public, max-age=31536000, immutable" : "no-cache",
      });
      return res.end(photo.data);
    }
    if (req.method === "POST" && url.pathname === "/v1/reading") {
      return await handleReading(req, res);
    }
    if (url.pathname.startsWith("/v1/auth/") || url.pathname.startsWith("/v1/me") || url.pathname.startsWith("/v1/avatars/") || url.pathname === "/v1/account") {
      if (!accounts) return sendJSON(res, 503, { code: "accounts_unavailable", message: "Signing in isn't available right now." });
      if (await accounts.handle(req, res, url)) return;
    }
    if (/^\/(v1\/(friends|friend-invites|blocks|daily-card|pairs\/[^/]+\/(report|block))|f\/)/.test(url.pathname)) {
      if (!friends) return sendJSON(res, 503, { code: "friends_unavailable", message: "Friends aren't available right now." });
      if (await friends.handle(req, res, url)) return;
    }
    if (url.pathname === "/v1/push-token") {
      if (!push) return sendJSON(res, 503, { code: "push_unavailable", message: "Notifications aren't available right now." });
      if (await push.handle(req, res, url)) return;
    }
    if (url.pathname.startsWith("/v1/pairs") || url.pathname.startsWith("/r/")) {
      if (!pairs) return sendJSON(res, 503, { code: "pairs_unavailable", message: "Readings for two aren't available right now." });
      if (await pairs.handle(req, res, url)) return;
    }
    sendJSON(res, 404, { code: "not_found", message: "Not found." });
  } catch (err) {
    console.error("Unhandled error:", err);
    if (!res.headersSent) sendJSON(res, 500, { code: "server_error", message: "Something went wrong." });
    else res.end();
  }
});

await startPersonaSync();
if (!personaStatus().count) {
  console.error("No psychics available: add persona files or check PERSONA_STUDIO_URL and PERSONA_STUDIO_TOKEN.");
  process.exit(1);
}

if (store && pairs) {
  // Create the tables now so a wrong DATABASE_URL shows up in the logs at startup, not on the first invite.
  store.ready().then(pairs.prune, (err) => console.error("Database unavailable, readings for two will fail until it is back:", err.message));
  setInterval(pairs.prune, 60 * 60 * 1000).unref();
}

server.listen(PORT, () => console.log(`Moonlit server listening on :${PORT} (model ${MODEL})`));
