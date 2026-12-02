#!/bin/zsh
# Prepara gli installatori Windows da scaricare dal sito e gli aggiornamenti per chi ha già l'app, dal Mac: pubblica il
# client (self-contained, x64 e ARM64) dal commit in cima e lo impacchetta con Velopack (MIT): due Setup.exe e, per
# ogni canale, l'elenco delle versioni con i pacchetti che l'app installata scarica da sola (Stato/Aggiornamenti.cs).
# Nessun PC e nessun giro su GitHub.
#
#   apps/windows/Scripts/pacchetto.sh
#
# Si lavora su una copia del commit in cima (git archive) in ~/Library/Caches/wavo-rilascio/windows: la cartella
# condivisa del progetto non si tocca. Con modifiche non salvate nel client lo script si ferma.
#
# La versione è quella di marchio.json (la scrive apps/mac/Scripts/rilascio.sh, che va lanciato prima: Mac e Windows
# escono con lo stesso numero). Velopack aggiorna solo verso una versione più alta, quindi se quella versione è già
# uscita per Windows lo script si ferma: si rilascia con una versione nuova (rilascio.sh 0.1.2).
#
# Scelte che restano negli installatori (cambiarle dopo vuol dire due installazioni diverse sullo stesso PC):
#   - packId = l'identificativo di marchio.json (com.carpa.wavo): Velopack installa in %LocalAppData%\<packId>, e col
#     nome dell'app finirebbe nella cartella dei dati dell'app (%LocalAppData%\<nome>, App/Stato/Nucleo.cs), che
#     installando e disinstallando verrebbe sostituita;
#   - un canale per architettura (win-x64, win-arm64): l'app installata chiede gli aggiornamenti del suo;
#   - aumid = lo stesso identificativo che l'app dà a sé stessa (Program.cs): collegamenti e barra delle applicazioni
#     restano una voce sola;
#   - WebView2 come requisito: se manca (Windows 10) il Setup lo scarica da Microsoft e lo installa.
#
# Gli aggiornamenti: l'app cerca in <server>/download/windows/releases.<canale>.json (server da marchio.json). Prima
# di impacchettare lo script scarica da lì l'ultima versione uscita (vpk download http): così Velopack fa anche il
# pacchetto delta, la sola differenza dall'ultima versione, e l'elenco nuovo tiene quelle di prima. La prima volta
# l'elenco non c'è e si parte da zero. WAVO_FEED_WINDOWS cambia l'indirizzo (le prove con wrangler dev).
#
# Velopack avvia l'app con --veloapp-install (e --veloapp-uninstall) e aspetta che esca: lo gestisce
# VelopackApp.Build().Run() in testa a Program.Main (pacchetto Velopack in App.csproj, stessa versione di vpk). Senza,
# l'app aprirebbe la finestra, verrebbe chiusa a forza dopo 30 secondi e il Setup mostrerebbe un avviso: lo script si
# ferma. vpk controlla anche lui che l'eseguibile usi Velopack. Lo stesso Run() installa al prossimo avvio
# l'aggiornamento già scaricato.
#
# L'icona è src/App/Assets/AppIcon.ico (Scripts/icona.swift la rifà dall'icona del Mac): va nell'eseguibile, nella
# finestra e nel Setup.
#
# Gli installatori non sono firmati: SmartScreen avvisa finché non c'è una firma (nota Mind «Wavo per Windows»).
#
# Esce in ~/Library/Caches/wavo-rilascio/download/ (fuori da iCloud; WAVO_RILASCIO_CARTELLA per un'altra cartella):
#   <nome>-Setup-x64.exe, <nome>-Setup-arm64.exe  i tasti Download del sito, con SHA256SUMS.txt accanto
#   windows/                                      gli aggiornamenti, da caricare così come sono sotto windows/:
#     releases.win-x64.json, releases.win-arm64.json   gli elenchi che l'app legge
#     RELEASES-win-x64, RELEASES-win-arm64             lo stesso elenco nel formato vecchio di Velopack
#     <packId>-<versione>-win-<arch>-full.nupkg        il pacchetto intero
#     <packId>-<versione>-win-<arch>-delta.nupkg       la differenza dall'ultima versione (non la prima volta)
# Da lì vanno nel bucket R2 del sito: README del sito di Wavo, «Una versione nuova».
set -euo pipefail
repo="$(cd "$(dirname "$0")/../../.." && pwd)"
base="${WAVO_RILASCIO_CARTELLA:-$HOME/Library/Caches/wavo-rilascio}"
lavoro="$base/windows"
uscita="$base/download"
feed_uscita="$uscita/windows"
sorgente="$lavoro/sorgente"
log="$lavoro/pacchetto.log"
dotnet_bin="${DOTNET:-$HOME/.dotnet/dotnet}"
vpk_versione="1.2.161"
# Lo strumento resta nella cartella di sempre anche per le prove: è lo stesso.
vpk_cartella="$HOME/Library/Caches/wavo-rilascio/strumenti/vpk-$vpk_versione"
tfm="net10.0-windows10.0.19041.0"
export DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1 DOTNET_SKIP_FIRST_TIME_EXPERIENCE=1
export DOTNET_ROOT="${DOTNET_ROOT:-$(dirname "$dotnet_bin")}"

