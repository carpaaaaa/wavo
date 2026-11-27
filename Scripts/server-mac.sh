#!/bin/zsh
# Il server su questo Mac, per usare l'app davvero finché non è online. Resta acceso finché non lo si ferma.
#
#   Scripts/server-mac.sh
#
# Porta 8790 (la 8787 è delle prove dal vivo di PlayerCloud, che a fine prova cancellano i loro dati).
# I dati restano in ~/Library/Application Support/player-server: account, playlist, foto.
# Le email non ci sono ancora: il codice di verifica lo mostra l'app (DEV_RETURN_CODES).
set -euo pipefail
cd "$(dirname "$0")/../server"
dati="$HOME/Library/Application Support/player-server"
mkdir -p "$dati"
# lo schema crea solo quello che manca: rilanciarlo non tocca i dati
npx wrangler d1 execute DB --local --persist-to "$dati" --file schema.sql > /dev/null
exec npx wrangler dev --local --port 8790 --ip 127.0.0.1 --inspector-port 9340 --persist-to "$dati" --var DEV_RETURN_CODES:1
