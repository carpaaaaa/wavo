-- Accesso con Google (27 novembre 2026): la colonna per i database nati prima. Poi schema.sql crea l'indice unico.
-- npx wrangler d1 execute player --remote --config wrangler.produzione.jsonc --file migrations/2026-11-27-google.sql
ALTER TABLE users ADD COLUMN google_sub TEXT;
