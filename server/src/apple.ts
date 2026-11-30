// Sign in with Apple, server side: checks the identity token the app got from Apple, and (when a
// Sign in with Apple key is configured) keeps a refresh token so the sign-in can be revoked when the
// account is deleted, which Apple requires.

import crypto from "node:crypto";

const ISSUER = "https://appleid.apple.com";
const KEYS_URL = `${ISSUER}/auth/keys`;
const TOKEN_URL = `${ISSUER}/auth/token`;
const REVOKE_URL = `${ISSUER}/auth/revoke`;
/** How long Apple's public keys are reused before being fetched again. */
const KEYS_MAX_AGE_MS = 60 * 60 * 1000;
/** An identity token older than this is refused, whatever its own expiry says. */
const TOKEN_MAX_AGE_S = 15 * 60;

export interface AppleConfig {
  /** The app's bundle id: the audience of every identity token. */
  bundleId: string;
  /** Apple developer team id, and the id and PEM of a Sign in with Apple key. All three, or revoking is off. */
  teamId?: string;
  keyId?: string;
  privateKey?: string;
  /** For tests. */
  fetch?: typeof fetch;
  now?: () => number;
}

export interface Apple {
  /** Returns Apple's stable id for the person, or throws if the token isn't a fresh, genuine one for this app. */
  verify(identityToken: string, rawNonce: string): Promise<{ sub: string }>;
  /** Swaps the one-time code from sign-in for a refresh token. Null when revoking isn't configured or Apple says no. */
  exchange(authorizationCode: string): Promise<string | null>;
  /** Ends the sign-in at Apple. Does nothing without a refresh token or configuration. */
  revoke(refreshToken: string | null): Promise<void>;
  canRevoke: boolean;
}

interface JWK {
  kid?: string;
  [field: string]: unknown;
}

const decode = (part: string) => JSON.parse(Buffer.from(part, "base64url").toString("utf8")) as Record<string, unknown>;

export function apple(config: AppleConfig): Apple {
  const fetcher = config.fetch ?? fetch;
  const now = config.now ?? Date.now;
  const canRevoke = Boolean(config.teamId && config.keyId && config.privateKey);

  let keys: JWK[] = [];
  let keysAt = 0;

  async function key(kid: string): Promise<crypto.KeyObject> {
    const find = () => keys.find((k) => k.kid === kid);
    // Apple rotates keys, so an unknown key id means "fetch again", not "forged".
    if (!find() || now() - keysAt > KEYS_MAX_AGE_MS) {
      const res = await fetcher(KEYS_URL, { signal: AbortSignal.timeout(10_000) });
      if (!res.ok) throw new Error(`Apple's keys are unavailable (HTTP ${res.status})`);
      keys = ((await res.json()) as { keys: JWK[] }).keys ?? [];
      keysAt = now();
    }
    const jwk = find();
    if (!jwk) throw new Error("identity token signed with an unknown key");
    return crypto.createPublicKey({ key: jwk, format: "jwk" } as crypto.JsonWebKeyInput);
  }

  /** A short-lived token that proves to Apple this server speaks for the app. */
  function clientSecret(): string {
    const seconds = Math.floor(now() / 1000);
    const head = Buffer.from(JSON.stringify({ alg: "ES256", kid: config.keyId })).toString("base64url");
    const body = Buffer.from(
      JSON.stringify({ iss: config.teamId, iat: seconds, exp: seconds + 300, aud: ISSUER, sub: config.bundleId }),
    ).toString("base64url");
    const signature = crypto.sign("sha256", Buffer.from(`${head}.${body}`), { key: config.privateKey!, dsaEncoding: "ieee-p1363" });
    return `${head}.${body}.${signature.toString("base64url")}`;
  }

  const form = (fields: Record<string, string>) => ({
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({ client_id: config.bundleId, client_secret: clientSecret(), ...fields }).toString(),
    signal: AbortSignal.timeout(10_000),
  });

  return {
    canRevoke,

    async verify(identityToken, rawNonce) {
      const parts = identityToken.split(".");
      if (parts.length !== 3 || identityToken.length > 8000) throw new Error("not a token");
      const header = decode(parts[0]);
      if (header.alg !== "RS256" || typeof header.kid !== "string") throw new Error("unexpected token type");

      const valid = crypto.verify(
        "RSA-SHA256",
        Buffer.from(`${parts[0]}.${parts[1]}`),
        await key(header.kid),
        Buffer.from(parts[2], "base64url"),
      );
      if (!valid) throw new Error("bad signature");

      const claims = decode(parts[1]);
      const seconds = Math.floor(now() / 1000);
      if (claims.iss !== ISSUER) throw new Error("wrong issuer");
      const audience = Array.isArray(claims.aud) ? claims.aud : [claims.aud];
      if (!audience.includes(config.bundleId)) throw new Error("token is for another app");
      if (typeof claims.exp !== "number" || claims.exp <= seconds) throw new Error("token expired");
      if (typeof claims.iat !== "number" || seconds - claims.iat > TOKEN_MAX_AGE_S) throw new Error("token too old");
      // The app sends Apple the SHA-256 of a random value and sends us the value itself, so a token
      // captured elsewhere can't be replayed here.
      const expected = crypto.createHash("sha256").update(rawNonce).digest("hex");
      if (!rawNonce || claims.nonce !== expected) throw new Error("nonce mismatch");
      if (typeof claims.sub !== "string" || !claims.sub) throw new Error("no subject");
      return { sub: claims.sub };
    },

    async exchange(authorizationCode) {
      if (!canRevoke || !authorizationCode) return null;
      try {
        const res = await fetcher(TOKEN_URL, form({ code: authorizationCode, grant_type: "authorization_code" }));
        if (!res.ok) throw new Error(`HTTP ${res.status}`);
        const token = ((await res.json()) as { refresh_token?: unknown }).refresh_token;
        return typeof token === "string" ? token : null;
      } catch (err) {
        console.error("Apple token exchange failed:", err instanceof Error ? err.message : err);
        return null;
      }
    },

    async revoke(refreshToken) {
      if (!canRevoke || !refreshToken) return;
      const res = await fetcher(REVOKE_URL, form({ token: refreshToken, token_type_hint: "refresh_token" }));
      if (!res.ok) throw new Error(`Apple refused to revoke the sign-in (HTTP ${res.status})`);
    },
  };
}
