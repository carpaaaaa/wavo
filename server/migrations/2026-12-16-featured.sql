-- Brani in evidenza caricati su Wavo (16 dicembre 2026): stessa tabella di schema.sql.
-- npx wrangler d1 execute player --remote --config wrangler.produzione.jsonc --file migrations/2026-12-16-featured.sql
CREATE TABLE IF NOT EXISTS featured_tracks (
  id          TEXT PRIMARY KEY,
  title       TEXT NOT NULL,
  artists     TEXT NOT NULL,
  album       TEXT,
  duration_ms INTEGER NOT NULL,
  explicit    INTEGER NOT NULL DEFAULT 0,
  audio_key   TEXT NOT NULL,
  audio_type  TEXT NOT NULL,
  cover_key   TEXT,
  rank        INTEGER,
  created_at  INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS featured_tracks_rank ON featured_tracks (rank);
