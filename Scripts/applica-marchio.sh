#!/bin/zsh
# Il nome dell'app sta solo in marchio.json. Questo script lo porta dove serve:
# la configurazione di Xcode dell'app Mac e una costante Swift, e le stesse cose per il client Windows.
# Anche versione e build stanno lì (le alza apps/mac/Scripts/rilascio.sh a ogni rilascio).
# Dopo aver cambiato marchio.json: Scripts/applica-marchio.sh
set -euo pipefail
cd "$(dirname "$0")/.."
valore() { /usr/bin/python3 -c "import json,sys; print(json.load(open('marchio.json')).get(sys.argv[1], ''))" "$1"; }
nome="$(valore nome)"; id="$(valore identificativo)"; schema="$(valore schema_url)"; server="$(valore server)"; sito="$(valore sito)"; discord="$(valore discord_client_id)"
versione="$(valore versione)"; build="$(valore build)"
[[ "$versione" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' && "$build" =~ '^[0-9]+$' ]] || { echo "marchio.json: versione (x.y.z) o build (un numero) non validi"; exit 1; }

cat > apps/mac/Config/Identita.xcconfig <<XC
// Generato da Scripts/applica-marchio.sh a partire da marchio.json. Non modificare a mano.
APP_NOME = $nome
APP_ID = $id
APP_SCHEMA = $schema
APP_VERSIONE = $versione
APP_BUILD = $build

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
    static let versione = "$versione"
    static let sito = "$sito"
    /// Il server di base; in Impostazioni si può cambiare.
    static let server = "$server"
    /// L'applicazione Discord dell'app: accesso con Discord e «sta ascoltando» su Discord. Vuoto se non c'è ancora.
    static let discordClientID = "$discord"
    /// Cartella dei dati: ~/Library/Application Support/<nome>.
    static let cartella = "$nome"
}
SW
cat > apps/windows/Marchio.props <<PR
<!-- Generato da Scripts/applica-marchio.sh a partire da marchio.json. Non modificare a mano. -->
<Project>
  <PropertyGroup>
    <AppNome>$nome</AppNome>
    <AppId>$id</AppId>
    <AppSchema>$schema</AppSchema>
    <AppVersione>$versione</AppVersione>
    <Product>$nome</Product>
  </PropertyGroup>
</Project>
PR

cat > apps/windows/src/App/Marchio.g.cs <<CS
// Generato da Scripts/applica-marchio.sh a partire da marchio.json. Non modificare a mano.
namespace App;

/// <summary>L'identità dell'app, in un punto solo.</summary>
public static class Marchio
{
    public const string Nome = "$nome";
    public const string Identificativo = "$id";
    public const string Schema = "$schema";
    public const string Versione = "$versione";
    public const string Sito = "$sito";
    /// <summary>Il server di base; in Impostazioni si può cambiare.</summary>
    public const string Server = "$server";
    /// <summary>L'applicazione Discord dell'app: accesso con Discord e «sta ascoltando». Vuoto se non c'è ancora.</summary>
    public const string DiscordClientId = "$discord";
    /// <summary>Cartella dei dati: %LOCALAPPDATA%\\&lt;nome&gt; su Windows.</summary>
    public const string Cartella = "$nome";
}
CS
echo "marchio applicato: $nome ($id)"