passo() { print -P "%B$1%b" }
fallito() {
  { grep -E " error |error [A-Z]+[0-9]+|\[ERR\]|FTL|Unhandled" "$log" 2>/dev/null | sed -E "s|$lavoro/||g" | sort -u | head -30 } || true
  echo "Fermato: $1. Registro completo: $log"
  exit 1
}
[[ -x "$dotnet_bin" ]] || { echo "Fermato: non trovo .NET in $dotnet_bin (DOTNET)."; exit 1 }

sporchi=$(git -C "$repo" status --porcelain -- apps/windows/src apps/windows/Directory.Build.props apps/windows/Marchio.props apps/windows/global.json spec marchio.json)
if [[ -n "$sporchi" ]]; then
  echo "Fermato: nel client Windows ci sono modifiche non salvate in un commit:"; print -r -- "$sporchi"; exit 1
fi
commit=$(git -C "$repo" rev-parse --short HEAD)

rm -rf "$lavoro"
mkdir -p "$sorgente" "$uscita"
: > "$log"
# anche gli script delle piastre: PlayerWeb li prende da Packages/ (senza, le piastre suonavano senza dirlo all'app)
git -C "$repo" archive HEAD apps/windows spec marchio.json Packages/PlayerWeb/Sources/PlayerWeb/Resources | tar -x -C "$sorgente"
win="$sorgente/apps/windows"

