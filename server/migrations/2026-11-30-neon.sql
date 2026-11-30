-- Il neon rosso al posto di Dither (30 novembre 2026, tavola design/tavola-neon): lo stile dei membri «dither» ora si
-- chiama «neon», per il bordo della scheda (users.plate, JSON { style }) e per l'anello della foto (users.avatar_ring,
-- JSON { color, style, decoration? }). Nessun'altra tabella salva questi stili.
-- Il Worker nuovo legge già dither come neon e salva neon anche quando un client di prima manda dither: qui si
-- riscrive solo quello che è già salvato. Da eseguire DOPO aver pubblicato il Worker nuovo: quello di prima non conosce
-- neon (il bordo sparirebbe e l'anello uscirebbe con uno stile che le app non disegnano).
-- Si può rilanciare quante volte si vuole: la seconda volta non trova più niente da cambiare.
-- npx wrangler d1 execute player --remote --config wrangler.produzione.jsonc --file migrations/2026-11-30-neon.sql
UPDATE users SET plate = json_set(plate, '$.style', 'neon')
  WHERE json_valid(plate) AND json_extract(plate, '$.style') = 'dither';
UPDATE users SET avatar_ring = json_set(avatar_ring, '$.style', 'neon')
  WHERE json_valid(avatar_ring) AND json_extract(avatar_ring, '$.style') = 'dither';
