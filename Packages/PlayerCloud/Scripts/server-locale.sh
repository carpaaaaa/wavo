#!/bin/zsh
# Accende e spegne il server vero in locale, per le prove di integrazione (LIVE_SERVER=1 swift test).
#
#   Scripts/server-locale.sh start     prepara il database e avvia il server su http://127.0.0.1:8787
#   Scripts/server-locale.sh stop      lo ferma e toglie tutto quello che ha creato
#   Scripts/server-locale.sh status    dice se sta girando
#   Scripts/server-locale.sh test      start, prove dal vivo (swift test --filter LiveServerTests), stop sempre
#
# Fa quello che fanno `npm run setup` e `npm run dev` del server (package.json), con gli stessi comandi wrangler ma
# non chiamandoli: i dati stanno in una cartella temporanea nuova a ogni avvio invece che in server/.wrangler/state,
# così si parte sempre da un database fresco con lo schema di oggi (lo schema cambia, un database vecchio no) e i
# limiti per rete non si accumulano fra una prova e l'altra. Allo stop la cartella si cancella.
# DEV_RETURN_CODES=1 fa tornare i codici nelle risposte: nessuna email parte davvero.
# TEST_CLOCK=1 lascia spostare l'ora di una richiesta con X-Test-Now: le prove contano il tempo di ascolto senza
# aspettarlo davvero. Solo qui, in locale: il server vero non lo ha mai.
set -uo pipefail

qui="${0:A:h}"
pacchetto="${qui:h}"
server="${qui}/../../../server"
server="${server:A}"
porta=8787
indirizzo="http://127.0.0.1:${porta}"
# Pid e percorso dei dati fuori dalla Scrivania: lì la sincronizzazione può rinominare i file («pid 2») e allora
# lo stop non troverebbe più il server da spegnere.
stato="${TMPDIR:-/tmp}"
stato="${stato%/}/playercloud-server-stato-${porta}"
# I registri restano nel pacchetto, accanto alla build: servono a capire una prova andata male.
registri="${pacchetto}/.build/server-locale"
tmp_wrangler="${server}/.wrangler/tmp"

in_ascolto() { lsof -nP -iTCP:${porta} -sTCP:LISTEN -t 2>/dev/null }
risponde() { curl -fsS -m 2 "${indirizzo}/v1/health" 2>/dev/null | grep -q '"ok":true' }

# Ferma un processo con tutti i suoi figli (npx avvia wrangler, wrangler avvia workerd).
ferma_albero() {
  local pid=$1 figlio
  for figlio in $(pgrep -P "$pid" 2>/dev/null); do ferma_albero "$figlio"; done
  kill "$pid" 2>/dev/null
}

uccidi_albero() {
  local pid=$1 figlio
  for figlio in $(pgrep -P "$pid" 2>/dev/null); do uccidi_albero "$figlio"; done
  kill -9 "$pid" 2>/dev/null
}

# Vero se quel processo è un nostro server: la sua riga di comando porta la cartella temporanea dei dati.
nostro() { ps -o command= -p "$1" 2>/dev/null | grep -q 'playercloud-server\.' }