marchio() { sed -nE "s|.*<$1>([^<]*)</$1>.*|\1|p" "$win/Marchio.props" | head -1 }
nome=$(marchio AppNome)
id=$(marchio AppId)
versione=$(marchio AppVersione)
[[ -n "$nome" && -n "$id" && -n "$versione" ]] || { echo "Fermato: non leggo AppNome, AppId e AppVersione in apps/windows/Marchio.props."; exit 1 }
[[ "$versione" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || { echo "Fermato: la versione «$versione» non è x.y.z."; exit 1 }
server=$(python3 -I -c "import json,sys; print(json.load(open(sys.argv[1], encoding='utf-8'))['server'].rstrip('/'))" "$sorgente/marchio.json")
feed="${WAVO_FEED_WINDOWS:-$server/download/windows}"

grep -qs "VelopackApp.Build()" "$win/src/App/Program.cs" \
  || { echo "Fermato: Program.Main non avvia VelopackApp: l'installatore aspetterebbe 30 secondi e mostrerebbe un avviso."; exit 1 }
grep -qs "UpdateManager" "$win/src/App/Stato/Aggiornamenti.cs" \
  || { echo "Fermato: l'app non cerca aggiornamenti (Stato/Aggiornamenti.cs): chi la installa resterebbe a questa versione."; exit 1 }
icona="$win/src/App/Assets/AppIcon.ico"
[[ -f "$icona" ]] || { echo "Fermato: manca src/App/Assets/AppIcon.ico (swift apps/windows/Scripts/icona.swift)."; exit 1 }

# Il tipo di processore scritto nell'intestazione di un eseguibile Windows, e se è un'app con finestre.
pe() {
  python3 -I - "$1" <<'PY'
import struct, sys
d = open(sys.argv[1], "rb").read()
if d[:2] != b"MZ":
    sys.exit("non è un eseguibile Windows")
pe = struct.unpack_from("<I", d, 0x3C)[0]
macchina = {0x8664: "x64", 0xAA64: "arm64", 0x14C: "x86"}.get(struct.unpack_from("<H", d, pe + 4)[0], "?")
sottosistema = {2: "finestre", 3: "console"}.get(struct.unpack_from("<H", d, pe + 24 + 68)[0], "?")
print(macchina, sottosistema)
PY
}

# L'icona dentro un eseguibile: c'è se dentro si trova la sua immagine più grande (256 pixel), così com'è nel .ico.
ha_icona() {
  python3 -I - "$icona" "$1" <<'PY'
import struct, sys
ico = open(sys.argv[1], "rb").read()
voci = [struct.unpack_from("<BBBBHHII", ico, 6 + 16 * i) for i in range(struct.unpack_from("<H", ico, 4)[0])]
grande = max(voci, key=lambda v: v[0] or 256)
sys.exit(0 if ico[grande[7]:grande[7] + grande[6]] in open(sys.argv[2], "rb").read() else 1)
PY
}

# Le versioni già nell'elenco di un canale: si ferma se questa c'è già o se ce n'è una più alta.
controlla_elenco() {
  python3 -I - "$1" "$versione" <<'PY'
import json, os, sys
elenco, versione = sys.argv[1], sys.argv[2]
if not os.path.exists(elenco):
    print("nessuna versione uscita, si parte da zero")
    sys.exit(0)
numero = lambda v: tuple(int(p) for p in v.split("+")[0].split("-")[0].split("."))
uscite = sorted({a["Version"] for a in json.load(open(elenco, encoding="utf-8-sig")).get("Assets", [])}, key=numero)
if versione in uscite:
    sys.exit(f"la {versione} è già uscita per Windows: rilascia con una versione nuova (apps/mac/Scripts/rilascio.sh x.y.z)")
if uscite and numero(uscite[-1]) > numero(versione):
    sys.exit(f"è già uscita la {uscite[-1]}, più alta della {versione}")
print("ultima uscita: " + (uscite[-1] if uscite else "nessuna"))
PY
}

# Nell'elenco nuovo devono esserci il pacchetto intero di questa versione e, se c'è, il delta, con misura e impronta.
controlla_uscita() {
  python3 -I - "$1" "$versione" "$2" "${3:-}" <<'PY'
import hashlib, json, os, sys
elenco, versione, intero, delta = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
voci = {a["FileName"]: a for a in json.load(open(elenco, encoding="utf-8-sig")).get("Assets", []) if a.get("Version") == versione}
for percorso, tipo in ((intero, "Full"), (delta, "Delta")):
    if not percorso:
        continue
    voce = voci.get(os.path.basename(percorso))
    if not voce or voce.get("Type") != tipo:
        sys.exit(f"nell'elenco manca {os.path.basename(percorso)} ({tipo})")
    if voce.get("Size") != os.path.getsize(percorso) or voce.get("SHA256", "").lower() != hashlib.sha256(open(percorso, "rb").read()).hexdigest():
        sys.exit(f"misura o impronta di {os.path.basename(percorso)} non tornano con l'elenco")
PY
}

# vpk scarica solo l'ultimo pacchetto intero, quindi il suo elenco nuovo perde le voci più vecchie: si rimettono quelle
# dell'elenco online (i file sono ancora nel bucket), così chi salta una versione aggiorna coi delta in fila.
unisci_elenco() {
  [[ -f "$2" ]] || return 0
  python3 -I - "$1" "$2" <<'PY'
import json, sys
nuovo, online = sys.argv[1], sys.argv[2]
dati = json.load(open(nuovo, encoding="utf-8-sig"))
presenti = {a["FileName"] for a in dati["Assets"]}
dati["Assets"] += [a for a in json.load(open(online, encoding="utf-8-sig")).get("Assets", []) if a["FileName"] not in presenti]
open(nuovo, "w", encoding="utf-8").write(json.dumps(dati, separators=(",", ":")))
PY
}

passo "1/5 Velopack $vpk_versione"
vpk="$vpk_cartella/vpk"
if [[ ! -x "$vpk" ]]; then
  "$dotnet_bin" tool install vpk --version "$vpk_versione" --tool-path "$vpk_cartella" >> "$log" 2>&1 || fallito "l'installazione di vpk"
fi
"$vpk" --help > /dev/null 2>&1 || fallito "vpk non parte (DOTNET_ROOT=$DOTNET_ROOT)"

passo "2/5 Le versioni già uscite, da $feed"
# Prima di compilare, per fermarsi subito se questa versione è già uscita: 404 vuol dire che per Windows non è
# ancora uscito niente, qualunque altro errore ferma lo script.
for arch in x64 arm64; do
  uscite="$lavoro/uscite.win-$arch.json"
  codice=$(curl -sS --max-time 60 -o "$uscite" -w '%{http_code}' "$feed/releases.win-$arch.json" 2>> "$log") || codice=000
  case "$codice" in
    200) ;;
    404) rm -f "$uscite" ;;
    *) fallito "non riesco a leggere $feed/releases.win-$arch.json (risposta $codice)" ;;
  esac
  esito=$(controlla_elenco "$uscite" 2>&1) || { echo "Fermato: $esito"; exit 1 }
  echo "  win-$arch: $esito"
