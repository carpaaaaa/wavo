#!/bin/zsh
# Prepara l'app Mac da scaricare dal sito: la build ufficiale (UFFICIALE, aggiornamenti Sparkle accesi) del commit in
# cima, firmata Developer ID, notarizzata da Apple con il biglietto attaccato, dentro un DMG con il collegamento ad
# Applicazioni, firmato per Sparkle, più l'appcast che le copie installate leggono ogni giorno. È la strada di
# Charland (Char Studio/Charland/Scripts/rilascio.sh).
#
#   apps/mac/Scripts/rilascio.sh [versione]           rilascio vero (per esempio: rilascio.sh 0.1.1)
#   apps/mac/Scripts/rilascio.sh --prova [versione]   prova di tutta la strada senza notarizzazione e senza Portachiavi
#
# Versione e build stanno in marchio.json (le leggono anche il client Windows e Scripts/applica-marchio.sh). A ogni
# rilascio la build sale di uno sopra l'ultima uscita (quella più alta in appcast.xml, qui accanto o sul sito; senza
# appcast da nessuna parte è la build 1, la 0.1.0 uscita senza aggiornamenti): Sparkle aggiorna solo se il numero
# cresce. Se il sito non risponde (né l'appcast né un 404) lo script si ferma, per non rifare una build già uscita.
# La versione cambia se la si passa allo script; per Windows serve una versione nuova a ogni rilascio (Velopack
# confronta quella), quindi di solito la si passa. Lo script scrive le due in marchio.json, rigenera i file del marchio
# e ne fa un commit da solo («Versione x.y.z (build n)»), poi compila quel commit. Se si ferma dopo il commit,
# rilanciato riusa la stessa build. Il commit poi va spinto come gli altri.
#
# Firma e notarizzazione passano dall'account di Xcode (nessuna password qui): il certificato Developer ID lo tiene
# Xcode nel cloud, nel Portachiavi non serve. Si compila una copia del commit in cima (git archive) in
# ~/Library/Caches/wavo-rilascio/mac: il DMG viene da un commit preciso, la cartella condivisa del progetto (su iCloud)
# non si tocca e un'altra sessione può compilare intanto. Con modifiche non salvate nell'app lo script si ferma.
#
# Il progetto (project.yml) firma per lo sviluppo, senza runtime rinforzato e senza aggiornamenti; qui, solo per la
# copia da scaricare:
#   - SWIFT_ACTIVE_COMPILATION_CONDITIONS con UFFICIALE, che accende Sparkle (Sources/App/Aggiornamenti.swift): senza,
#     chi scarica il DMG non riceverebbe mai gli aggiornamenti. Lo script lo chiede all'app (--ufficiale) prima di firmare;
#   - ENABLE_HARDENED_RUNTIME=YES, senza il quale Apple rifiuta la notarizzazione;
#   - i permessi in rilascio.entitlements (scritto qui sotto): audio-input, perché col runtime rinforzato l'ascolto
#     dell'audio dell'app per l'equalizzatore (PlayerTap) senza questo permesso viene negato. Lo dichiara anche
#     l'esempio di riferimento delle prese audio di Core Audio. Sparkle non chiede altri permessi: l'app non è in
#     sandbox, quindi i suoi pezzi (Autoupdate, Updater.app, i servizi XPC) girano da soli, firmati Developer ID e col
#     runtime rinforzato come l'app; lo script lo controlla su ognuno.
#
# Sparkle: la chiave privata Ed25519 sta nel Portachiavi di sessione (account «wavo», fatta con
# `generate_keys --account wavo`); la pubblica è SPARKLE_CHIAVE_PUBBLICA in project.yml. Se c'è una copia della privata
# in ~/Library/Application Support/Char Studio/Chiavi/Wavo Sparkle/sparkle-private-ed25519.key si usa quella, se no il
# Portachiavi: la prima volta il Mac chiede la password per sign_update, «Consenti sempre». Prima di notarizzare lo
# script controlla che la pubblica dentro l'app sia quella della chiave del Portachiavi, e dopo la firma che la firma
# del DMG si verifichi con la pubblica dentro l'app.
#
# Esce in ~/Library/Caches/wavo-rilascio/download/ (fuori da iCloud), con SHA256SUMS.txt accanto:
#   Wavo.dmg                    il tasto Download del sito
#   Wavo-<versione>-<build>.dmg lo stesso file a nome fisso, quello che l'appcast indica a Sparkle
#   appcast.xml                 l'elenco per Sparkle (una voce, la versione appena fatta)
# Da lì va nel bucket R2 del sito: README del sito di Wavo, «Una versione nuova».
#
# --prova: fa tutto (build ufficiale, firma Developer ID, controlli, DMG, firma Sparkle, appcast) tranne l'invio ad
# Apple e il commit della versione. Firma il DMG con una chiave usa e getta, la stessa che mette nell'app al posto della
# vera: un DMG di prova non vale come aggiornamento per nessuna copia installata. Esce in
# ~/Library/Caches/wavo-rilascio-prova (o WAVO_RILASCIO_CARTELLA), mai accanto ai file veri.
set -euo pipefail
repo="$(cd "$(dirname "$0")/../../.." && pwd)"

