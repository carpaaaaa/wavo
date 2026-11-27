// Ogni quanto l'app parla col server: è la voce che costa di più quando le persone sono tante. I tempi li decide il
// server e l'app li legge a ogni controllo (GET /v1/me/pulse), così si possono allungare senza un'app nuova se Wavo
// cresce di colpo: basta cambiare PULSE_SECONDS e PRESENCE_SECONDS e ripubblicare.
//
// PULSE_SECONDS: ogni quanto l'app, con la finestra davanti, chiede inviti, notifiche e amici in ascolto (di base 120).
// PRESENCE_SECONDS: ogni quanto, mentre suona e non cambia niente, dice al server che sta ancora suonando (di base 300).
// I cambi di brano, pausa e salto arrivano subito, a parte.

const bounded = (value, fallback, min, max) => {
  const n = Number.parseInt(value ?? '', 10);
  return Number.isFinite(n) ? Math.min(max, Math.max(min, n)) : fallback;
};

export const pulseSeconds = (env) => bounded(env?.PULSE_SECONDS, 120, 20, 900);
export const presenceSeconds = (env) => bounded(env?.PRESENCE_SECONDS, 300, 30, 600);

// Quanto tempo può accreditare una chiamata di presenza: un intervallo e un minuto di margine. Chi smette di chiamare
// smette di contare (con 30 secondi di cadenza sono i 90 secondi di sempre).
export const creditCapMs = (env) => (presenceSeconds(env) + 60) * 1000;

// Fino a quando l'ultimo aggiornamento vale «sta ascoltando»: un intervallo e un minuto, mai meno di 2 minuti.
export const presenceFreshMs = (env) => Math.max(120, presenceSeconds(env) + 60) * 1000;

export const cadence = (env) => ({ pulse_seconds: pulseSeconds(env), presence_seconds: presenceSeconds(env) });
