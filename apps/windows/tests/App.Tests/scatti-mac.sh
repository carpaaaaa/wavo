#!/bin/zsh
# Gli scatti di riferimento dell'app Mac, da mettere accanto a quelli di Windows (Scatti.cs). L'app Mac si disegna
# fuori dallo schermo (variabile SCATTO, vedi apps/mac/Sources/App/Avvio.swift) e salva l'immagine: nessuna finestra.
#
#   tests/App.Tests/scatti-mac.sh [cartella dell'app compilata]
#
# Di base usa la build fatta con apps/mac/Scripts/build.sh in ~/Library/Caches/player-build-sessione-windows.
set -u
PRODOTTI=${1:-$HOME/Library/Caches/player-build-sessione-windows/Build/Products/Debug}
APP=$(ls -d "$PRODOTTI"/*.app | head -1)
BIN="$APP/Contents/MacOS/$(basename "$APP" .app)"
OUT=$HOME/Library/Caches/player-windows/scatti/mac
mkdir -p "$OUT"
scatta() { # nome vista [variabili...]
  local nome=$1 vista=$2; shift 2
  # `SOLO=profilo,amici` rifà solo gli scatti che cominciano con quei nomi
  if [ -n "${SOLO:-}" ]; then
    local tieni="" s
    for s in ${(s:,:)SOLO}; do [[ $nome == $s* ]] && tieni=1; done
    [ -z "$tieni" ] && return
  fi
  for tema in chiaro scuro; do
    env "$@" SCATTO="$OUT/$nome-$tema.png" SCATTO_TEMA=$tema SCATTO_VISTA=$vista SCATTO_PAUSA=${PAUSA:-7} \
      PROVA_CARTELLA=$HOME/Library/Caches/player-windows/mac-prova "$BIN" >/dev/null 2>&1
    # il Mac salva in Display P3: in sRGB i numeri dei colori si confrontano direttamente con quelli di Windows
    sips --matchTo "/System/Library/ColorSync/Profiles/sRGB Profile.icc" "$OUT/$nome-$tema.png" --out "$OUT/$nome-$tema.png" >/dev/null 2>&1
  done
}
PAUSA=10 scatta home home
scatta cerca cerca SCATTO_RICERCA="tame impala"
scatta libreria libreria
scatta playlist playlist:buonumore
scatta album album:10709540
scatta artista artista:134790
scatta genere genere:132:Pop
scatta testo testo
scatta suono suono
scatta coda pannello:coda
scatta versioni pannello:versioni PROVA_VERSIONI=1
# il profilo e le sue varianti: caratteri, effetti del nome (fermi), tinte, badge, visite
scatta profilo profilo
for c in grotesk serif wide; do scatta profilo-$c profilo PROVA_CARATTERE=$c; done
for e in tinta sfumato onda macchina rilievo; do scatta profilo-$e profilo PROVA_EFFETTO=$e; done
# il luccichio ripassa ogni 6 secondi: a 4 è fermo
PAUSA=4 scatta profilo-luccichio profilo PROVA_EFFETTO=luccichio
scatta profilo-neri profilo PROVA_TINTE=000000,6E7FD8
scatta profilo-bianchi profilo PROVA_TINTE=FFFFFF,D07AA8
scatta profilo-badge profilo PROVA_BADGE=2
scatta profilo-senzavisite profilo PROVA_SENZA_VISITE=1
scatta profilo-vuoto profilo PROVA_VUOTO=1
scatta persona persona:giuli
scatta persona-altra persona:violavinile
scatta persona-richiesta persona:irene.mp3
scatta badge foglio:badge
scatta badge-minuti foglio:badge PROVA_BADGE_SCELTO=minutes_10k
scatta badge-dasbloccare foglio:badge PROVA_BADGE_SCELTO=supporter
scatta badge-altro foglio:badge:giuli
for s in identita aspetto musica badge legami riservatezza; do scatta modifica-$s foglio:modificaProfilo PROVA_SCHEDA=$s; done
scatta nuovaplaylist foglio:nuovaPlaylist
scatta modificaplaylist foglio:playlist:buonumore
scatta amici amici
scatta classifica classifica
scatta classifica-amici classifica PROVA_STAGIONE=amici
scatta classifica-passata classifica PROVA_STAGIONE=$(date -v-1m +%Y-%m)
# due mesi fa sono lontano dalla lista: la mia riga resta ferma in fondo
scatta classifica-lontana classifica PROVA_STAGIONE=$(date -v-2m +%Y-%m)
scatta jam pannello:jam
scatta jam-mia pannello:jam PROVA_JAM=mia
scatta jam-ospite pannello:jam PROVA_JAM=ospite
scatta accesso accesso
scatta accesso-crea accesso PROVA_ACCESSO=crea
scatta accesso-codice accesso PROVA_ACCESSO=codice
scatta sceltahandle sceltaHandle
scatta impostazioni impostazioni
# l'importazione: i tre account, la strada dei file aperta, la scelta (anche lunga), a metà strada, com'è andata
scatta importa foglio:importa
scatta importa-account foglio:importa PROVA_IMPORTA=account
scatta importa-altri foglio:importa PROVA_IMPORTA=altri
scatta importa-scelta foglio:importa PROVA_IMPORTA=scelta
scatta importa-tutto foglio:importa PROVA_IMPORTA=scelta PROVA_IMPORTA_TUTTO=1
scatta importa-avanzamento foglio:importa PROVA_IMPORTA=avanzamento PROVA_IMPORTA_TUTTO=1
scatta importa-esito foglio:importa PROVA_IMPORTA=esito
echo "scatti in $OUT"