done

passo "3/5 Pubblicazione del commit $commit, versione $versione (x64 e ARM64)"
for arch in x64 arm64; do
  "$dotnet_bin" publish "$win/src/App" -c Release -f "$tfm" -r "win-$arch" --self-contained \
    -p:ArtifactsPath="$lavoro/artifacts" -o "$lavoro/publish/win-$arch" >> "$log" 2>&1 || fallito "la pubblicazione per $arch"
  exe="$lavoro/publish/win-$arch/$nome.exe"
  [[ -f "$exe" ]] || fallito "manca $nome.exe nella pubblicazione per $arch"
  [[ "$(pe "$exe")" == "$arch finestre" ]] || fallito "$nome.exe per $arch è «$(pe "$exe")»"
  # Le librerie native senza le quali l'app non parte: devono esserci e per lo stesso processore.
  for nativa in WebView2Loader.dll libSkiaSharp.dll libHarfBuzzSharp.dll av_libglesv2.dll; do
    [[ -f "$lavoro/publish/win-$arch/$nativa" ]] || fallito "manca $nativa nella pubblicazione per $arch"
    [[ "$(pe "$lavoro/publish/win-$arch/$nativa")" == "$arch "* ]] || fallito "$nativa per $arch è «$(pe "$lavoro/publish/win-$arch/$nativa")»"
  done
  [[ -f "$lavoro/publish/win-$arch/Velopack.dll" ]] || fallito "manca Velopack.dll nella pubblicazione per $arch"
  for script in deck guard sound; do
    grep -aq "PlayerWeb.Resources.$script.js" "$lavoro/publish/win-$arch/PlayerWeb.dll" || fallito "PlayerWeb.dll per $arch non contiene $script.js"
  done
  ha_icona "$exe" || fallito "$nome.exe per $arch non ha l'icona"
  echo "  win-$arch: $(ls "$lavoro/publish/win-$arch" | wc -l | tr -d ' ') file, $(du -sh "$lavoro/publish/win-$arch" | cut -f1 | tr -d ' ')"
done

