# Regole per chi lavora sul client Windows

Il client Windows è una seconda app nativa, in C# .NET 10 con Avalonia 12.2, che fa le stesse cose dell'app Mac
(`apps/mac`, SwiftUI) e dei pacchetti Swift (`Packages/`). Il Swift è il riferimento: si traduce, non si reinventa.
Lo studio che ha deciso la strada è nella nota Mind «Wavo per Windows».

## Strumenti

- .NET: `~/.dotnet/dotnet` (SDK 10.0.404). Prima dei comandi: `export DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1`.
- Si compila e si prova dal Mac: `dotnet test tests/<Progetto>.Tests`. La parte Windows (`$(WindowsTfm)`) si compila
  anche qui grazie a `EnableWindowsTargeting`, ma gira solo su Windows (GitHub Actions o il PC di carpa).
- Quando più agenti lavorano insieme, ognuno compila con una cartella sua:
  `-p:ArtifactsPath=$HOME/Library/Caches/player-windows/agente-<nome>`.

## Cosa non si tocca

- `Directory.Build.props`, `global.json`, `Player.slnx`, `tests/Directory.Build.props`, `Marchio.props`,
  `src/App/Marchio.g.cs` (generati da `Scripts/applica-marchio.sh`).
- `src/PlayerModels` è finito: se serve aggiungere qualcosa, lo si chiede, non lo si cambia.
- Tutto fuori dalle proprie cartelle. `Packages/` e `apps/mac` si leggono soltanto.
- Mai commit, stash, reset o cambi di ramo: la cartella è condivisa con altre sessioni.
- L'import è stato riprogettato (commit `09be766`, note in `apps/mac/NOTES-import.md`): si entra con l'account
  Spotify, YouTube Music o Apple Music. Su Windows Spotify e YouTube passano da WebView2 come sul Mac; Apple Music non
  ha MusicKit su Windows e resta fuori (si usa il file XML della libreria).

## Regole di casa (le controlla `Scripts/controlla.sh regole`)

- Nessun trattino lungo né medio, in nessun file (codice, commenti, testi, markdown). Si usa il trattino semplice o si
  riscrive la frase.
- Mai scrivere il nome dell'app di riferimento (la parola vietata è in `Scripts/controlla.sh`, scritta a pezzi).
- Il nome del prodotto non compare nel codice: sta solo in `marchio.json` e arriva da `App.Marchio`. I moduli hanno
  nomi neutri, uguali ai pacchetti Swift (`PlayerModels`, `PlayerCore`, `PlayerCloud`, `PlayerDSP`, `PlayerAudio`,
  `PlayerWeb`, `PlayerWindows`; l'app è `App`).
- Nomi: quelli del Swift portati in C# (PascalCase), quelli italiani restano italiani (`Lettore`, `Cronologia`).
  Commenti in italiano, semplici. Testi visibili a chi usa l'app in inglese americano, frasi brevi, iniziale maiuscola
  solo alla prima parola, come sul Mac.
- JSON: sempre `PlayerModels.Json.Options`; nomi dei campi identici a quelli del Swift e del server (`docs/API.md`).
- Rete: un `HttpClient` iniettabile (prove con un `HttpMessageHandler` finto). Le prove che vanno in rete restano
  spente di base, come nel Swift, e **mai** contro `wavo.charstudio.app`.
- Prove: si traducono anche le prove Swift (xUnit v3, `[Fact]`). Una prova Swift che non ha senso su .NET si salta
  dicendo perché nel rapporto.
- Prove invisibili: niente finestre sullo schermo di carpa. L'interfaccia si prova con Avalonia headless.
- Concorrenza: `async`/`Task`; un actor diventa una classe con `SemaphoreSlim` o `lock`; `AsyncStream` diventa
  `IAsyncEnumerable` o `Channel`. Le librerie non danno per scontato un thread dell'interfaccia.

## A fine lavoro

Prove verdi del proprio progetto, poi un rapporto breve: file fatti, quante prove contro quante nel Swift, cosa non è
stato portato e perché, le scelte di API che l'interfaccia deve conoscere.
