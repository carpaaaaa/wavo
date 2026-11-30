#!/bin/zsh
# Prepara l'app Mac da scaricare dal sito: build Release del commit in cima, firmata Developer ID, notarizzata da Apple
# con il biglietto attaccato, dentro un DMG con il collegamento ad Applicazioni. È la strada di Charland
# (Char Studio/Charland/Scripts/rilascio.sh) senza aggiornamenti automatici: l'app non ne ha.
#
#   apps/mac/Scripts/rilascio.sh
#
# Firma e notarizzazione passano dall'account di Xcode (nessuna password qui): il certificato Developer ID lo tiene
# Xcode nel cloud, nel Portachiavi non serve. Si compila una copia del commit in cima (git archive) in
# ~/Library/Caches/wavo-rilascio/mac: il DMG viene da un commit preciso, la cartella condivisa del progetto (su iCloud)
# non si tocca e un'altra sessione può compilare intanto. Con modifiche non salvate nell'app lo script si ferma.
#
# Il progetto (project.yml) firma per lo sviluppo e senza runtime rinforzato; qui, solo per la copia da scaricare:
#   - ENABLE_HARDENED_RUNTIME=YES, senza il quale Apple rifiuta la notarizzazione;
#   - i permessi in rilascio.entitlements (scritto qui sotto): audio-input, perché col runtime rinforzato l'ascolto
#     dell'audio dell'app per l'equalizzatore (PlayerTap) senza questo permesso viene negato. Lo dichiara anche
#     l'esempio di riferimento delle prese audio di Core Audio.
#
# Esce in ~/Library/Caches/wavo-rilascio/download/<nome>.dmg (fuori da iCloud), con SHA256SUMS.txt accanto. Da lì va
# nel bucket R2 del sito: README del sito di Wavo, «Pubblicare».
set -euo pipefail
repo="$(cd "$(dirname "$0")/../../.." && pwd)"
base="$HOME/Library/Caches/wavo-rilascio"
lavoro="$base/mac"
uscita="$base/download"
sorgente="$lavoro/sorgente"
archivio="$lavoro/App.xcarchive"
log="$lavoro/rilascio.log"

passo() { print -P "%B$1%b" }
fallito() {
  { grep -E "error:|\*\* (ARCHIVE|EXPORT) FAILED|Error Domain" "$log" 2>/dev/null | sed -E "s|$lavoro/||g" | sort -u | head -30 } || true
  echo "Fermato: $1. Registro completo: $log"
  exit 1
}

# Il DMG viene da un commit: con modifiche non salvate (magari il lavoro a metà di un'altra sessione) si manderebbe in
# giro qualcosa che nessuno ha fermato, o si crederebbe di mandare quello che non è nel commit.
sporchi=$(git -C "$repo" status --porcelain -- apps/mac/Sources apps/mac/Resources apps/mac/Config apps/mac/project.yml Packages spec marchio.json)
if [[ -n "$sporchi" ]]; then
  echo "Fermato: nell'app ci sono modifiche non salvate in un commit:"; print -r -- "$sporchi"; exit 1
fi
commit=$(git -C "$repo" rev-parse --short HEAD)

rm -rf "$lavoro"
mkdir -p "$sorgente" "$uscita"
: > "$log"
git -C "$repo" archive HEAD apps/mac Packages spec | tar -x -C "$sorgente"
mac="$sorgente/apps/mac"
[[ ! -f "$mac/Config/Local.xcconfig" ]] || { echo "Fermato: nel commit c'è apps/mac/Config/Local.xcconfig (firma locale): la build da scaricare va fatta senza."; exit 1 }

valore() { grep -E "^$1[[:space:]]*=" "$mac/Config/Identita.xcconfig" | sed -E 's/^[^=]*=[[:space:]]*//; s|[[:space:]]*//.*$||' }
nome=$(valore APP_NOME)
team=$(valore APP_TEAM)
[[ -n "$nome" && -n "$team" ]] || { echo "Fermato: non leggo APP_NOME e APP_TEAM in apps/mac/Config/Identita.xcconfig."; exit 1 }
dmg="$uscita/$nome.dmg"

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

passo "1/6 Build Release del commit $commit"
(cd "$mac" && xcodegen generate --quiet)
xcodebuild -project "$mac/Player.xcodeproj" -scheme Player -configuration Release \
  -derivedDataPath "$lavoro/build" -destination 'generic/platform=macOS' -archivePath "$archivio" \
  ENABLE_HARDENED_RUNTIME=YES CODE_SIGN_ENTITLEMENTS="$lavoro/rilascio.entitlements" CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
  archive >> "$log" 2>&1 || fallito "la build"