prova=0
nuova=""
for argomento in "$@"; do
  case "$argomento" in
    --prova) prova=1 ;;
    *)
      [[ "$argomento" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || { echo "Uso: rilascio.sh [--prova] [versione, per esempio 0.1.1]"; exit 1 }
      nuova="$argomento" ;;
  esac
done

if (( prova )); then base="${WAVO_RILASCIO_CARTELLA:-$HOME/Library/Caches/wavo-rilascio-prova}"; else base="${WAVO_RILASCIO_CARTELLA:-$HOME/Library/Caches/wavo-rilascio}"; fi
lavoro="$base/mac"
uscita="$base/download"
sorgente="$lavoro/sorgente"
archivio="$lavoro/App.xcarchive"
log="$lavoro/rilascio.log"
chiave_file="$HOME/Library/Application Support/Char Studio/Chiavi/Wavo Sparkle/sparkle-private-ed25519.key"

passo() { print -P "%B$1%b" }
fallito() {
  { grep -E "error:|\*\* (ARCHIVE|EXPORT) FAILED|Error Domain" "$log" 2>/dev/null | sed -E "s|$lavoro/||g" | sort -u | head -30 } || true
  echo "Fermato: $1. Registro completo: $log"
  exit 1
}
marchio() { python3 -I -c "import json,sys; print(json.load(open(sys.argv[1], encoding='utf-8'))[sys.argv[2]])" "$1/marchio.json" "$2" }
# Scrive versione e build in marchio.json e rigenera i file del marchio (Mac e Windows) nella cartella data.
imposta_versione() {
  python3 -I - "$1/marchio.json" "$2" "$3" <<'PY'
import json, sys
percorso, versione, build = sys.argv[1], sys.argv[2], int(sys.argv[3])
dati = json.load(open(percorso, encoding="utf-8"))
dati["versione"], dati["build"] = versione, build
open(percorso, "w", encoding="utf-8").write(json.dumps(dati, indent=2, ensure_ascii=False) + "\n")
PY
  "$1/Scripts/applica-marchio.sh" > /dev/null
}

# Il DMG viene da un commit: con modifiche non salvate (magari il lavoro a metà di un'altra sessione) si manderebbe in
# giro qualcosa che nessuno ha fermato, o si crederebbe di mandare quello che non è nel commit.
generati=(marchio.json apps/mac/Config/Identita.xcconfig apps/mac/Sources/App/Marchio.generated.swift apps/windows/Marchio.props apps/windows/src/App/Marchio.g.cs)
sporchi=$(git -C "$repo" status --porcelain -- apps/mac/Sources apps/mac/Resources apps/mac/Config apps/mac/project.yml Packages spec Scripts/applica-marchio.sh $generati)
if [[ -n "$sporchi" ]]; then
  echo "Fermato: nell'app ci sono modifiche non salvate in un commit:"; print -r -- "$sporchi"; exit 1
fi

# Versione e build. L'ultima build uscita è la più alta fra l'appcast qui accanto e quello sul sito.
server=$(marchio "$repo" server)
nome=$(marchio "$repo" nome)
versione_ora=$(marchio "$repo" versione)
build_ora=$(marchio "$repo" build)
risposta=$(curl -sS --max-time 20 -w '\n%{http_code}' "$server/download/appcast.xml" 2>/dev/null) || risposta=$'\n000'
codice=${risposta##*$'\n'}
case "$codice" in
  200) online=${risposta%$'\n'*} ;;
  404) online="" ;;
  *) echo "Fermato: non riesco a leggere $server/download/appcast.xml (risposta $codice): serve per sapere l'ultima build uscita."; exit 1 ;;
