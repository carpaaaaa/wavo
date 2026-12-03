#if DEBUG
import Foundation
import PlayerModels

/// La prova della coda senza finestre: `PROVA_CODA=<file.json>` all'avvio fa girare il lettore per finta su una coda con
/// la stessa canzone due volte, scrive il resoconto ed esce. Prima, arrivato alla seconda, il lettore si credeva alla
/// prima e ripeteva il pezzo di mezzo all'infinito (a, b, a, b...). La stessa regola è provata su Windows in
/// apps/windows/tests/App.Tests/LettoreECronologia.cs.
@MainActor
enum ProvaCoda {
    static func esegui(_ resoconto: String) -> Never {
        func brano(_ chiave: String) -> Track {
            Track(key: chiave, title: chiave.uppercased(), artists: [ArtistRef(name: "Artista")], durationMs: 180_000)
        }
        let lettore = Lettore()
        lettore.perFinta = true
        let (a, b, c) = (brano("a"), brano("b"), brano("c"))
        lettore.suona(a, coda: [a, b, a, c])
        var suonati = [lettore.corrente?.key ?? "-"]
        for _ in 0..<3 {
            lettore.avanti()
            suonati.append(lettore.corrente?.key ?? "-")
        }
        let dopo = lettore.prossimi.map(\.key)
        lettore.indietro()
        let indietro = lettore.corrente?.key ?? "-"
        let bene = suonati == ["a", "b", "a", "c"] && dopo.isEmpty && indietro == "a" && lettore.prossimi.map(\.key) == ["c"]
        let esito: [String: Any] = ["suonati": suonati, "prossimiInFondo": dopo, "indietro": indietro,
                                    "prossimiDopoIndietro": lettore.prossimi.map(\.key), "ok": bene]
        if let dati = try? JSONSerialization.data(withJSONObject: esito, options: [.prettyPrinted, .sortedKeys]) {
            try? dati.write(to: URL(fileURLWithPath: resoconto))
        }
        exit(bene ? 0 : 1)
    }
}
#endif