archiviata="$archivio/Products/Applications/$nome.app"
[[ -d "$archiviata" ]] || fallito "nell'archivio non c'è $nome.app"
# Prima di mandarla ad Apple: senza runtime rinforzato la notarizzazione la rifiuta dopo l'attesa.
firma=$(codesign -dvv "$archiviata" 2>&1) || true
[[ "$firma" == *"flags="*"runtime"* ]] || fallito "l'app archiviata non ha il runtime rinforzato"
permessi=$(codesign -d --entitlements - "$archiviata" 2>/dev/null) || true
[[ "$permessi" == *"com.apple.security.device.audio-input"* ]] || fallito "l'app archiviata non ha il permesso audio-input"

passo "2/6 Firma Developer ID e invio ad Apple per la notarizzazione"
cat > "$lavoro/opzioni.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>developer-id</string>
  <key>signingStyle</key><string>automatic</string>
  <key>teamID</key><string>$team</string>
  <key>destination</key><string>upload</string>
</dict>
</plist>
EOF
xcodebuild -exportArchive -archivePath "$archivio" -exportOptionsPlist "$lavoro/opzioni.plist" \
  -exportPath "$lavoro/export" -allowProvisioningUpdates >> "$log" 2>&1 \
  || fallito "la firma o l'invio"

passo "3/6 Attesa della notarizzazione (di solito pochi minuti)"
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
[[ -d "$app" ]] || fallito "non trovo $app"

passo "4/6 Controllo come la vedrà un altro Mac"
esito=$(xcrun stapler validate "$app" 2>&1) || { print -r -- "$esito" >> "$log"; fallito "il biglietto della notarizzazione non è attaccato"; }
print -r -- "$esito" | tee -a "$log" | tail -1
esito=$(spctl -a -vv -t exec "$app" 2>&1) || { print -r -- "$esito" | tee -a "$log"; fallito "Gatekeeper la rifiuta"; }
print -r -- "$esito" | tee -a "$log"
esito=$(codesign --verify --deep --strict --verbose=2 "$app" 2>&1) || { print -r -- "$esito" | tee -a "$log"; fallito "la firma non è valida in profondità"; }
print -r -- "$esito" | tee -a "$log"
firma=$(codesign -dvv "$app" 2>&1) || true
print -r -- "$firma" | grep -E "^(Authority=Developer ID Application|TeamIdentifier|Timestamp)" || true
[[ "$firma" == *"Authority=Developer ID Application"* ]] || fallito "non è firmata Developer ID"
[[ "$firma" == *"flags="*"runtime"* ]] || fallito "la firma finale non ha il runtime rinforzato"
versione=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")
build=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app/Contents/Info.plist")

passo "5/6 DMG"
mkdir -p "$lavoro/dmg"
ditto "$app" "$lavoro/dmg/$nome.app"
ln -s /Applications "$lavoro/dmg/Applications"
rm -f "$dmg"
hdiutil create -quiet -volname "$nome" -srcfolder "$lavoro/dmg" -fs APFS -format ULMO "$dmg"
hdiutil verify -quiet "$dmg" || fallito "il DMG non si verifica"

passo "6/6 Controllo dentro il DMG"
# Montato senza finestre del Finder, come lo aprirà chi lo scarica.
montato="$lavoro/montato"
mkdir -p "$montato"
hdiutil attach -quiet -nobrowse -readonly -noautoopen -mountpoint "$montato" "$dmg"
dentro_ok=1
xcrun stapler validate "$montato/$nome.app" > /dev/null 2>&1 || dentro_ok=0
spctl -a -t exec "$montato/$nome.app" 2>/dev/null || dentro_ok=0
[[ -L "$montato/Applications" ]] || dentro_ok=0
hdiutil detach -quiet "$montato" || hdiutil detach -quiet -force "$montato"
(( dentro_ok )) || fallito "l'app dentro il DMG non passa i controlli"

(cd "$uscita" && shasum -a 256 -- *.dmg(N) *.exe(N) > SHA256SUMS.txt)
impronta=$(shasum -a 256 "$dmg" | cut -d' ' -f1)
echo "$dmg"
echo "  $nome $versione (build $build), commit $commit"
echo "  $(stat -f %z "$dmg") byte ($(du -h "$dmg" | cut -f1 | tr -d ' '))"
echo "  SHA-256 $impronta"