passo "4/5 Installatori e aggiornamenti"
# Una cartella sola per i due canali: i nomi dei file hanno dentro il canale.
pacchi="$lavoro/velopack"
mkdir -p "$pacchi"
rm -rf "$feed_uscita"
mkdir -p "$feed_uscita"
for arch in x64 arm64; do
  # L'ultimo pacchetto intero uscito, da cui vpk pack fa il delta e riprende l'elenco (la prima volta niente).
  "$vpk" download http --url "$feed" --channel "win-$arch" --outputDir "$pacchi" --allowEmptyChannel >> "$log" 2>&1 \
    || fallito "non riesco a scaricare l'ultima versione uscita da $feed (canale win-$arch)"
  # [win]: si impacchetta per Windows anche dal Mac (senza firma: --signParams vuole Windows).
  "$vpk" '[win]' pack --packId "$id" --packVersion "$versione" --packTitle "$nome" --packAuthors "Char Studio" \
    --packDir "$lavoro/publish/win-$arch" --mainExe "$nome.exe" --runtime "win-$arch" --channel "win-$arch" \
    --framework webview2 --aumid "$id" --noPortable --icon "$icona" \
    --outputDir "$pacchi" >> "$log" 2>&1 || fallito "Velopack per $arch"
  setup=("$pacchi"/*-win-$arch-Setup.exe(N))
  (( ${#setup} == 1 )) || fallito "Velopack per $arch non ha fatto un Setup.exe solo"
  # Quello che il Setup installerà: identificativo, titolo, canale, voce della barra e WebView2.
  nupkg=("$pacchi"/*-$versione-win-$arch-full.nupkg(N))
  (( ${#nupkg} == 1 )) || fallito "manca il pacchetto completo per $arch"
  delta=("$pacchi"/*-$versione-win-$arch-delta.nupkg(N))
  manifesto=$(unzip -p "${nupkg[1]}" '*.nuspec')
  for atteso in "<id>$id</id>" "<version>$versione</version>" "<title>$nome</title>" "<channel>win-$arch</channel>" \
                "<mainExe>$nome.exe</mainExe>" "webview2" "$id"; do
    [[ "$manifesto" == *"$atteso"* ]] || { print -r -- "$manifesto" >> "$log"; fallito "nel pacchetto per $arch manca $atteso"; }
  done
  [[ "$manifesto" == *"<shortcutAumid>$id</shortcutAumid>"* ]] || { print -r -- "$manifesto" >> "$log"; fallito "nel pacchetto per $arch la voce della barra non è $id"; }
  [[ "$(pe "${setup[1]}")" == "$arch "* ]] || fallito "il Setup per $arch è «$(pe "${setup[1]}")»"
  ha_icona "${setup[1]}" || fallito "il Setup per $arch non ha l'icona"
  unisci_elenco "$pacchi/releases.win-$arch.json" "$lavoro/uscite.win-$arch.json" || fallito "l'elenco di win-$arch non si unisce a quello online"
  esito=$(controlla_uscita "$pacchi/releases.win-$arch.json" "${nupkg[1]}" "${delta[1]:-}" 2>&1) || fallito "$esito"
  cp "${setup[1]}" "$uscita/$nome-Setup-$arch.exe"
  # Per il bucket solo quello che è nuovo: i pacchetti delle versioni prima sono già online.
  cp "$pacchi/releases.win-$arch.json" "${nupkg[1]}" $delta "$feed_uscita/"
  [[ -f "$pacchi/RELEASES-win-$arch" ]] && cp "$pacchi/RELEASES-win-$arch" "$feed_uscita/"
  echo "  win-$arch: $(basename "${nupkg[1]}")${delta:+ e $(basename "${delta[1]}")}"
done

passo "5/5 Impronte"
(cd "$uscita" && shasum -a 256 -- *.dmg(N) *.exe(N) > SHA256SUMS.txt)
for arch in x64 arm64; do
  f="$uscita/$nome-Setup-$arch.exe"
  echo "$f"
  echo "  $nome $versione, commit $commit, $(pe "$f"), $(stat -f %z "$f") byte ($(du -h "$f" | cut -f1 | tr -d ' '))"
  echo "  SHA-256 $(shasum -a 256 "$f" | cut -d' ' -f1)"
done
echo "$feed_uscita (da caricare sotto windows/, gli elenchi .json per ultimi):"
ls -1 "$feed_uscita" | sed 's/^/  /'
echo "Non firmati: SmartScreen avvisa al primo avvio."
