#!/bin/zsh
# Il nome dell'app sta solo in marchio.json. Questo script lo porta dove serve:
# la configurazione di Xcode dell'app Mac e una costante Swift.
# Dopo aver cambiato marchio.json: Scripts/applica-marchio.sh
set -euo pipefail
cd "$(dirname "$0")/.."
valore() { /usr/bin/python3 -c "import json,sys; print(json.load(open('marchio.json')).get(sys.argv[1], ''))" "$1"; }
nome="$(valore nome)"; id="$(valore identificativo)"; schema="$(valore schema_url)"; server="$(valore server)"; sito="$(valore sito)"; discord="$(valore discord_client_id)"

cat > apps/mac/Config/Identita.xcconfig <<XC
// Generato da Scripts/applica-marchio.sh a partire da marchio.json. Non modificare a mano.
APP_NOME = $nome
APP_ID = $id
APP_SCHEMA = $schema
APP_VERSIONE = 0.1.0
APP_BUILD = 1

PRODUCT_NAME = \$(APP_NOME)
PRODUCT_BUNDLE_IDENTIFIER = \$(APP_ID)
MARKETING_VERSION = \$(APP_VERSIONE)
CURRENT_PROJECT_VERSION = \$(APP_BUILD)

// Firma: di serie quella di sviluppo. Chi compila con un altro certificato (o senza) crea Config/Local.xcconfig.
APP_FIRMA = Apple Development
APP_TEAM = 2RLZS256X6
DEVELOPMENT_TEAM = \$(APP_TEAM)
#include? "Local.xcconfig"
XC

cat > apps/mac/Sources/App/Marchio.generated.swift <<SW
// Generato da Scripts/applica-marchio.sh a partire da marchio.json. Non modificare a mano.

/// L'identità dell'app, in un punto solo.
enum Marchio {
    static let nome = "$nome"
    static let identificativo = "$id"
    static let schema = "$schema"
    static let versione = "0.1.0"
    static let sito = "$sito"
    /// Il server di base; in Impostazioni si può cambiare.
    static let server = "$server"
    /// L'applicazione Discord dell'app: accesso con Discord e «sta ascoltando» su Discord. Vuoto se non c'è ancora.
    static let discordClientID = "$discord"
    /// Cartella dei dati: ~/Library/Application Support/<nome>.
    static let cartella = "$nome"
}
SW
echo "marchio applicato: $nome ($id)"
