#!/bin/zsh
# Prepara gli installatori Windows da scaricare dal sito, dal Mac: pubblica il client (self-contained, x64 e ARM64)
# dal commit in cima e lo impacchetta con Velopack (MIT) in due Setup.exe. Nessun PC e nessun giro su GitHub.
#
#   apps/windows/Scripts/pacchetto.sh
#
# Si lavora su una copia del commit in cima (git archive) in ~/Library/Caches/wavo-rilascio/windows: la cartella
# condivisa del progetto non si tocca. Con modifiche non salvate nel client lo script si ferma.
#
# Scelte che restano negli installatori (cambiarle dopo vuol dire due installazioni diverse sullo stesso PC):
#   - packId = l'identificativo di marchio.json (com.carpa.wavo): Velopack installa in %LocalAppData%\<packId>, e col
#     nome dell'app finirebbe nella cartella dei dati dell'app (%LocalAppData%\<nome>, App/Stato/Nucleo.cs), che
#     installando e disinstallando verrebbe sostituita;
#   - un canale per architettura (win-x64, win-arm64), per gli aggiornamenti di domani;
#   - aumid = lo stesso identificativo che l'app dà a sé stessa (Program.cs): collegamenti e barra delle applicazioni
#     restano una voce sola;
#   - WebView2 come requisito: se manca (Windows 10) il Setup lo scarica da Microsoft e lo installa.
#
# Velopack avvia l'app con --veloapp-install (e --veloapp-uninstall) e aspetta che esca; un'app che non lo sa apre la
# finestra, viene chiusa a forza dopo 30 secondi e il Setup mostra un avviso. Finché Program.Main non chiama
# VelopackApp.Build().Run() (la strada giusta, nel codice dell'app), lo script mette nella sola copia di build un file
# che esce subito con quei parametri, prima di Main. Quando nel client c'è VelopackApp, il file non si aggiunge più.
#
# Gli installatori non sono firmati: SmartScreen avvisa finché non c'è una firma (nota Mind «Wavo per Windows»).
#
# Esce in ~/Library/Caches/wavo-rilascio/download/<nome>-Setup-x64.exe e <nome>-Setup-arm64.exe (fuori da iCloud), con
# SHA256SUMS.txt accanto. Da lì vanno nel bucket R2 del sito: README del sito di Wavo, «Pubblicare».
set -euo pipefail
repo="$(cd "$(dirname "$0")/../../.." && pwd)"
base="$HOME/Library/Caches/wavo-rilascio"
lavoro="$base/windows"
uscita="$base/download"
sorgente="$lavoro/sorgente"
log="$lavoro/pacchetto.log"
dotnet_bin="${DOTNET:-$HOME/.dotnet/dotnet}"
vpk_versione="1.2.161"
vpk_cartella="$base/strumenti/vpk-$vpk_versione"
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
git -C "$repo" archive HEAD apps/windows spec | tar -x -C "$sorgente"
win="$sorgente/apps/windows"

marchio() { sed -nE "s|.*<$1>([^<]*)</$1>.*|\1|p" "$win/Marchio.props" | head -1 }
nome=$(marchio AppNome)
id=$(marchio AppId)
versione=$(marchio AppVersione)
[[ -n "$nome" && -n "$id" && -n "$versione" ]] || { echo "Fermato: non leggo AppNome, AppId e AppVersione in apps/windows/Marchio.props."; exit 1 }

if grep -rqs "VelopackApp" "$win/src/App" --include='*.cs'; then
  ganci=0
else
  ganci=1
  cat > "$win/src/App/GanciInstallatore.g.cs" <<'CS'
// Generato da apps/windows/Scripts/pacchetto.sh nella sola copia di build degli installatori: non sta nel repo.
// L'installatore avvia l'app con --veloapp-install o --veloapp-uninstall e aspetta che esca: qui si esce subito,
// prima di Main. Quando Program.Main chiamerà VelopackApp.Build().Run(), lo script non aggiunge più questo file.
using System.Runtime.CompilerServices;

namespace App;

static class GanciInstallatore
{
#pragma warning disable CA2255
    [ModuleInitializer]
    internal static void Controlla()
    {
        foreach (var parametro in Environment.GetCommandLineArgs())
        {
            if (parametro.StartsWith("--veloapp-", StringComparison.Ordinal)) Environment.Exit(0);
        }
    }
#pragma warning restore CA2255
}
CS
fi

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

