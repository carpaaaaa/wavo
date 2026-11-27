// Libreria: brani piaciuti, album salvati, artisti seguiti. Una riga per cosa, con la sua istantanea.
// Le cose tolte restano come segnaposto (removed) per 90 giorni: chi chiede «cosa è cambiato da» lo viene a sapere.

import { fail, json, noContent, readJson, invalid, decodeCursor, pageLimit, sinceParam, page, MAX_BULK_BODY } from './http.js';
import { checkSnapshot, checkKey, jsonChunks, KINDS } from './tracks.js';
import { award } from './badges.js';

export const MAX_LIBRARY = 50_000;
const MAX_IMPORT = 500;
export const TOMBSTONE_KEEP_MS = 90 * 86_400_000;

function checkKind(kind) {
  if (!KINDS.includes(kind)) invalid('kind', `kind must be one of: ${KINDS.join(', ')}.`);
  return kind;
}

function entryJson(row) {
  if (row.removed) return { kind: row.kind, key: row.key, removed: true, updated_at: row.updated_at };
  return { kind: row.kind, key: row.key, snapshot: JSON.parse(row.data), added_at: row.added_at, updated_at: row.updated_at };
}

// Senza `since`: tutto quello che c'è. Con `since`: quello che è cambiato dopo, comprese le cose tolte.
// In ordine di modifica, così l'ultimo updated_at ricevuto è il prossimo `since`.
export async function listLibrary(c) {
  const kind = c.url.searchParams.get('kind');
  if (kind != null) checkKind(kind);
  const since = sinceParam(c.url);
  const limit = pageLimit(c.url, 500, 1000);
  const cursor = decodeCursor(c.url, 3);
  const { results } = await c.db
    .prepare(
      `SELECT kind, key, data, added_at, updated_at, removed FROM library
       WHERE user_id = ?1 AND (?2 IS NULL OR kind = ?2)
         AND (CASE WHEN ?3 IS NULL THEN removed = 0 ELSE updated_at > ?3 END)
         AND (?4 IS NULL OR (updated_at, kind, key) > (?4, ?5, ?6))
       ORDER BY updated_at, kind, key LIMIT ?7`,
    )
    .bind(c.me.id, kind, since, cursor?.[0] ?? null, cursor?.[1] ?? null, cursor?.[2] ?? null, limit + 1)
    .all();
  const { items, next_cursor } = page(results, limit, (row) => [row.updated_at, row.kind, row.key]);
  return json({ items: items.map(entryJson), next_cursor });
}

const liveCount = async (db, userId) => (await db.prepare('SELECT count(*) AS n FROM library WHERE user_id = ?1 AND removed = 0').bind(userId).first()).n;
const libraryFull = () => fail(403, 'library_full', `Limit reached: at most ${MAX_LIBRARY} things in the library.`);

export async function putLibrary(c, rawKind, rawKey) {
  const kind = checkKind(rawKind);
  const key = checkKey(rawKey);
  const body = await readJson(c.request);
  const data = checkSnapshot(body, kind);
  if (body.key !== key) invalid('key', 'The snapshot key must be the key in the address.');
  const now = Date.now();
  const existing = await c.db.prepare('SELECT removed FROM library WHERE user_id = ?1 AND kind = ?2 AND key = ?3').bind(c.me.id, kind, key).first();
  if ((!existing || existing.removed) && (await liveCount(c.db, c.me.id)) >= MAX_LIBRARY) libraryFull();
  // Rimessa dopo essere stata tolta vale come aggiunta adesso; aggiornata (un'istantanea più ricca) resta dov'era.
  const row = await c.db
    .prepare(
      `INSERT INTO library (user_id, kind, key, data, added_at, updated_at, removed) VALUES (?1, ?2, ?3, ?4, ?5, ?5, 0)
       ON CONFLICT (user_id, kind, key) DO UPDATE SET
         data = ?4, updated_at = ?5, removed = 0,
         added_at = CASE WHEN library.removed = 1 THEN ?5 ELSE library.added_at END
       RETURNING kind, key, data, added_at, updated_at, removed`,
    )
    .bind(c.me.id, kind, key, data, now)
    .first();
  return json(entryJson(row));
}

export async function deleteLibrary(c, rawKind, rawKey) {
  const kind = checkKind(rawKind);
  const key = checkKey(rawKey);
  await c.db
    .prepare(`UPDATE library SET removed = 1, data = '{}', updated_at = ?4 WHERE user_id = ?1 AND kind = ?2 AND key = ?3 AND removed = 0`)
    .bind(c.me.id, kind, key, Date.now())
    .run();
  return noContent();
}

// Fino a 500 istantanee insieme, per portare la libreria da un altro servizio: { tracks?, albums?, artists? }.
// Quello che c'è già resta com'è (non torna in cima); l'ordine dell'elenco si conserva, l'ultima è la più recente.
export async function importLibrary(c) {
  const body = await readJson(c.request, MAX_BULK_BODY);
  const rows = new Map();
  for (const [field, kind] of [['tracks', 'track'], ['albums', 'album'], ['artists', 'artist']]) {
    if (body[field] == null) continue;
    if (!Array.isArray(body[field])) invalid(field, `${field} must be a list of snapshots.`);
    for (const snapshot of body[field]) rows.set(`${kind}\n${snapshot?.key}`, { k: kind, key: snapshot?.key, d: checkSnapshot(snapshot, kind) });
  }
  if (rows.size > MAX_IMPORT) fail(400, 'too_many', `At most ${MAX_IMPORT} snapshots per request: split the import into several calls.`);
  if (rows.size === 0) return json({ added: 0 });

  const now = Date.now();
  const list = [...rows.values()];
  list.forEach((row, i) => {
    row.a = now - (list.length - 1 - i);
  });
  const chunks = jsonChunks(list);
  // Quante sono nuove davvero: quelle già in libreria non contano verso il limite.
  let fresh = 0;
  for (const chunk of chunks) {
    const row = await c.db
      .prepare(
        `SELECT count(*) AS n FROM json_each(?2) j WHERE NOT EXISTS (
           SELECT 1 FROM library l WHERE l.user_id = ?1 AND l.kind = json_extract(j.value, '$.k')
             AND l.key = json_extract(j.value, '$.key') AND l.removed = 0)`,
      )
      .bind(c.me.id, chunk)
      .first();
    fresh += row.n;
  }
  if (fresh && (await liveCount(c.db, c.me.id)) + fresh > MAX_LIBRARY) libraryFull();
  await c.db.batch(
    chunks.map((chunk) =>
      c.db
        .prepare(
          `INSERT INTO library (user_id, kind, key, data, added_at, updated_at, removed)
           SELECT ?1, json_extract(value, '$.k'), json_extract(value, '$.key'), json_extract(value, '$.d'), json_extract(value, '$.a'), ?3, 0
           FROM json_each(?2) WHERE true
           ON CONFLICT (user_id, kind, key) DO UPDATE SET
             data = excluded.data, added_at = excluded.added_at, updated_at = excluded.updated_at, removed = 0
           WHERE library.removed = 1`,
        )
        .bind(c.me.id, chunk, now),
    ),
  );
  // Chi porta qui la sua libreria da un altro posto riceve il badge, la prima volta.
  await award(c.db, c.me.id, 'mover', now);
  return json({ added: fresh });
}
