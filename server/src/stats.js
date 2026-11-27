// Tempo di ascolto. Lo accredita il server, non lo dichiara il client: PUT /v1/me/presence arriva a intervalli
// regolari mentre qualcosa suona (ogni PRESENCE_SECONDS, src/cadence.js), e a ogni chiamata, se quella di prima diceva
// che stava suonando, si conta il tempo passato da allora, al massimo un intervallo e un minuto (creditCapMs). Un orologio solo per account: più
// dispositivi insieme non si sommano. Il tempo si conta anche con la condivisione spenta o in sessione privata
// (allora resta solo il tempo, mai il brano).

import { json, notFound } from './http.js';
import { dayOf, seasonOf, previousDay } from './clock.js';
import { award, MINUTES_BADGES, STREAK_BADGES } from './badges.js';
import { creditCapMs } from './cadence.js';

// Un giorno conta per la serie da 10 minuti in su.
export const STREAK_DAY_SECONDS = 10 * 60;
const DEFAULT_DAILY_CAP_HOURS = 12;
const STATS_DAYS = 30;

/** Secondi al giorno che contano per la classifica: la variabile LEADERBOARD_DAILY_CAP_HOURS, di base 12 ore. */
export function dailyCapSeconds(env) {
  const hours = Number(env?.LEADERBOARD_DAILY_CAP_HOURS);
  return Math.round((env?.LEADERBOARD_DAILY_CAP_HOURS != null && env.LEADERBOARD_DAILY_CAP_HOURS !== '' && hours > 0 && hours <= 24 ? hours : DEFAULT_DAILY_CAP_HOURS) * 3600);
}

/**
 * Segna una chiamata nell'orologio dell'account e accredita il tempo passato dalla precedente, se allora stava
 * suonando. `playing`: cosa dice questa chiamata. Tutto parte da una sola istruzione che legge il valore di prima
 * e scrive quello nuovo insieme: due chiamate in parallelo non contano due volte lo stesso tempo.
 */
export async function creditListening(c, playing) {
  const now = c.now;
  const userId = c.me.id;
  // I millisecondi che non fanno un secondo intero restano in carry_ms per la chiamata dopo.
  // CAST: i numeri arrivano al database con la virgola, e una divisione con la virgola non butta via il resto.
  const elapsed = 'CAST(min(max(?2 - user_stats.last_at, 0), ?4) AS INTEGER)';
  const clock = await c.db
    .prepare(
      `INSERT INTO user_stats (user_id, last_at, playing) VALUES (?1, ?2, ?3)
       ON CONFLICT (user_id) DO UPDATE SET
         credit = CASE WHEN user_stats.playing = 1 THEN (user_stats.carry_ms + ${elapsed}) / 1000 ELSE 0 END,
         carry_ms = CASE WHEN user_stats.playing = 1 THEN (user_stats.carry_ms + ${elapsed}) % 1000 ELSE user_stats.carry_ms END,
         total_seconds = user_stats.total_seconds + CASE WHEN user_stats.playing = 1 THEN (user_stats.carry_ms + ${elapsed}) / 1000 ELSE 0 END,
         last_at = ?2, playing = ?3
       RETURNING credit, total_seconds`,
    )
    .bind(userId, now, playing ? 1 : 0, creditCapMs(c.env))
    .first();
  const credit = clock?.credit ?? 0;
  if (credit <= 0) return;

  const day = dayOf(now);
  const season = seasonOf(now);
  const cap = dailyCapSeconds(c.env);
  // Quanto di questo accredito vale in classifica: quello che sta ancora sotto il tetto del giorno. Si legge dopo
  // aver aggiornato il giorno, nella stessa transazione.
  const counted = `(SELECT min(?3, max(0, ?5 - (d.seconds - ?3))) FROM listen_days d WHERE d.user_id = ?1 AND d.day = ?6)`;
  const [days] = await c.db.batch([
    c.db
      .prepare(
        `INSERT INTO listen_days (user_id, day, seconds) VALUES (?1, ?2, ?3)
         ON CONFLICT (user_id, day) DO UPDATE SET seconds = seconds + ?3 RETURNING seconds`,
      )
      .bind(userId, day, credit),
    c.db
      .prepare(
        `INSERT INTO listen_seasons (season, user_id, seconds, counted_seconds, reached_at) VALUES (?2, ?1, ?3, ${counted}, ?4)
         ON CONFLICT (season, user_id) DO UPDATE SET
           seconds = seconds + ?3,
           reached_at = CASE WHEN ${counted} > 0 THEN ?4 ELSE reached_at END,
           counted_seconds = counted_seconds + ${counted}`,
      )
      .bind(userId, season, credit, now, cap, day),
  ]);

  // Minuti ascoltati in tutto: il badge arriva quando il totale passa la soglia.
  const before = clock.total_seconds - credit;
  for (const [badge, minutes] of MINUTES_BADGES) {
    if (before < minutes * 60 && clock.total_seconds >= minutes * 60) await award(c.db, userId, badge, now);
  }

  // Serie di giorni: quando oggi arriva a 10 minuti, la serie cresce se ieri aveva contato, altrimenti riparte da 1.
  const today = days.results[0]?.seconds ?? 0;
  if (today - credit < STREAK_DAY_SECONDS && today >= STREAK_DAY_SECONDS) {
    const next = `CASE WHEN streak_day = ?3 THEN streak_days + 1 WHEN streak_day = ?2 THEN streak_days ELSE 1 END`;
    const row = await c.db
      .prepare(
        `UPDATE user_stats SET best_streak_days = max(best_streak_days, ${next}), streak_days = ${next}, streak_day = ?2
         WHERE user_id = ?1 RETURNING streak_days`,
      )
      .bind(userId, day, previousDay(day))
      .first();
    for (const [badge, length] of STREAK_BADGES) {
      if ((row?.streak_days ?? 0) >= length) await award(c.db, userId, badge, now);
    }
  }
}

