import Foundation

// Scrive tutti i file di `spec/fixtures`. La cartella si trova da dove sta questo file, non da dove lo si lancia;
// un argomento la cambia (`swift run --package-path spec/genera genera /altra/cartella`).
let spec = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()   // genera (sorgenti)
    .deletingLastPathComponent()   // Sources
    .deletingLastPathComponent()   // genera (pacchetto)
    .deletingLastPathComponent()   // spec
let uscita = CommandLine.arguments.count > 1 ? URL(fileURLWithPath: CommandLine.arguments[1]) : spec.appendingPathComponent("fixtures")
try FileManager.default.createDirectory(at: uscita, withIntermediateDirectories: true)

try scrivi("normalize.json", normalizzazione(), in: uscita)
try scrivi("matcher.json", confronto(), in: uscita)
try scrivi("track-keys.json", chiavi(), in: uscita)
try scrivi("song-identity.json", stessaCanzone(), in: uscita)
try scrivi("lyrics-lrc.json", testiLRC(), in: uscita)
try scrivi("lyrics-lyricsfile.json", testiFileParole(), in: uscita)
try scrivi("lyrics-ttml.json", testiTTML(), in: uscita)
try scrivi("lyrics-timing.json", tempiDelTesto(), in: uscita)
try scrivi("lyrics-choice.json", await sceltaDelTesto(), in: uscita)
try scrivi("lyrics-service.json", await serviziTesti(), in: uscita)
try scrivi("eq.json", try equalizzatore(presets: spec.appendingPathComponent("eq-presets.json")), in: uscita)
try scrivi("loudness.json", volumePercepito(), in: uscita)
try scrivi("normalization.json", normalizzazioneVolume(), in: uscita)
try scrivi("fades.json", dissolvenze(), in: uscita)
try scrivi("taste.json", gusti(), in: uscita)
try scrivi("discovery.json", await scoperta(), in: uscita)
