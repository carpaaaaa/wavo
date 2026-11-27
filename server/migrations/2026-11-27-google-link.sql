-- Collegare Google a un account già aperto (27 novembre 2026): il biglietto porta l'account Google letto al ritorno.
-- npx wrangler d1 execute player --remote --config wrangler.produzione.jsonc --file migrations/2026-11-27-google-link.sql
ALTER TABLE auth_tickets ADD COLUMN google_sub TEXT;
