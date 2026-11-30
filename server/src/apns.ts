// Sends push notifications through Apple's push service (APNs) over HTTP/2, authenticated with a
// provider token signed by an APNs key. No dependencies: node:http2 and node:crypto.

import crypto from "node:crypto";
import http2 from "node:http2";

export type PushEnvironment = "sandbox" | "production";

export interface PushPayload {
  title: string;
  body: string;
  /** Extra fields the app reads when the notification is tapped, e.g. { action: "pair", code }. */
  data?: Record<string, string>;
}

/** What Apple said about one notification. `gone` means the token will never work again and should be forgotten. */
export interface PushResult {
  ok: boolean;
  gone: boolean;
  status: number;
  reason: string;
}

export interface ApnsConfig {
  /** The app's bundle id: the topic every notification is sent to. */
  bundleId: string;
  teamId?: string;
  keyId?: string;
  /** The .p8 file's contents. */
  privateKey?: string;
  now?: () => number;
}

export interface Apns {
  /** False when no key is configured: `send` then does nothing and reports failure. */
  configured: boolean;
  send(deviceToken: string, environment: PushEnvironment, payload: PushPayload): Promise<PushResult>;
  close(): void;
}

const HOSTS: Record<PushEnvironment, string> = {
  sandbox: "https://api.sandbox.push.apple.com",
  production: "https://api.push.apple.com",
};
/** Apple accepts a provider token for an hour and rejects ones refreshed more often than every 20 minutes. */
const TOKEN_LIFE_MS = 45 * 60 * 1000;
/** Reasons that mean the device token itself is dead. */
const GONE = new Set(["BadDeviceToken", "Unregistered", "DeviceTokenNotForTopic"]);

/** The JSON body APNs expects for an alert with a sound. */
export function apnsBody(payload: PushPayload): string {
  return JSON.stringify({ ...payload.data, aps: { alert: { title: payload.title, body: payload.body }, sound: "default" } });
}

/** A provider token: proves to Apple that this server may send for the team's apps. */
export function providerToken(teamId: string, keyId: string, privateKey: string, nowMs: number): string {
  const head = Buffer.from(JSON.stringify({ alg: "ES256", kid: keyId })).toString("base64url");
  const body = Buffer.from(JSON.stringify({ iss: teamId, iat: Math.floor(nowMs / 1000) })).toString("base64url");
  const signature = crypto.sign("sha256", Buffer.from(`${head}.${body}`), { key: privateKey, dsaEncoding: "ieee-p1363" });
  return `${head}.${body}.${signature.toString("base64url")}`;
}

export function apns(config: ApnsConfig): Apns {
  const now = config.now ?? Date.now;
  const configured = Boolean(config.teamId && config.keyId && config.privateKey);
  let token = "";
  let tokenAt = 0;
  const sessions = new Map<PushEnvironment, http2.ClientHttp2Session>();

  function bearer(): string {
    if (!token || now() - tokenAt > TOKEN_LIFE_MS) {
      token = providerToken(config.teamId!, config.keyId!, config.privateKey!, now());
      tokenAt = now();
    }
    return token;
  }

  /** One connection per environment, reopened if it has dropped. */
  function session(environment: PushEnvironment): http2.ClientHttp2Session {
    let open = sessions.get(environment);
    if (!open || open.closed || open.destroyed) {
      open = http2.connect(HOSTS[environment]);
      // Without a listener a dropped connection would crash the process; the next send reconnects.
      open.on("error", () => {});
      open.unref();
      sessions.set(environment, open);
    }
    return open;
  }

  return {
    configured,

    send(deviceToken, environment, payload) {
      if (!configured) return Promise.resolve({ ok: false, gone: false, status: 0, reason: "not configured" });
      return new Promise((resolve) => {
        const fail = (reason: string) => resolve({ ok: false, gone: false, status: 0, reason });
        try {
          const request = session(environment).request({
            ":method": "POST",
            ":path": `/3/device/${deviceToken}`,
            authorization: `bearer ${bearer()}`,
            "apns-topic": config.bundleId,
            "apns-push-type": "alert",
            "apns-priority": "10",
            // Worth delivering for a day if the phone is off; after that the app will show it anyway.
            "apns-expiration": String(Math.floor(now() / 1000) + 24 * 60 * 60),
          });
          let status = 0;
          let text = "";
          request.setEncoding("utf8");
          request.setTimeout(10_000, () => request.close(http2.constants.NGHTTP2_CANCEL));
          request.on("response", (headers) => { status = Number(headers[":status"] ?? 0); });
          request.on("data", (chunk: string) => { text += chunk; });
          request.on("error", (err) => fail(err.message));
          request.on("close", () => {
            if (!status) return fail("no response");
            let reason = "";
            try { reason = String((JSON.parse(text || "{}") as { reason?: unknown }).reason ?? ""); } catch { /* not JSON */ }
            resolve({ ok: status === 200, gone: status === 410 || GONE.has(reason), status, reason });
          });
          request.end(apnsBody(payload));
        } catch (err) {
          fail(err instanceof Error ? err.message : String(err));
        }
      });
    },

    close() {
      for (const open of sessions.values()) open.close();
      sessions.clear();
    },
  };
}