esac
ultima=$( { cat "$uscita/appcast.xml" 2>/dev/null || true; print -r -- "$online"; } \
  | sed -nE 's/.*<sparkle:version>([0-9]+)<\/sparkle:version>.*/\1/p' | sort -n | tail -1)
# Senza appcast da nessuna parte l'unica uscita è la 0.1.0 build 1, di prima degli aggiornamenti.
[[ -n "$ultima" ]] || ultima=1
versione="${nuova:-$versione_ora}"
build=$build_ora
(( build > ultima )) || build=$(( ultima + 1 ))
if (( ! prova )) && [[ "$versione" != "$versione_ora" || "$build" != "$build_ora" ]]; then
  imposta_versione "$repo" "$versione" "$build"
  git -C "$repo" commit -q -m "Versione $versione (build $build)" -- $generati || { echo "Fermato: il commit della versione non è riuscito."; exit 1 }
  echo "marchio.json: versione $versione, build $build (commit $(git -C "$repo" rev-parse --short HEAD), da spingere)"
fi
commit=$(git -C "$repo" rev-parse --short HEAD)

rm -rf "$lavoro"
mkdir -p "$sorgente" "$uscita"
: > "$log"
git -C "$repo" archive HEAD apps/mac apps/windows/Marchio.props apps/windows/src/App/Marchio.g.cs Packages spec Scripts/applica-marchio.sh marchio.json | tar -x -C "$sorgente"
mac="$sorgente/apps/mac"
[[ ! -f "$mac/Config/Local.xcconfig" ]] || { echo "Fermato: nel commit c'è apps/mac/Config/Local.xcconfig (firma locale): la build da scaricare va fatta senza."; exit 1 }
# Nella prova la versione nuova va solo nella copia: nessun commit.
(( ! prova )) || imposta_versione "$sorgente" "$versione" "$build"

valore() { grep -E "^$1[[:space:]]*=" "$mac/Config/Identita.xcconfig" | sed -E 's/^[^=]*=[[:space:]]*//; s|[[:space:]]*//.*$||' }
team=$(valore APP_TEAM)
[[ -n "$nome" && -n "$team" ]] || { echo "Fermato: non leggo APP_NOME e APP_TEAM in apps/mac/Config/Identita.xcconfig."; exit 1 }
[[ "$(valore APP_BUILD)" == "$build" && "$(valore APP_VERSIONE)" == "$versione" ]] || { echo "Fermato: la copia del commit non ha versione $versione e build $build."; exit 1 }
dmg="$uscita/$nome.dmg"
nome_fisso="$nome-$versione-$build.dmg"

cat > "$lavoro/rilascio.entitlements" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>com.apple.security.device.audio-input</key>
  <true/>
</dict>
</plist>
EOF

# Ed25519 con CryptoKit: una chiave usa e getta per la prova, e la verifica della firma del DMG con la pubblica
# che l'app ha dentro (indipendente da sign_update e da dove sta la privata).
cat > "$lavoro/firma.swift" <<'EOF'
import CryptoKit
import Foundation

let a = CommandLine.arguments
switch a.dropFirst().first {
case "chiave":
    let chiave = Curve25519.Signing.PrivateKey()
    try! Data(chiave.rawRepresentation.base64EncodedString().utf8).write(to: URL(fileURLWithPath: a[2]), options: .atomic)
    print(chiave.publicKey.rawRepresentation.base64EncodedString())
case "verifica":
    guard a.count == 5, let firma = Data(base64Encoded: a[3]), let pubblica = Data(base64Encoded: a[4]),
          let chiave = try? Curve25519.Signing.PublicKey(rawRepresentation: pubblica),
          let dati = try? Data(contentsOf: URL(fileURLWithPath: a[2]), options: .mappedIfSafe) else { exit(2) }
    exit(chiave.isValidSignature(firma, for: dati) ? 0 : 1)
default:
    exit(2)
}
EOF
extra=()
if (( prova )); then
  pubblica_prova=$(xcrun swift "$lavoro/firma.swift" chiave "$lavoro/prova.key") || fallito "la chiave usa e getta della prova"
  extra=(SPARKLE_CHIAVE_PUBBLICA="$pubblica_prova")
fi

passo "1/7 Build ufficiale $versione (build $build) del commit $commit"
(cd "$mac" && xcodegen generate --quiet)
xcodebuild -project "$mac/Player.xcodeproj" -scheme Player -configuration Release \
  -derivedDataPath "$lavoro/build" -destination 'generic/platform=macOS' -archivePath "$archivio" \
  SWIFT_ACTIVE_COMPILATION_CONDITIONS='$(inherited) UFFICIALE' \
  ENABLE_HARDENED_RUNTIME=YES CODE_SIGN_ENTITLEMENTS="$lavoro/rilascio.entitlements" CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
  $extra archive >> "$log" 2>&1 || fallito "la build"
