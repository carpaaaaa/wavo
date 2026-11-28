-- Anteprime dei link del profilo (28 novembre 2026): la cache di YouTube, Spotify e SoundCloud, vedi src/links.js.
-- npx wrangler d1 execute player --remote --config wrangler.produzione.jsonc --file migrations/2026-11-28-link-previews.sql
CREATE TABLE IF NOT EXISTS link_previews (
  key        TEXT PRIMARY KEY,
  provider   TEXT NOT NULL,
  url        TEXT NOT NULL,
  status     TEXT NOT NULL CHECK (status IN ('ok', 'gone', 'error')),
  title      TEXT,
  author     TEXT,
  thumbnail  TEXT,
  fetched_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS link_previews_fetched ON link_previews (fetched_at);