// La serie in corso: vale se l'ultimo giorno contato è oggi o ieri (oggi può ancora arrivare a 10 minuti).
function currentStreak(stats, today) {
  if (!stats?.streak_day) return 0;
  return stats.streak_day === today || stats.streak_day === previousDay(today) ? stats.streak_days : 0;
}

/** La posizione di un account nella classifica di una stagione, o null se non c'è (non partecipa, o zero secondi). */
export async function rankIn(db, season, userId) {
  const mine = await db
    .prepare(
      `SELECT ls.counted_seconds, ls.reached_at FROM listen_seasons ls JOIN users u ON u.id = ls.user_id
       WHERE ls.season = ?1 AND ls.user_id = ?2 AND u.leaderboard = 1 AND ls.counted_seconds > 0`,
    )
    .bind(season, userId)
    .first();
  if (!mine) return null;
  // Davanti c'è chi ha più secondi; a parità chi c'è arrivato prima.
  const ahead = await db
    .prepare(
      `SELECT count(*) AS n FROM listen_seasons o JOIN users u ON u.id = o.user_id
       WHERE o.season = ?1 AND u.leaderboard = 1
         AND (o.counted_seconds > ?2 OR (o.counted_seconds = ?2 AND (o.reached_at < ?3 OR (o.reached_at = ?3 AND o.user_id < ?4))))`,
    )
    .bind(season, mine.counted_seconds, mine.reached_at, userId)
    .first();
  return ahead.n + 1;
}

// GET /v1/me/stats: i propri numeri, sempre, anche per chi non sta in classifica.
export async function getMyStats(c) {
  const now = c.now;
  const today = dayOf(now);
  const season = seasonOf(now);
  const first = dayOf(now - (STATS_DAYS - 1) * 86_400_000);
  const [stats, mine, days, top] = await c.db.batch([
    c.db.prepare('SELECT total_seconds, streak_days, best_streak_days, streak_day, rooms_hosted FROM user_stats WHERE user_id = ?1').bind(c.me.id),
    c.db.prepare('SELECT seconds, counted_seconds FROM listen_seasons WHERE season = ?1 AND user_id = ?2').bind(season, c.me.id),
    c.db.prepare('SELECT day, seconds FROM listen_days WHERE user_id = ?1 AND day >= ?2 AND day <= ?3').bind(c.me.id, first, today),
    c.db.prepare("SELECT max(followers) AS n FROM playlists WHERE owner_id = ?1 AND visibility = 'public'").bind(c.me.id),
  ]);
  const row = stats.results[0] ?? null;
  const byDay = new Map(days.results.map((d) => [d.day, d.seconds]));
  return json({
    total_seconds: row?.total_seconds ?? 0,
    season: {
      id: season,
      seconds: mine.results[0]?.seconds ?? 0,
      counted_seconds: mine.results[0]?.counted_seconds ?? 0,
      rank: await rankIn(c.db, season, c.me.id),
    },
    streak_days: currentStreak(row, today),
    best_streak_days: row?.best_streak_days ?? 0,
    // Per l'avanzamento dei badge a livelli: le stanze ospitate con almeno 3 persone (host) e le persone che seguono
    // la mia playlist pubblica più seguita (curator).
    rooms_hosted: row?.rooms_hosted ?? 0,
    top_playlist_followers: top.results[0]?.n ?? 0,
    // Gli ultimi 30 giorni, dal più vecchio a oggi, anche quelli a zero.
    days: Array.from({ length: STATS_DAYS }, (_, i) => {
      const day = dayOf(now - (STATS_DAYS - 1 - i) * 86_400_000);
      return { day, seconds: byDay.get(day) ?? 0 };
    }),
  });
}

// GET /v1/users/<handle>/stats: la parte pubblica. Chi ha spento la classifica non mostra numeri a nessuno.
export async function getUserStats(c, user) {
  if (!user) notFound('No one has this handle.');
  const season = seasonOf(c.now);
  if (!user.leaderboard) return json({ total_hours: null, season: { id: season, rank: null } });
  const row = await c.db.prepare('SELECT total_seconds FROM user_stats WHERE user_id = ?1').bind(user.id).first();
  return json({
    total_hours: Math.floor((row?.total_seconds ?? 0) / 3600),
    season: { id: season, rank: await rankIn(c.db, season, user.id) },
  });
}
