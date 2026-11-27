// L'ora di una richiesta e i giorni e le stagioni che ne derivano. Giorni e stagioni sono in UTC: una stagione è
// un mese di calendario, "2026-11".

/**
 * L'istante a cui «succede» una richiesta. È l'ora vera; solo se la variabile TEST_CLOCK vale "1" (mai in
 * produzione) l'intestazione X-Test-Now la sostituisce, così i test attraversano la fine di un mese.
 */
export function requestNow(request, env) {
  if (env.TEST_CLOCK === '1') {
    const raw = request.headers.get('x-test-now');
    const n = Number(raw);
    if (raw && Number.isFinite(n) && n > 0) return Math.floor(n);
  }
  return Date.now();
}

export const DAY_RE = /^\d{4}-\d{2}-\d{2}$/;
export const SEASON_RE = /^\d{4}-(0[1-9]|1[0-2])$/;

/** "2026-11-27" */
export const dayOf = (ms) => new Date(ms).toISOString().slice(0, 10);
/** "2026-11" */
export const seasonOf = (ms) => new Date(ms).toISOString().slice(0, 7);

export const dayStart = (day) => Date.parse(`${day}T00:00:00Z`);
export const previousDay = (day) => dayOf(dayStart(day) - 86_400_000);

/** Inizio e fine (esclusa) di una stagione, in millisecondi. */
export function seasonBounds(id) {
  const [year, month] = id.split('-').map(Number);
  return { starts_at: Date.UTC(year, month - 1, 1), ends_at: Date.UTC(year, month, 1) };
}
