#!/bin/zsh
# Compila l'app Mac. La cartella di build sta fuori dal Desktop: i permessi del Desktop bloccano i processi di Xcode.
#
#   Scripts/build.sh            build di sviluppo
#   Scripts/build.sh release    build ottimizzata
#   Scripts/build.sh install    build ottimizzata e copia in /Applications
set -euo pipefail
cd "$(dirname "$0")/.."

config="Debug"
[[ "${1:-}" == "release" || "${1:-}" == "install" ]] && config="Release"
build="${PLAYER_BUILD_DIR:-$HOME/Library/Caches/player-build}"

../../Scripts/applica-marchio.sh > /dev/null
xcodegen generate --quiet

log="$build/ultima-build.log"
mkdir -p "$build"
if ! xcodebuild -project Player.xcodeproj -scheme Player -configuration "$config" \
    -derivedDataPath "$build" -destination 'platform=macOS,arch=arm64' build > "$log" 2>&1; then
  grep -E "error:|\*\* BUILD FAILED" "$log" | sed -E 's|/Users/[^ ]*/apps/mac/||' | sort -u | head -40
  echo "Build fallita. Registro completo: $log"
  exit 1
fi

nome="$(grep -E '^APP_NOME' Config/Identita.xcconfig | sed -E 's/^[^=]*=[[:space:]]*//')"
app="$build/Build/Products/$config/$nome.app"
echo "$app"

if [[ "${1:-}" == "install" ]]; then
  dest="/Applications/$nome.app"
  pkill -x "$nome" 2>/dev/null || true
  rm -rf "$dest"
  ditto "$app" "$dest"
  # ditto conserva le date: senza questi touch il Mac mostra l'icona vecchia.
  touch "$dest" "$dest/Contents" "$dest/Contents/Info.plist" "$dest/Contents/Resources" 2>/dev/null || true
  echo "installata in $dest"
fi