passo "1/4 Velopack $vpk_versione"
vpk="$vpk_cartella/vpk"
if [[ ! -x "$vpk" ]]; then
  "$dotnet_bin" tool install vpk --version "$vpk_versione" --tool-path "$vpk_cartella" >> "$log" 2>&1 || fallito "l'installazione di vpk"
fi
"$vpk" --help > /dev/null 2>&1 || fallito "vpk non parte (DOTNET_ROOT=$DOTNET_ROOT)"

passo "2/4 Pubblicazione del commit $commit (x64 e ARM64)"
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
  if (( ganci )); then
    LC_ALL=C grep -q "$(printf -- '--veloapp-' | iconv -f UTF-8 -t UTF-16LE)" "$lavoro/publish/win-$arch/$nome.dll" \
      || fallito "nella pubblicazione per $arch manca l'uscita per l'installatore"
  fi
  echo "  win-$arch: $(ls "$lavoro/publish/win-$arch" | wc -l | tr -d ' ') file, $(du -sh "$lavoro/publish/win-$arch" | cut -f1 | tr -d ' ')"
done

passo "3/4 Installatori"
icona=()
[[ -f "$win/src/App/Assets/AppIcon.ico" ]] && icona=(--icon "$win/src/App/Assets/AppIcon.ico")
for arch in x64 arm64; do
  pacchi="$lavoro/velopack/win-$arch"
  # [win]: da Velopack 0.0.1053 si impacchetta per Windows anche dal Mac (senza firma: --signParams vuole Windows).
  "$vpk" '[win]' pack --packId "$id" --packVersion "$versione" --packTitle "$nome" --packAuthors "Char Studio" \
    --packDir "$lavoro/publish/win-$arch" --mainExe "$nome.exe" --runtime "win-$arch" --channel "win-$arch" \
    --framework webview2 --aumid "$id" --noPortable --skipVeloAppCheck "${icona[@]}" \
    --outputDir "$pacchi" >> "$log" 2>&1 || fallito "Velopack per $arch"
  setup=("$pacchi"/*-Setup.exe(N))
  (( ${#setup} == 1 )) || fallito "Velopack per $arch non ha fatto un Setup.exe solo"
  # Quello che il Setup installerà: identificativo, titolo, canale, voce della barra e WebView2.
  nupkg=("$pacchi"/*-full.nupkg(N))
  (( ${#nupkg} == 1 )) || fallito "manca il pacchetto completo per $arch"
  manifesto=$(unzip -p "${nupkg[1]}" '*.nuspec')
  for atteso in "<id>$id</id>" "<version>$versione</version>" "<title>$nome</title>" "<channel>win-$arch</channel>" \
                "<mainExe>$nome.exe</mainExe>" "webview2" "$id"; do
    [[ "$manifesto" == *"$atteso"* ]] || { print -r -- "$manifesto" >> "$log"; fallito "nel pacchetto per $arch manca $atteso"; }
  done
  [[ "$manifesto" == *"<shortcutAumid>$id</shortcutAumid>"* ]] || { print -r -- "$manifesto" >> "$log"; fallito "nel pacchetto per $arch la voce della barra non è $id"; }
  [[ "$(pe "${setup[1]}")" == "$arch "* ]] || fallito "il Setup per $arch è «$(pe "${setup[1]}")»"
  cp "${setup[1]}" "$uscita/$nome-Setup-$arch.exe"
done

passo "4/4 Impronte"
(cd "$uscita" && shasum -a 256 -- *.dmg(N) *.exe(N) > SHA256SUMS.txt)
for arch in x64 arm64; do
  f="$uscita/$nome-Setup-$arch.exe"
  echo "$f"
  echo "  $nome $versione, commit $commit, $(pe "$f"), $(stat -f %z "$f") byte ($(du -h "$f" | cut -f1 | tr -d ' '))"
  echo "  SHA-256 $(shasum -a 256 "$f" | cut -d' ' -f1)"
done
(( ganci )) && echo "Nota: l'uscita per l'installatore è stata aggiunta solo alla copia di build (in Program.Main manca VelopackApp)."
echo "Non firmati: SmartScreen avvisa al primo avvio."
