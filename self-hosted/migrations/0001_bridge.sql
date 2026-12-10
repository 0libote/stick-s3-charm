CREATE TABLE pairing_codes (
  hash TEXT PRIMARY KEY,
  expires INTEGER NOT NULL
);
CREATE TABLE devices (
  id TEXT PRIMARY KEY,
  token_hash TEXT NOT NULL UNIQUE
);
CREATE TABLE subscription (
  owner TEXT PRIMARY KEY,
  id TEXT NOT NULL,
  callback_url TEXT NOT NULL,
  secret TEXT NOT NULL,
  expiry INTEGER NOT NULL
);
CREATE TABLE requests (
  id TEXT PRIMARY KEY,
  device_id TEXT NOT NULL,
  body_hash TEXT NOT NULL,
  transcript TEXT,
  created INTEGER NOT NULL,
  expires INTEGER NOT NULL,
  next_attempt INTEGER NOT NULL,
  attempts INTEGER NOT NULL DEFAULT 0,
  state TEXT NOT NULL CHECK (state IN ('queued', 'delivered', 'failed')),
  lease TEXT,
  subscription_id TEXT
);
CREATE INDEX requests_ready ON requests(state, next_attempt);
CREATE INDEX requests_device ON requests(device_id);
