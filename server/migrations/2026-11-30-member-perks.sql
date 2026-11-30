-- I bonus dei membri (30 novembre 2026): il bordo della scheda del profilo e le stanze col titolo nei consigliati,
-- vedi src/perks.js e src/jams.js. Le colonne nuove si aggiungono una volta sola; l'indice è lo stesso di schema.sql.
-- Da eseguire PRIMA di pubblicare il Worker nuovo: le sue SELECT del registro delle stanze nominano le colonne.
-- npx wrangler d1 execute player --remote --config wrangler.produzione.jsonc --file migrations/2026-11-30-member-perks.sql
--
-- ATTENZIONE: gli ALTER TABLE qui sotto non si possono rilanciare (SQLite non ha ADD COLUMN IF NOT EXISTS: la seconda
-- volta rispondono «duplicate column name»). Se uno fallisce a metà file, quelli prima sono già applicati e quelli dopo
-- no: eseguire i rimanenti uno per volta (--command "ALTER TABLE ..."), saltando quelli già applicati
-- (si vedono con --command "PRAGMA table_info(jams)" e "PRAGMA table_info(users)"), poi il CREATE INDEX.
ALTER TABLE users ADD COLUMN plate TEXT;
ALTER TABLE jams ADD COLUMN title TEXT;
ALTER TABLE jams ADD COLUMN description TEXT NOT NULL DEFAULT '';
ALTER TABLE jams ADD COLUMN public INTEGER NOT NULL DEFAULT 0;

CREATE INDEX IF NOT EXISTS jams_public ON jams (created_at) WHERE public = 1;
