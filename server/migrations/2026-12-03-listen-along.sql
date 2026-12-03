-- Ascoltare la sessione di qualcuno, chi ti sta ascoltando, gusti visibili a tutti (3 dicembre 2026).
-- npx wrangler d1 execute player --remote --config wrangler.produzione.jsonc --file migrations/2026-12-03-listen-along.sql
-- Le colonne nuove di users si aggiungono una volta sola; la tabella e gli indici sono gli stessi di schema.sql.
ALTER TABLE users ADD COLUMN listen_along TEXT NOT NULL DEFAULT 'friends';
ALTER TABLE users ADD COLUMN taste_audience TEXT NOT NULL DEFAULT 'friends';

CREATE TABLE IF NOT EXISTS listeners (
  host_id     TEXT NOT NULL,
  listener_id TEXT NOT NULL,
  started_at  INTEGER NOT NULL,
  seen_at     INTEGER NOT NULL,
  PRIMARY KEY (host_id, listener_id)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS listeners_listener ON listeners (listener_id);
CREATE INDEX IF NOT EXISTS listeners_seen ON listeners (seen_at);
