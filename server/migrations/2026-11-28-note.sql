-- La nota veloce sopra la foto (28 novembre 2026): JSON { text, expires_at, created_at }, dura 24 ore.
-- Da eseguire PRIMA di pubblicare il Worker nuovo: le sue SELECT di amici e ascolti nominano la colonna.
-- npx wrangler d1 execute player --remote --config wrangler.produzione.jsonc --file migrations/2026-11-28-note.sql
ALTER TABLE users ADD COLUMN note TEXT;
