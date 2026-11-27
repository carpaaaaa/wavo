#!/bin/bash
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
echo "scatti in $OUT"
