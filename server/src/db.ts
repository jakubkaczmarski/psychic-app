// The server's database: Postgres, reached through DATABASE_URL.
// Readings for two and accounts live here. Solo readings still keep nothing on the server.

import pg from "pg";

const SCHEMA = `
CREATE TABLE IF NOT EXISTS pair_readings (
  id                 uuid PRIMARY KEY,
  code               text NOT NULL UNIQUE,
  psychic_id         text NOT NULL,
  deck               text NOT NULL,
  theme              text NOT NULL,
  question           text NOT NULL DEFAULT '',
  inviter_device     text NOT NULL,
  inviter_name       text NOT NULL,
  inviter_card       jsonb NOT NULL,
  friend_device      text,
  friend_name        text,
  friend_card        jsonb,
  status             text NOT NULL DEFAULT 'waiting',
  reading_text       text,
  attempts           integer NOT NULL DEFAULT 0,
  reading_started_at timestamptz,
  created_at         timestamptz NOT NULL DEFAULT now(),
  joined_at          timestamptz,
  completed_at       timestamptz,
  expires_at         timestamptz NOT NULL
);
CREATE INDEX IF NOT EXISTS pair_readings_inviter ON pair_readings (inviter_device);
CREATE INDEX IF NOT EXISTS pair_readings_friend ON pair_readings (friend_device);
CREATE INDEX IF NOT EXISTS pair_readings_waiting ON pair_readings (expires_at) WHERE status = 'waiting';

-- Accounts. Sign in with Apple only: apple_sub is Apple's stable id for the person with this app.
CREATE TABLE IF NOT EXISTS users (
  id                  uuid PRIMARY KEY,
  apple_sub           text NOT NULL UNIQUE,
  display_name        text NOT NULL DEFAULT '',
  psychic_id          text,
  -- Kept only so the sign-in can be revoked at Apple when the account is deleted.
  apple_refresh_token text,
  created_at          timestamptz NOT NULL DEFAULT now()
);
-- Only the SHA-256 of a session token is stored.
CREATE TABLE IF NOT EXISTS sessions (
  token_hash   text PRIMARY KEY,
  user_id      uuid NOT NULL REFERENCES users (id) ON DELETE CASCADE,
  created_at   timestamptz NOT NULL DEFAULT now(),
  last_used_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS sessions_user ON sessions (user_id);
-- The phones an account has signed in on, so what a phone did before signing in carries over.
CREATE TABLE IF NOT EXISTS user_devices (
  device_id text PRIMARY KEY,
  user_id   uuid NOT NULL REFERENCES users (id) ON DELETE CASCADE,
  linked_at timestamptz NOT NULL DEFAULT now()
);

-- Who the two people are, once they have accounts. No foreign key: deleting an account deletes its
-- readings for two explicitly (see accounts.ts).
ALTER TABLE pair_readings ADD COLUMN IF NOT EXISTS inviter_user uuid;
ALTER TABLE pair_readings ADD COLUMN IF NOT EXISTS friend_user uuid;
CREATE INDEX IF NOT EXISTS pair_readings_inviter_user ON pair_readings (inviter_user);
CREATE INDEX IF NOT EXISTS pair_readings_friend_user ON pair_readings (friend_user);

-- Friends. One row per pair of accounts, smaller id first.
CREATE TABLE IF NOT EXISTS friendships (
  user_a     uuid NOT NULL REFERENCES users (id) ON DELETE CASCADE,
  user_b     uuid NOT NULL REFERENCES users (id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_a, user_b),
  CHECK (user_a < user_b)
);
CREATE INDEX IF NOT EXISTS friendships_b ON friendships (user_b);
-- "Add me" links.
CREATE TABLE IF NOT EXISTS friend_invites (
  code       text PRIMARY KEY,
  user_id    uuid NOT NULL REFERENCES users (id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL
);
CREATE TABLE IF NOT EXISTS blocks (
  blocker    uuid NOT NULL REFERENCES users (id) ON DELETE CASCADE,
  blocked    uuid NOT NULL REFERENCES users (id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (blocker, blocked)
);
CREATE INDEX IF NOT EXISTS blocks_blocked ON blocks (blocked);
-- Reports, for a person to read. A report outlives the reporter's account but not the reported one's.
CREATE TABLE IF NOT EXISTS reports (
  id              uuid PRIMARY KEY,
  reporter_user   uuid REFERENCES users (id) ON DELETE SET NULL,
  reporter_device text NOT NULL,
  reported_user   uuid REFERENCES users (id) ON DELETE CASCADE,
  pair_code       text,
  reason          text NOT NULL,
  context         text NOT NULL DEFAULT '',
  created_at      timestamptz NOT NULL DEFAULT now()
);
-- The card of the day each account last turned, so friends can see each other's.
CREATE TABLE IF NOT EXISTS daily_cards (
  user_id    uuid PRIMARY KEY REFERENCES users (id) ON DELETE CASCADE,
  day        text NOT NULL,
  card_name  text NOT NULL,
  updated_at timestamptz NOT NULL DEFAULT now()
);
-- A reading for two started with "Read together": only this account can join it.
ALTER TABLE pair_readings ADD COLUMN IF NOT EXISTS invited_user uuid;
ALTER TABLE pair_readings ADD COLUMN IF NOT EXISTS invited_name text;
CREATE INDEX IF NOT EXISTS pair_readings_invited ON pair_readings (invited_user) WHERE status = 'waiting';

-- Where to send push notifications: one row per app install.
CREATE TABLE IF NOT EXISTS push_tokens (
  token       text PRIMARY KEY,
  device_id   text NOT NULL,
  user_id     uuid REFERENCES users (id) ON DELETE CASCADE,
  -- "sandbox" for builds run from Xcode, "production" for TestFlight and the App Store.
  environment text NOT NULL DEFAULT 'production',
  updated_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS push_tokens_device ON push_tokens (device_id);
CREATE INDEX IF NOT EXISTS push_tokens_user ON push_tokens (user_id);

-- The avatar each person picked in the app (the id of one of its built-in avatars), so the other
-- person in a reading and their friends see the same one.
ALTER TABLE users ADD COLUMN IF NOT EXISTS avatar text;
ALTER TABLE pair_readings ADD COLUMN IF NOT EXISTS inviter_avatar text;
ALTER TABLE pair_readings ADD COLUMN IF NOT EXISTS friend_avatar text;

-- A photo someone uploaded as their avatar: a small square JPEG the app has already cropped and shrunk.
-- users.avatar is 'photo' while it is in use. The version changes with every upload, so copies can be cached.
ALTER TABLE users ADD COLUMN IF NOT EXISTS avatar_photo bytea;
ALTER TABLE users ADD COLUMN IF NOT EXISTS avatar_photo_version integer NOT NULL DEFAULT 0;
-- Where to fetch each person's photo, as it was when they started or joined the reading.
ALTER TABLE pair_readings ADD COLUMN IF NOT EXISTS inviter_photo text;
ALTER TABLE pair_readings ADD COLUMN IF NOT EXISTS friend_photo text;
`;

export interface Store {
  /** The connection pool, once the tables exist. Rejects while the database can't be reached. */
  ready(): Promise<pg.Pool>;
  close(): Promise<void>;
}

/**
 * Opens a pool on `url`. Nothing connects until the first `ready()`, and a failed attempt is retried on the
 * next call, so a database that is briefly down doesn't stop the server from starting.
 */
export function openStore(url: string): Store {
  const pool = new pg.Pool({ connectionString: url, max: 10, idleTimeoutMillis: 30_000, connectionTimeoutMillis: 5_000 });
  // An idle connection dropping (database restart) must not crash the process.
  pool.on("error", (err) => console.error("Database connection lost:", err.message));

  let prepared: Promise<pg.Pool> | null = null;
  return {
    ready() {
      prepared ??= pool.query(SCHEMA).then(
        () => pool,
        (err) => {
          prepared = null;
          throw err;
        },
      );
      return prepared;
    },
    close: () => pool.end(),
  };
}
