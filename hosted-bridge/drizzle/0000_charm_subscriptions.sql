CREATE TABLE subscriptions (
  id TEXT PRIMARY KEY,
  owner TEXT NOT NULL,
  callback_url TEXT NOT NULL,
  secret TEXT NOT NULL,
  expiry TEXT NOT NULL
);
