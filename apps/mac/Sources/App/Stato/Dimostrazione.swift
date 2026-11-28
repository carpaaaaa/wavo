import Foundation
import PlayerCore
import PlayerModels

/// Dati di prova per vedere l'interfaccia piena finché account e amici veri non sono collegati:
/// le classifiche del catalogo per copertine e titoli, persone inventate per il resto.
/// Da togliere quando ogni pagina legge dai servizi veri.
@MainActor
enum Dimostrazione {
    static func carica(in app: AppModel) async {
        // Copertine e titoli vengono dalle classifiche del catalogo vero.
        let classifiche = try? await app.nucleo.catalogo.charts()
        let tracce = classifiche?.tracks ?? []
        let album = classifiche?.albums ?? []

        app.perTe = tracce
        app.riprendi = Array(album.prefix(6))
        // La cronologia di prova: gli ascolti di chi guarda la Home, di tre generi, con qualche canzone ripetuta.
        // `PROVA_NUOVO=1` la lascia vuota: è chi comincia adesso, e la Home si riempie solo dalle classifiche.
        if Prova.valore("PROVA_NUOVO") == nil {
            var recenti: [Track] = []
            var generi: [String: [Genre]] = [:]
            for (genere, quanti) in [(Genre(id: 152, name: "Rock"), 14), (Genre(id: 106, name: "Electro"), 8), (Genre(id: 116, name: "Rap/Hip Hop"), 6)] {
                let brani = (try? await app.nucleo.catalogo.genreCharts(id: genere.id, limit: 24).tracks) ?? []
                for brano in brani.prefix(quanti) {
                    recenti.append(brano)
                    if let album = brano.album?.id { generi[album] = [genere] }
                }
            }
            app.cronologia.riempi(con: recenti, generi: generi, ripetuti: Array(recenti.filter { $0.album != nil }.prefix(7)))
            // i giorni di ascolto per «Year in music» e i gusti degli amici, in parte uguali ai miei
            app.diario.riempi(con: DiarioDiProva.libro(brani: recenti))
            ProvaGusti.artistiComuni = Taste.topArtists(plays: app.cronologia.ascolti, limit: 20).map(\.artist.name)
            ProvaGusti.braniComuni = app.cronologia.piuAscoltate(8)
        }
        app.playlist = zip(["notti in tangenziale", "buonumore", "da corsa", "rap ita", "chitarre", "piano piano", "compiti", "estate 26"], album.dropFirst(2))
            .map { PlaylistBreve(id: $0.0, nome: $0.0, copertina: $0.1.artwork) }
        // Persone, profilo e amici vengono dal mondo di prova, che riusa le stesse classifiche.
        MondoProva.comune.usa(brani: tracce, album: album)
        app.amici = (try? await app.servizi.sociale.amiciInAscolto()) ?? []
        app.profilo = try? await app.servizi.sociale.profilo(handle: nil)
    }

    /// Versi inventati, con il tempo di ogni parola stimato dalle sillabe: solo per provare il movimento.
    static func versi() -> [RigaATempo] {
        let testo = ["Scendo piano lungo il viale", "le finestre accese a metà", "ogni passo tiene il tempo", "di una radio che non sa",
                     "Resta ancora un altro giro", "finché il disco non si ferma", "c'è una luce sopra il mare", "che somiglia a casa mia",
                     "Scendo piano, non mi volto", "la città respira piano"]
        var orologio = 1.2
        var righe: [RigaATempo] = []
        for (posto, verso) in testo.enumerated() {
            let parole = verso.split(separator: " ").map(String.init)
            let pesi = parole.map { parola in max(1, Double(parola.lowercased().filter { "aeiouàèéìòù".contains($0) }.count)) }
            let totale = pesi.reduce(0, +)
            let durata = min(3.4, totale * 0.27 + 0.3)
            var t = orologio
            var a: [ParolaATempo] = []
            for (parola, peso) in zip(parole, pesi) {
                let d = durata * peso / totale
                a.append(ParolaATempo(testo: parola, inizio: t, fine: t + d))
                t += d
            }
            righe.append(RigaATempo(id: posto, inizio: orologio, fine: t, parole: a))
            orologio = t + (posto % 4 == 3 ? 1.5 : 0.5)
        }
        return righe
    }
}
