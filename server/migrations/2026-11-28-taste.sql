-- I gusti di ascolto condivisi, facoltativi (28 novembre 2026): l'impostazione e la sintesi, per i database nati prima.
-- npx wrangler d1 execute player --remote --config wrangler.produzione.jsonc --file migrations/2026-11-28-taste.sql
ALTER TABLE users ADD COLUMN share_taste INTEGER NOT NULL DEFAULT 0;
ALTER TABLE users ADD COLUMN taste TEXT;