avvia() {
  if [[ -f "${stato}/pid" ]] && kill -0 "$(cat "${stato}/pid")" 2>/dev/null; then
    echo "già acceso (pid $(cat "${stato}/pid")) su ${indirizzo}"
    return 0
  fi
  if [[ -n "$(in_ascolto)" ]]; then
    echo "la porta ${porta} è occupata da un altro processo: non avvio niente" >&2
    return 1
  fi
  [[ -f "${server}/package.json" ]] || { echo "server non trovato in ${server}" >&2; return 1 }

  mkdir -p "${stato}" "${registri}"
  # I file di stato del vecchio posto (anche le copie «pid 2» fatte dalla sincronizzazione) non servono più.
  rm -f "${registri}"/pid*(N) "${registri}"/dati*(N) "${registri}"/wrangler-nostra*(N)
  local dati
  dati=$(mktemp -d "${TMPDIR:-/tmp}/playercloud-server.XXXXXX")
  echo "${dati}" > "${stato}/dati"
  # .wrangler nel server si toglie allo stop solo se l'abbiamo creata noi; di tmp si toglie solo quello nato adesso.
  [[ -e "${server}/.wrangler" ]] && echo no > "${stato}/wrangler-nostra" || echo si > "${stato}/wrangler-nostra"
  ls -A "${tmp_wrangler}" 2>/dev/null > "${stato}/tmp-prima"

  cd "${server}" || return 1
  # I registri di wrangler vanno nella cartella dei dati: spariscono con lei.
  export WRANGLER_SEND_METRICS=false CI=1 WRANGLER_LOG_PATH="${dati}/registri-wrangler"
  [[ -d node_modules ]] || npm install --no-audit --no-fund || return 1
  # Come `npm run setup`, ma nella cartella temporanea.
  npx wrangler d1 execute DB --local --persist-to "${dati}" --file schema.sql > "${registri}/setup.log" 2>&1 || {
    echo "preparazione del database non riuscita: vedi ${registri}/setup.log" >&2
    spegni
    return 1
  }
  # Come `npm run dev`, ma nella cartella temporanea, con l'orologio delle prove e sullo sfondo.
  nohup npx wrangler dev --local --port ${porta} --ip 127.0.0.1 --persist-to "${dati}" \
    --var DEV_RETURN_CODES:1 --var TEST_CLOCK:1 > "${registri}/server.log" 2>&1 < /dev/null &
  echo $! > "${stato}/pid"
  disown

  local i
  for i in {1..120}; do
    risponde && { echo "acceso su ${indirizzo} (pid $(cat "${stato}/pid"), dati in ${dati})"; return 0 }
    kill -0 "$(cat "${stato}/pid")" 2>/dev/null || break
    sleep 0.5
  done
  echo "il server non è partito: vedi ${registri}/server.log" >&2
  spegni
  return 1
}

spegni() {
  local pid="" dati i voce
  [[ -f "${stato}/pid" ]] && pid=$(cat "${stato}/pid")
  if [[ -n "${pid}" ]]; then
    ferma_albero "${pid}"
    for i in {1..40}; do
      [[ -z "$(in_ascolto)" ]] && ! kill -0 "${pid}" 2>/dev/null && break
      sleep 0.25
    done
    kill -0 "${pid}" 2>/dev/null && uccidi_albero "${pid}"
  fi
  # Senza pid (stato perso) o se qualcosa di nostro tiene ancora la porta: si spegne chi ascolta, ma solo se è nostro.
  for voce in $(in_ascolto); do
    nostro "${voce}" && uccidi_albero "${voce}"
  done
  for i in {1..20}; do [[ -z "$(in_ascolto)" ]] && break; sleep 0.25; done
  if [[ -f "${stato}/dati" ]]; then
    dati=$(cat "${stato}/dati")
    [[ "${dati}" == *playercloud-server.* && -d "${dati}" ]] && rm -rf "${dati}"
  fi
  # Quello che wrangler ha lasciato in server/.wrangler in questo giro (di solito toglie da solo il suo tmp). Se
  # dalla stessa cartella gira un altro wrangler (un altro server, non nostro) i suoi file sono lì: non si tocca niente.
  if [[ -n "$(pgrep -f "${server}/node_modules/.*wrangler" 2>/dev/null)" ]]; then
    echo "un altro wrangler gira da ${server}: server/.wrangler resta com'è" >&2
  else
    if [[ -f "${stato}/tmp-prima" && -d "${tmp_wrangler}" ]]; then
      for voce in $(ls -A "${tmp_wrangler}"); do
        grep -qxF "${voce}" "${stato}/tmp-prima" || rm -rf "${tmp_wrangler:?}/${voce}"
      done
    fi
    if [[ -f "${stato}/wrangler-nostra" && "$(cat "${stato}/wrangler-nostra")" == "si" && -d "${server}/.wrangler" ]]; then
      rm -rf "${server}/.wrangler"
    fi
  fi
  rm -rf "${stato}"
  if [[ -n "$(in_ascolto)" ]]; then
    echo "attenzione: la porta ${porta} è ancora occupata (non da questo script)" >&2
    return 1
  fi
  echo "spento, porta ${porta} libera"
}

# Le prove dal vivo fra un avvio e uno stop: lo stop parte anche se le prove falliscono o vengono interrotte.
prova() {
  avvia || return 1
  trap 'spegni' EXIT INT TERM
  cd "${pacchetto}" || return 1
  LIVE_SERVER=1 swift test --filter LiveServerTests "$@"
}

case "${1:-}" in
  start) avvia ;;
  stop) spegni ;;
  status)
    if risponde; then echo "acceso su ${indirizzo}"; else echo "spento"; exit 1; fi ;;
  test) shift; prova "$@" ;;
  *) echo "uso: ${0:t} start|stop|status|test" >&2; exit 2 ;;
esac
