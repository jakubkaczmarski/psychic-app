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
