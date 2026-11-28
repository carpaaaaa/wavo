// Il registro di una playlist a più mani: chi ha aggiunto, tolto o spostato brani, chi è entrato o uscito. Lo riempiono
// le funzioni di src/playlists.js dopo ogni modifica, ma solo se la playlist ha collaboratori: una playlist che è di
// una persona sola non scrive niente in più (un'importazione da 500 brani resta una scrittura sola).
//
// - Più azioni uguali della stessa persona a breve distanza (10 minuti) sono una riga sola: «Ben ha aggiunto 3 brani».
//   Si unisce solo all'ultima riga della playlist; se nel frattempo ha agito un altro, si comincia una riga nuova.
// - Si tengono le ultime 200 righe: si taglia quando ne nasce una nuova, non quando se ne unisce una.
// - Lo vedono solo il proprietario e i collaboratori, anche se la playlist è pubblica: dentro ci sono chi entra ed esce.
// - Scrivere nel registro non può far fallire la modifica: un errore qui finisce nei log e basta.

import { json, forbidden, decodeCursor, pageLimit, page } from './http.js';
import { compactFrom, U_COLUMNS } from './users.js';
import { load } from './playlists.js';

export const ACTIVITY_KEEP = 200;
export const MERGE_WINDOW_MS = 10 * 60_000;
// Quali tipi si uniscono: join e leave sono fatti di una persona sola e restano righe a sé.
const MERGEABLE = new Set(['add', 'remove', 'move']);
const SAMPLE = 3;

function brief(trackJson) {
  let track = {};
  try {
    track = typeof trackJson === 'string' ? JSON.parse(trackJson) : (trackJson ?? {});
  } catch {}
  const clip = (text) => (typeof text === 'string' ? text.slice(0, 100) : '');
  return { key: clip(track.key), title: clip(track.title), artist: clip(track.artists?.[0]?.name) };
}

/** I brani di un elenco di istantanee (già in JSON), nella forma corta che sta nel registro. */
export const briefs = (tracks) => tracks.slice(0, SAMPLE).map(brief);

/**
 * Scrive un fatto nel registro di `row` (la riga di playlists.js con collab_count). `event`:
 * { kind: add|remove|move|join|leave, count?, tracks?: [istantanea JSON], subject?: id di chi è entrato o uscito }.
 * Non solleva mai.
 */
export async function logActivity(c, row, event) {
  try {
    const linked = event.kind === 'join' || event.kind === 'leave';
    if (!linked && !row.collab_count) return;
    const now = c.now;
    const count = event.count ?? 1;
    const sample = briefs(event.tracks ?? []);
    const latest = await c.db
      .prepare('SELECT seq, actor_id, kind, data, updated_at FROM playlist_activity WHERE playlist_id = ?1 ORDER BY seq DESC LIMIT 1')
      .bind(row.id)
      .first();
    if (
      latest && MERGEABLE.has(event.kind) && latest.kind === event.kind && latest.actor_id === c.me.id &&
      now >= latest.updated_at && now - latest.updated_at <= MERGE_WINDOW_MS
    ) {
      let data = {};
      try {
        data = JSON.parse(latest.data);
      } catch {}
      data.count = (data.count ?? 0) + count;
      data.tracks = [...(data.tracks ?? []), ...sample].slice(0, SAMPLE);
      await c.db
        .prepare('UPDATE playlist_activity SET data = ?3, updated_at = ?4 WHERE playlist_id = ?1 AND seq = ?2')
        .bind(row.id, latest.seq, JSON.stringify(data), now)
        .run();
      return;
    }
    await c.db.batch([
      c.db
        .prepare(
          `INSERT INTO playlist_activity (playlist_id, seq, actor_id, kind, subject_id, data, created_at, updated_at)
           VALUES (?1, (SELECT coalesce(max(seq), 0) + 1 FROM playlist_activity WHERE playlist_id = ?1), ?2, ?3, ?4, ?5, ?6, ?6)`,
        )
        .bind(row.id, c.me.id, event.kind, event.subject ?? null, JSON.stringify({ count, tracks: sample }), now),
      // Nelle ultime 200: tutto quello che sta più di 200 posti dietro all'ultima riga va via.
      c.db
        .prepare(`DELETE FROM playlist_activity WHERE playlist_id = ?1 AND seq <= (SELECT max(seq) FROM playlist_activity WHERE playlist_id = ?1) - ?2`)
        .bind(row.id, ACTIVITY_KEEP),
    ]);
  } catch (err) {
    console.error('registro della playlist: scrittura fallita', String(err?.message || err));
  }
}

// GET /v1/playlists/:id/activity: dal fatto più recente, a pagine. Solo proprietario e collaboratori.
export async function listActivity(c, rawId) {
  const row = await load(c, rawId);
  if (row.role !== 'owner' && row.role !== 'collaborator') forbidden('Only the owner and the collaborators can see the activity of a playlist.');
  const limit = pageLimit(c.url, 50, 100);
  const cursor = decodeCursor(c.url, 1);
  const { results } = await c.db
    .prepare(
      `SELECT a.seq, a.kind, a.data, a.created_at, a.updated_at, ${U_COLUMNS},
         s.id AS s_id, s.handle AS s_handle, s.display_name AS s_display_name, s.avatar AS s_avatar, s.accent AS s_accent
       FROM playlist_activity a
         LEFT JOIN users u ON u.id = a.actor_id
         LEFT JOIN users s ON s.id = a.subject_id
       WHERE a.playlist_id = ?1 AND (?2 IS NULL OR a.seq < ?2)
       ORDER BY a.seq DESC LIMIT ?3`,
    )
    .bind(row.id, cursor?.[0] ?? null, limit + 1)
    .all();
  const { items, next_cursor } = page(results, limit, (r) => [r.seq]);
  return json({
    items: items.map((r) => {
      let data = {};
      try {
        data = JSON.parse(r.data);
      } catch {}
      return {
        id: r.seq,
        kind: r.kind,
        user: compactFrom(r),
        target: compactFrom({ u_id: r.s_id, u_handle: r.s_handle, u_display_name: r.s_display_name, u_avatar: r.s_avatar, u_accent: r.s_accent }),
        count: data.count ?? 1,
        tracks: data.tracks ?? [],
        created_at: r.created_at,
        updated_at: r.updated_at,
      };
    }),
    next_cursor,
  });
}
