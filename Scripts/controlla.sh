#!/bin/zsh
# Controlla tutto il progetto in un colpo: le prove dei pacchetti e del server, la build dell'app e le regole di casa
# (niente trattini lunghi, niente nomi che non devono comparire). Esce con errore al primo controllo che non passa.
#
#   Scripts/controlla.sh           tutto
#   Scripts/controlla.sh regole    solo le regole di casa (veloce)
set -uo pipefail
cd "$(dirname "$0")/.."
rosso=0
esito() { if [[ $1 -eq 0 ]]; then echo "  ok   $2"; else echo "  NO   $2"; rosso=1; fi }

echo "Regole di casa"
# I nostri file di testo, senza dipendenze, build e immagini.
file=$(git ls-files --cached --others --exclude-standard 2>/dev/null | grep -E '\.(swift|js|mjs|json|jsonc|md|sql|sh|yml|html|css|cs|axaml|xaml|csproj|slnx|props|ps1)$' | grep -v -E '(^|/)(node_modules|\.build|\.wrangler|bin|obj|artifacts)/' | grep -v '^LICENSE')
# 1. Trattini lunghi e medi: mai, in nessun testo.
trovati=$(echo "$file" | tr '\n' '\0' | xargs -0 grep -l -F -e '—' -e '–' 2>/dev/null | grep -v 'Scripts/controlla.sh')
[[ -z "$trovati" ]]; esito $? "nessun trattino lungo${trovati:+ (in: $(echo $trovati | tr '\n' ' '))}"
# 2. Il nome che non deve comparire nel progetto (scritto a pezzi per non comparire nemmeno qui).
vietato="lin""er"
trovati=$(echo "$file" | tr '\n' '\0' | xargs -0 grep -il -w "$vietato" 2>/dev/null)
[[ -z "$trovati" ]]; esito $? "nessun nome vietato${trovati:+ (in: $(echo $trovati | tr '\n' ' '))}"
# 3. Le curve dell'equalizzatore: la copia dentro il pacchetto audio è uguale all'originale.
if [[ -f Packages/PlayerAudio/Sources/PlayerDSP/Resources/eq-presets.json ]]; then
  cmp -s spec/eq-presets.json Packages/PlayerAudio/Sources/PlayerDSP/Resources/eq-presets.json; esito $? "curve dell'equalizzatore allineate"
fi
[[ "${1:-}" == "regole" ]] && exit $rosso

echo "Pacchetti"
for pacchetto in Packages/*(/); do
  [[ -f "$pacchetto/Package.swift" ]] || continue
  uscita=$(cd "$pacchetto" && swift test 2>&1 | tail -3)
  echo "$uscita" | grep -q -E "passed|Executed .* with 0 failures"; esito $? "$(basename $pacchetto): $(echo "$uscita" | grep -E 'Test run|Executed' | tail -1 | sed 's/^[^T]*//')"
done

echo "Server"
if [[ -f server/package.json ]]; then
  uscita=$(cd server && npm test 2>&1 | tail -12)
  echo "$uscita" | grep -q -E "^# fail 0|ℹ fail 0"; esito $? "server: $(echo "$uscita" | grep -E 'pass [0-9]+' | tail -1)"
fi

echo "Client Windows"
dotnet_bin="${DOTNET:-$HOME/.dotnet/dotnet}"
if [[ -x "$dotnet_bin" && -f apps/windows/Player.slnx ]]; then
  # Sul Mac si compila anche la parte Windows (senza eseguirla) e girano tutte le prove che non chiedono Windows.
  uscita=$(cd apps/windows && "$dotnet_bin" test Player.slnx 2>&1 | tail -40)
  ! echo "$uscita" | grep -q -E "error|Failed!|Fallito"; esito $? "client Windows: $(echo "$uscita" | grep -c -E '^Passed!|Superato!') gruppi di prove verdi"
else
  echo "  --   client Windows: .NET non trovato (DOTNET o ~/.dotnet/dotnet)"
fi

echo "App Mac"
uscita=$(cd apps/mac && Scripts/build.sh 2>&1 | tail -3)
echo "$uscita" | grep -q "\.app$"; esito $? "build dell'app"

exit $rosso