archiviata="$archivio/Products/Applications/$nome.app"
[[ -d "$archiviata" ]] || fallito "nell'archivio non c'è $nome.app"
[[ "$(perl -e 'alarm 15; exec @ARGV' "$archiviata/Contents/MacOS/$nome" --ufficiale 2>/dev/null)" == "ufficiale" ]] \
  || fallito "la build non è quella ufficiale (UFFICIALE): senza, chi la scarica non riceverebbe mai gli aggiornamenti"
# Prima di mandarla ad Apple: senza runtime rinforzato la notarizzazione la rifiuta dopo l'attesa.
firma=$(codesign -dvv "$archiviata" 2>&1) || true
[[ "$firma" == *"flags="*"runtime"* ]] || fallito "l'app archiviata non ha il runtime rinforzato"
permessi=$(codesign -d --entitlements - "$archiviata" 2>/dev/null) || true
[[ "$permessi" == *"com.apple.security.device.audio-input"* ]] || fallito "l'app archiviata non ha il permesso audio-input"
plist() { /usr/libexec/PlistBuddy -c "Print :$2" "$1/Contents/Info.plist" 2>/dev/null || true }
[[ "$(plist "$archiviata" SUFeedURL)" == "$server/download/appcast.xml" ]] || fallito "SUFeedURL nell'app non è $server/download/appcast.xml"
pubblica=$(plist "$archiviata" SUPublicEDKey)
sparkle="$lavoro/build/SourcePackages/artifacts/sparkle/Sparkle/bin"
[[ -x "$sparkle/sign_update" && -x "$sparkle/generate_keys" ]] || fallito "non trovo sign_update e generate_keys di Sparkle in $sparkle"
# La pubblica dentro l'app deve essere quella della chiave che firmerà: se no le copie installate rifiuterebbero
# l'aggiornamento, e lo si scoprirebbe solo dopo averlo mandato a tutti. generate_keys legge il Portachiavi senza chiedere.
if (( prova )); then
  attesa="$pubblica_prova"
else
  attesa=$(perl -e 'alarm 30; exec @ARGV' "$sparkle/generate_keys" --account wavo -p 2>/dev/null) || fallito "non trovo la chiave di Sparkle nel Portachiavi (account wavo)"
fi
[[ -n "$pubblica" && "$pubblica" == "$attesa" ]] || fallito "la chiave pubblica di Sparkle nell'app ($pubblica) non è quella della chiave che firma ($attesa)"

if (( prova )); then
  passo "2/7 Firma Developer ID (prova: niente invio ad Apple)"
  destinazione=export
else
  passo "2/7 Firma Developer ID e invio ad Apple per la notarizzazione"
  destinazione=upload
fi
cat > "$lavoro/opzioni.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>developer-id</string>
  <key>signingStyle</key><string>automatic</string>
  <key>teamID</key><string>$team</string>
  <key>destination</key><string>$destinazione</string>
</dict>
</plist>
EOF
xcodebuild -exportArchive -archivePath "$archivio" -exportOptionsPlist "$lavoro/opzioni.plist" \
  -exportPath "$lavoro/export" -allowProvisioningUpdates >> "$log" 2>&1 \
  || fallito "la firma o l'invio"

if (( prova )); then
  passo "3/7 Notarizzazione saltata (prova)"
  app="$lavoro/export/$nome.app"
else
  passo "3/7 Attesa della notarizzazione (di solito pochi minuti)"
  # «is processing and not ready» vuol dire che Apple ci sta ancora lavorando; qualunque altro errore (rifiuto, problemi
  # dell'account) non passa aspettando: dopo tre di fila ci si ferma.
  altri=0
  for i in {1..60}; do
    if xcodebuild -exportNotarizedApp -archivePath "$archivio" -exportPath "$lavoro/notarizzata" > "$lavoro/attesa.log" 2>&1; then
      cat "$lavoro/attesa.log" >> "$log"; break
    fi
    cat "$lavoro/attesa.log" >> "$log"
    if grep -q "is processing and not ready" "$lavoro/attesa.log"; then
      altri=0
    else
      altri=$((altri + 1))
      if (( altri >= 3 )); then
        grep -E "error:|rejected|Invalid" "$lavoro/attesa.log" | head -10
        fallito "Apple non ha dato l'app notarizzata"
      fi
    fi
    (( i == 60 )) && fallito "la notarizzazione non è arrivata in 30 minuti"
    sleep 30
  done
  app="$lavoro/notarizzata/$nome.app"
