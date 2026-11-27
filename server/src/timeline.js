// Il tempo di una stanza. `current` è { item_id, position_ms, at, playing }: la posizione era `position_ms`
// all'istante `at` del server. Da qui ogni client calcola dove deve essere adesso; il server è l'unica fonte.
// Funzioni pure, senza orologio: l'istante arriva sempre da fuori.

/** La durata che il server conosce di un elemento della coda (dall'istantanea), o null se non la sa. */
export function durationOf(item) {
  const d = item?.track?.duration_ms;
  return Number.isFinite(d) && d > 0 ? d : null;
}

/** Dove è arrivata la riproduzione all'istante `now`, senza mai uscire dal brano. */
export function positionAt(current, duration, now) {
  if (!current) return 0;
  const raw = current.playing ? current.position_ms + (now - current.at) : current.position_ms;
  return Math.max(0, Math.round(duration == null ? raw : Math.min(raw, duration)));
}

/** L'istante in cui il brano in corso finisce, o null se è fermo o se la durata non si sa. */
export function endsAt(current, duration) {
  return current?.playing && duration != null ? current.at + (duration - current.position_ms) : null;
}

/**
 * Porta `room.current` a com'è davvero all'istante `now`: se il brano in corso doveva essere già finito passa al
 * successivo, che parte nell'istante esatto in cui è finito quello prima (anche più brani di fila). Finita la coda
 * si ferma in fondo all'ultimo. Senza durata non avanza da solo: serve uno skip. Restituisce true se è cambiato.
 */
export function settle(room, queue, now) {
  let changed = false;
  for (;;) {
    const current = room.current;
    if (!current) break;
    const index = queue.findIndex((item) => item.id === current.item_id);
    if (index < 0) {
      room.current = null;
      changed = true;
      break;
    }
    const duration = durationOf(queue[index]);
    const end = endsAt(current, duration);
    if (end == null || now < end) break;
    const next = queue[index + 1];
    room.current = next
      ? { item_id: next.id, position_ms: 0, at: end, playing: true }
      : { item_id: current.item_id, position_ms: duration, at: end, playing: false };
    changed = true;
  }
  return changed;
}