fi
[[ -d "$app" ]] || fallito "non trovo $app"

passo "4/7 Controllo come la vedrà un altro Mac"
if (( ! prova )); then
  esito=$(xcrun stapler validate "$app" 2>&1) || { print -r -- "$esito" >> "$log"; fallito "il biglietto della notarizzazione non è attaccato"; }
  print -r -- "$esito" | tee -a "$log" | tail -1
  esito=$(spctl -a -vv -t exec "$app" 2>&1) || { print -r -- "$esito" | tee -a "$log"; fallito "Gatekeeper la rifiuta"; }
  print -r -- "$esito" | tee -a "$log"
fi
esito=$(codesign --verify --deep --strict --verbose=2 "$app" 2>&1) || { print -r -- "$esito" | tee -a "$log"; fallito "la firma non è valida in profondità"; }
print -r -- "$esito" | tee -a "$log"
firma=$(codesign -dvv "$app" 2>&1) || true
print -r -- "$firma" | grep -E "^(Authority=Developer ID Application|TeamIdentifier|Timestamp)" || true
[[ "$firma" == *"Authority=Developer ID Application"* ]] || fallito "non è firmata Developer ID"
[[ "$firma" == *"flags="*"runtime"* ]] || fallito "la firma finale non ha il runtime rinforzato"
# I pezzi di Sparkle che installano l'aggiornamento: ognuno firmato Developer ID dalla stessa squadra e col runtime
# rinforzato, se no Gatekeeper o l'installatore di Sparkle li fermano sul Mac di chi aggiorna.
quadro="$app/Contents/Frameworks/Sparkle.framework"
pezzi=("$quadro" "$quadro"/Versions/B/Autoupdate(N) "$quadro"/Versions/B/Updater.app(N) "$quadro"/Versions/B/XPCServices/*.xpc(N))
(( ${#pezzi} >= 4 )) || fallito "in Sparkle.framework mancano Autoupdate, Updater.app o i servizi XPC"
for pezzo in $pezzi; do
  dettagli=$(codesign -dvv "$pezzo" 2>&1) || fallito "${pezzo#$app/} non è firmato"
  [[ "$dettagli" == *"Authority=Developer ID Application"* && "$dettagli" == *"TeamIdentifier=$team"* ]] || fallito "${pezzo#$app/} non è firmato Developer ID della squadra $team"
  [[ "$pezzo" == "$quadro" || "$dettagli" == *"flags="*"runtime"* ]] || fallito "${pezzo#$app/} non ha il runtime rinforzato"
  echo "  ok ${pezzo#$app/Contents/Frameworks/}"
done
[[ "$(plist "$app" CFBundleVersion)" == "$build" && "$(plist "$app" CFBundleShortVersionString)" == "$versione" ]] || fallito "l'app non è la $versione build $build"
[[ "$(plist "$app" SUPublicEDKey)" == "$pubblica" ]] || fallito "la chiave pubblica di Sparkle è cambiata nella firma"
minimo=$(plist "$app" LSMinimumSystemVersion)

passo "5/7 DMG"
mkdir -p "$lavoro/dmg"
ditto "$app" "$lavoro/dmg/$nome.app"
ln -s /Applications "$lavoro/dmg/Applications"
# I DMG delle versioni prima restano nel bucket (le copie vecchie li trovano lì); qui resta solo quello nuovo.
rm -f "$dmg" "$uscita/$nome"-[0-9]*.dmg(N)
hdiutil create -quiet -volname "$nome" -srcfolder "$lavoro/dmg" -fs APFS -format ULMO "$dmg"
hdiutil verify -quiet "$dmg" || fallito "il DMG non si verifica"
cp "$dmg" "$uscita/$nome_fisso"

passo "6/7 Controllo dentro il DMG"
# Montato senza finestre del Finder, come lo aprirà chi lo scarica.
montato="$lavoro/montato"
mkdir -p "$montato"
hdiutil attach -quiet -nobrowse -readonly -noautoopen -mountpoint "$montato" "$dmg"
dentro_ok=1
if (( prova )); then
  codesign --verify --deep --strict "$montato/$nome.app" > /dev/null 2>&1 || dentro_ok=0
else
  xcrun stapler validate "$montato/$nome.app" > /dev/null 2>&1 || dentro_ok=0
  spctl -a -t exec "$montato/$nome.app" 2>/dev/null || dentro_ok=0
fi
[[ "$(perl -e 'alarm 15; exec @ARGV' "$montato/$nome.app/Contents/MacOS/$nome" --ufficiale 2>/dev/null)" == "ufficiale" ]] || dentro_ok=0
[[ -L "$montato/Applications" ]] || dentro_ok=0
hdiutil detach -quiet "$montato" || hdiutil detach -quiet -force "$montato"
(( dentro_ok )) || fallito "l'app dentro il DMG non passa i controlli"

passo "7/7 Firma per Sparkle e appcast"
if (( prova )); then
  firma=$("$sparkle/sign_update" --ed-key-file "$lavoro/prova.key" "$uscita/$nome_fisso") || fallito "sign_update con la chiave della prova"
elif [[ -f "$chiave_file" ]]; then
  firma=$("$sparkle/sign_update" --ed-key-file "$chiave_file" "$uscita/$nome_fisso") || fallito "sign_update con $chiave_file"
else
  echo "  la chiave sta nel Portachiavi: se il Mac chiede la password per sign_update, «Consenti sempre»"
  firma=$("$sparkle/sign_update" --account wavo "$uscita/$nome_fisso") || fallito "sign_update con la chiave del Portachiavi (account wavo)"
fi
ed=$(print -r -- "$firma" | sed -nE 's/.*sparkle:edSignature="([^"]+)".*/\1/p')
lunghezza=$(print -r -- "$firma" | sed -nE 's/.*length="([0-9]+)".*/\1/p')
[[ -n "$ed" && "$lunghezza" == "$(stat -f %z "$uscita/$nome_fisso")" ]] || fallito "sign_update non ha dato la firma"
# La firma va controllata con la pubblica che l'app ha dentro, prima di darla a chiunque.
xcrun swift "$lavoro/firma.swift" verifica "$uscita/$nome_fisso" "$ed" "$pubblica" || fallito "la firma del DMG non si verifica con la chiave pubblica dentro l'app"
python3 -I - "$nome" "$versione" "$build" "$minimo" "$server/download" "$nome_fisso" "$lunghezza" "$ed" "$uscita/appcast.xml" <<'PY'
import sys, re
from email.utils import formatdate
from xml.sax.saxutils import escape, quoteattr
nome, versione, build, minimo, download, file, lunghezza, ed, uscita = sys.argv[1:10]
xml = f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>{escape(nome)}</title>
    <link>{escape(download)}/appcast.xml</link>
    <description>{escape(nome)} updates</description>
    <language>en</language>
    <item>
      <title>{escape(nome)} {escape(versione)}</title>
      <pubDate>{formatdate(usegmt=True)}</pubDate>
      <sparkle:version>{build}</sparkle:version>
      <sparkle:shortVersionString>{escape(versione)}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>{escape(minimo)}</sparkle:minimumSystemVersion>
      <enclosure url={quoteattr(download + "/" + file)} length="{lunghezza}" type="application/octet-stream" sparkle:edSignature={quoteattr(ed)}/>
    </item>
  </channel>
</rss>
"""
if re.search("[" + chr(0x2013) + chr(0x2014) + "]", xml):
    sys.exit("lineetta lunga o media nell'appcast")
open(uscita, "w", encoding="utf-8").write(xml)
PY
grep -q "<sparkle:version>$build</sparkle:version>" "$uscita/appcast.xml" || fallito "l'appcast non è stato scritto"

(cd "$uscita" && shasum -a 256 -- *.dmg(N) *.exe(N) > SHA256SUMS.txt)
echo "$uscita"
echo "  $nome.dmg e $nome_fisso: $nome $versione (build $build), commit $commit"
echo "  $(stat -f %z "$dmg") byte ($(du -h "$dmg" | cut -f1 | tr -d ' ')), SHA-256 $(shasum -a 256 "$dmg" | cut -d' ' -f1)"
echo "  appcast.xml: build $build, $server/download/$nome_fisso"
if (( prova )); then
  echo "Prova: non notarizzata e firmata con una chiave usa e getta. Questi file non vanno caricati."
else
  echo "Ora i file nel bucket (README del sito, «Una versione nuova»): prima i DMG, l'appcast per ultimo. Poi git push del commit della versione."
fi
