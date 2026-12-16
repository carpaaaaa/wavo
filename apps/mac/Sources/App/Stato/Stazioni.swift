import Foundation
import PlayerCore
import PlayerModels
import SwiftUI

/// Una stazione della pagina Radio: una radio a tema del catalogo, col nome nostro e i generi a cui somiglia.
struct Stazione: Identifiable, Hashable, Sendable {
    let id: Int
    let nome: String
    /// I generi del catalogo (gli stessi numeri di `Cronologia.generi`) con cui la stazione va d'accordo: la mettono
    /// più in alto a chi li ascolta.
    let generi: [Int]
}

/// La pagina Radio («Su misura», scelta sulla tavola del 13 dic): in cima «Your station», una radio fatta dagli
/// artisti che ascolto di più; sotto le stazioni a tema del catalogo, prima quelle più vicine ai miei gusti.
///
/// Ogni stazione del catalogo è un elenco chiuso, da 40 a 126 brani (misurato il 13 dic), che a ogni domanda arriva in
/// un ordine diverso. Mentre una suona, il rifornimento del lettore chiede prima i suoi brani non ancora passati e,
/// finiti quelli, la radio di un artista già passato in onda: così non si ferma e resta nello stesso genere.
/// «Your station» invece continua coi simili («Autoplay»), come la radio di un brano: è già fatta dai miei gusti.
@MainActor @Observable
final class Stazioni {
    /// I mood, provati uno per uno sul catalogo il 13 dic: rispondono tutti, con le copertine, e il nome dice quello
    /// che suonano davvero (a fianco qualche artista sentito nella prova).
    static let mood: [Stazione] = [
        Stazione(id: 40822, nome: "Late night", generi: [165, 85, 132]),     // Frank Ocean, Bon Iver, Sufjan Stevens
        Stazione(id: 38225, nome: "Focus", generi: [106, 85]),               // Jon Hopkins, Susumu Yokota, Caterina Barbieri
        Stazione(id: 39041, nome: "Feel good", generi: [169, 165, 106]),     // Steve Lacy, Jungle, Grace Jones
        Stazione(id: 39051, nome: "Sad songs", generi: [132, 85]),           // Adele, Coldplay, Lana Del Rey
        Stazione(id: 30951, nome: "Party", generi: [113, 106]),              // HUGEL, Ofenbach, Alok
        Stazione(id: 37091, nome: "Sunday morning", generi: [466, 85]),      // First Aid Kit, Fleet Foxes, Cat Stevens
    ]

    /// Le stazioni di genere, sotto i mood.
    static let generi: [Stazione] = [
        Stazione(id: 31061, nome: "Pop", generi: [132]),
        Stazione(id: 30991, nome: "Hip-hop", generi: [116]),
        Stazione(id: 30881, nome: "R&B", generi: [165]),
        Stazione(id: 37765, nome: "Rock classics", generi: [152, 153]),
        Stazione(id: 30771, nome: "Indie", generi: [85]),
        Stazione(id: 30621, nome: "Electronic", generi: [106, 113]),
        Stazione(id: 30861, nome: "Soul", generi: [169, 153]),
        Stazione(id: 38305, nome: "The '80s", generi: [132, 152]),
        Stazione(id: 31031, nome: "Jazz", generi: [129]),
        Stazione(id: 31091, nome: "Reggae", generi: [144]),
    ]

    static let tutte = mood + generi

    /// Quanti brani si chiedono a una stazione per le tessere e per partire.
    static let braniPerVolta = 25
    /// Quanti se ne chiedono dopo: con 100 arriva tutto l'elenco della stazione (quasi sempre), che si mescola.
    static let braniPerRifornimento = 100

    /// I brani già avuti da ogni stazione: le copertine e gli artisti delle tessere, e i primi brani quando parte.
    private(set) var anteprime: [Int: [Track]] = [:]
    /// I brani nuovi chiesti mentre una stazione suona: diventano le sue anteprime la prossima volta che la pagina si
    /// apre, così la tessera non cambia sotto il dito.
    private var prossime: [Int: [Track]] = [:]
    /// Le stazioni che hanno risposto senza brani: non si mostrano (un catalogo di un altro paese può non averle).
    private(set) var vuote: Set<Int> = []
    /// L'ordine sui gusti, fatto una volta ogni volta che la pagina (o la Home) si apre: mentre la si guarda non cambia.
    private(set) var ordineMood: [Stazione] = Stazioni.mood
    private(set) var ordineGeneri: [Stazione] = Stazioni.generi

    /// «Your station»: i brani e gli artisti da cui nasce.
    private(set) var tua: [Track] = []
    private(set) var artistiTua: [String] = []
    /// Gli artisti che ascolto di più, in minuscolo: servono a scegliere i nomi sotto le tessere.
    private var conosciuti: [String: Double] = [:]

    /// La stazione che sta suonando (−1 per «Your station») e i brani che le appartengono.
    private(set) var inOnda: Int?
    private var braniInOnda: Set<String> = []
    /// Cresce a ogni stazione scelta: una risposta arrivata tardi non fa partire una stazione lasciata.
    private var scelta = 0

    private var lette: Date?
    private var inLettura = false

    static let tuaId = -1

    // MARK: Lettura

    /// Mette in ordine le stazioni sui gusti e, se è passato un po', rilegge i brani di tutte (in parallelo).
    /// `riordina: false` quando l'ordine è già stato fatto all'apertura (la fila della Home): fra le due volte la
    /// cronologia può cambiare (i generi degli album arrivano dopo) e le tessere scambierebbero posto sotto il dito.
    /// `soloLaHome`: la fila della Home mostra sei tessere, quindi si chiedono solo quelle (e non «Your station», che
    /// sta nella pagina Radio): prima erano sedici stazioni e tre radio d'artista a ogni apertura.
    func prepara(_ app: AppModel, riordina: Bool = true, soloLaHome: Bool = false) async {
        for (id, brani) in prossime { anteprime[id] = brani }
        prossime = [:]
        if riordina { ordina(app) }
        let servono = soloLaHome ? perLaHome : Self.tutte
        let mancano = servono.contains { anteprime[$0.id] == nil && !vuote.contains($0.id) }
        if let lette, Date().timeIntervalSince(lette) < 20 * 60, !anteprime.isEmpty, !mancano, soloLaHome || !tua.isEmpty { return }
        guard !inLettura else { return }
        inLettura = true
        defer { inLettura = false }
        let catalogo = app.nucleo.catalogo
        async let mia: Void = soloLaHome ? () : preparaTua(app)
        await withTaskGroup(of: (Int, [Track]?).self) { gruppo in
            for stazione in servono {
                gruppo.addTask {
                    (stazione.id, try? await catalogo.stationTracks(id: stazione.id, limit: Self.braniPerVolta))
                }
            }
            for await (id, brani) in gruppo {
                guard let brani else { continue }
                if brani.isEmpty { vuote.insert(id) } else { vuote.remove(id); anteprime[id] = brani }
            }
        }
        await mia
        // la lettura vale per tutte solo se le ha chieste tutte
        if !soloLaHome { lette = Date() }
    }

    /// L'ordine sui gusti: i generi che ascolto di più (dalla cronologia) e gli artisti che conosco fra i brani già
    /// avuti. Senza gusti resta l'ordine dell'elenco.
    func ordina(_ app: AppModel) {
        let generiMiei = app.cronologia.generiPrincipali(limit: 8)
        var pesoGenere: [Int: Double] = [:]
        for (posto, genere) in generiMiei.enumerated() { pesoGenere[genere.id] = Double(generiMiei.count - posto) }
        let artisti = Taste.topArtists(plays: app.cronologia.ascolti, limit: 40)
        conosciuti = Dictionary(artisti.map { ($0.artist.name.lowercased(), $0.weight) }, uniquingKeysWith: max)
        func punti(_ stazione: Stazione) -> Double {
            let generi = stazione.generi.enumerated().reduce(0.0) { somma, coppia in
                // il primo genere della stazione conta pieno, gli altri meno
                somma + (pesoGenere[coppia.element] ?? 0) / Double(coppia.offset + 1)
            }
            let noti = Set((anteprime[stazione.id] ?? []).compactMap { brano -> String? in
                let nome = brano.artists.first?.name.lowercased() ?? ""
                return conosciuti[nome] == nil ? nil : nome
            })
            return generi + Double(noti.count) * 2
        }
        func ordinate(_ elenco: [Stazione]) -> [Stazione] {
            elenco.enumerated()
                .sorted { a, b in
                    let pa = punti(a.element), pb = punti(b.element)
                    return pa != pb ? pa > pb : a.offset < b.offset
                }
                .map(\.element)
        }
        ordineMood = ordinate(Self.mood)
        ordineGeneri = ordinate(Self.generi)
    }

    /// Le stazioni da mostrare: quelle che il catalogo ha.
    var moodVisibili: [Stazione] { ordineMood.filter { !vuote.contains($0.id) } }
    var generiVisibili: [Stazione] { ordineGeneri.filter { !vuote.contains($0.id) } }

    /// Per la fila della Home: i mood e le stazioni di genere che mi somigliano di più, insieme.
    var perLaHome: [Stazione] {
        Array(moodVisibili.prefix(4)) + Array(generiVisibili.prefix(2))
    }

    /// «Your station»: la radio di ognuno dei miei tre artisti più ascoltati, a turno, senza doppioni e senza i brani
    /// sentiti da poco. Chi non ha ancora ascoltato niente riceve le classifiche del catalogo.
    private func preparaTua(_ app: AppModel) async {
        let semi = Taste.topArtists(plays: app.cronologia.ascolti, limit: 8)
            .compactMap { pesato in pesato.artist.id.map { (nome: pesato.artist.name, id: $0) } }
            .prefix(3)
        let catalogo = app.nucleo.catalogo
        var file: [[Track]] = []
        if !semi.isEmpty {
            file = await withTaskGroup(of: (Int, [Track]).self) { gruppo in
                for (posto, seme) in semi.enumerated() {
                    gruppo.addTask { (posto, (try? await catalogo.artistRadio(id: seme.id, limit: 30)) ?? []) }
                }
                var arrivate: [(Int, [Track])] = []
                for await coppia in gruppo { arrivate.append(coppia) }
                return arrivate.sorted { $0.0 < $1.0 }.map(\.1)
            }
        }
        var brani = Self.aTurno(file)
        var nomi = Array(semi.map(\.nome))
        if brani.isEmpty {
            // ancora niente gusti (o il catalogo non risponde sugli artisti): le classifiche
            let classifiche = app.perTe.isEmpty ? ((try? await catalogo.charts())?.tracks ?? []) : app.perTe
            brani = classifiche.shuffled()
            nomi = []
            var visti: Set<String> = []
            for brano in brani {
                guard let nome = brano.artists.first?.name, visti.insert(nome).inserted else { continue }
                nomi.append(nome)
                if nomi.count == 3 { break }
            }
        }
        tua = Self.senzaRecenti(brani, app)
        artistiTua = nomi
    }

    /// Più elenchi messi insieme a turno (uno dal primo, uno dal secondo...), senza doppioni.
    static func aTurno(_ file: [[Track]]) -> [Track] {
        var fuori: [Track] = []
        var visti: Set<String> = []
        let lunghezza = file.map(\.count).max() ?? 0
        for posto in 0..<lunghezza {
            for fila in file where fila.indices.contains(posto) {
                let brano = fila[posto]
                if visti.insert(SongIdentity.key(brano)).inserted { fuori.append(brano) }
            }
        }
        return fuori
    }

    /// Senza i brani sentiti da poco, se ne restano abbastanza; se no com'erano.
    static func senzaRecenti(_ brani: [Track], _ app: AppModel, almeno: Int = 8) -> [Track] {
        let recenti = app.cronologia.recenti()
        let nuovi = brani.filter { !recenti.contains(SongIdentity.key($0)) }
        return nuovi.count >= almeno ? nuovi : brani
    }

    // MARK: Tessere

    /// La copertina di una tessera: il primo brano di un artista che conosco, se c'è.
    func copertina(_ stazione: Stazione) -> URL? {
        let brani = anteprime[stazione.id] ?? []
        let scelto = brani.first { conosciuti[$0.artists.first?.name.lowercased() ?? ""] != nil } ?? brani.first
        return scelto?.artwork
    }

    /// Due artisti della stazione, presi dai brani avuti: prima quelli che conosco. Vuoto finché i brani non arrivano.
    func artisti(_ stazione: Stazione) -> [String] {
        var nomi: [String] = []
        var visti: Set<String> = []
        let brani = (anteprime[stazione.id] ?? []).sorted {
            (conosciuti[$0.artists.first?.name.lowercased() ?? ""] ?? 0) > (conosciuti[$1.artists.first?.name.lowercased() ?? ""] ?? 0)
        }
        for brano in brani {
            guard let nome = brano.artists.first?.name, visti.insert(nome.lowercased()).inserted else { continue }
            nomi.append(nome)
            if nomi.count == 2 { break }
        }
        return nomi
    }

    /// Le copertine del mosaico di «Your station»: una per album, le prime otto.
    var copertineTua: [URL] {
        var visti: Set<String> = []
        return tua.compactMap { brano -> URL? in
            guard let url = brano.artwork, visti.insert(brano.album?.id ?? url.absoluteString).inserted else { return nil }
            return url
        }
        .prefix(8)
        .map { $0 }
    }

    /// Vero se suona adesso un brano di questa stazione, partito da qui.
    func suona(_ id: Int, _ app: AppModel) -> Bool {
        guard inOnda == id, let corrente = app.lettore.corrente else { return false }
        return braniInOnda.contains(SongIdentity.key(corrente))
    }

    // MARK: Ascolto

    /// La radio è di chi ascolta da solo, come «Play radio»: in una jam la coda è della stanza.
    func disponibile(_ app: AppModel) -> Bool { app.servizi.jam.stato == nil }

    /// Fa partire una stazione: subito coi brani già avuti (senza quelli sentiti da poco); intanto se ne chiedono
    /// altri, che vanno in coda dopo. Se non ce n'è ancora nessuno, parte appena arrivano.
    func suona(_ stazione: Stazione, in app: AppModel) {
        guard disponibile(app) else { return }
        scelta += 1
        let questa = scelta
        let catalogo = app.nucleo.catalogo
        let pronti = Self.senzaRecenti(anteprime[stazione.id] ?? [], app)
        Task { [weak self] in
            guard let self else { return }
            var primi = pronti
            if primi.isEmpty {
                // senza rete non si sa niente: la tessera resta; sparisce solo se il catalogo risponde senza brani
                let risposta = try? await catalogo.stationTracks(id: stazione.id, limit: Self.braniPerVolta)
                guard questa == self.scelta, let risposta else { return }
                if risposta.isEmpty { self.vuote.insert(stazione.id); return }
                primi = Self.senzaRecenti(risposta, app)
                self.anteprime[stazione.id] = primi
            }
            guard questa == self.scelta else { return }
            self.parti(primi, id: stazione.id, app)
            // la seconda mandata: il resto dell'elenco della stazione, mescolato
            let altri = ((try? await catalogo.stationTracks(id: stazione.id, limit: Self.braniPerRifornimento)) ?? []).shuffled()
            guard questa == self.scelta, let primo = primi.first else { return }
            let giaDentro = Set(primi.map(SongIdentity.key))
            let nuovi = Self.senzaRecenti(altri.filter { !giaDentro.contains(SongIdentity.key($0)) }, app, almeno: 1).prefix(40)
            let insieme = Self.aTurno([Array(primi.dropFirst()), Array(nuovi)])
            self.braniInOnda.formUnion(insieme.map(SongIdentity.key))
            self.ricordaArtisti(insieme)
            app.lettore.continuaCon(insieme, dopo: primo)
            // la prossima volta le tessere mostrano (e la stazione fa partire) brani nuovi
            if !altri.isEmpty { self.prossime[stazione.id] = Array(altri.prefix(Self.braniPerVolta)) }
        }
    }

    /// Il rifornimento del lettore mentre suona una stazione del catalogo: i suoi brani non ancora passati e, finiti
    /// quelli, la radio di un artista della stazione. Nil se suona altro (allora il lettore cerca i simili come sempre).
    func altri(dopo brano: Track, evitando: Set<String>, quanti: Int) async -> [Track]? {
        guard let id = inOnda, id != Self.tuaId, braniInOnda.contains(SongIdentity.key(brano)),
              let stazione = Self.tutte.first(where: { $0.id == id }) else { return nil }
        let arrivati = ((try? await stationTracks(stazione)) ?? []).shuffled()
        var nuovi = arrivati.filter { !evitando.contains(SongIdentity.key($0)) }
        let dallaStazione = !nuovi.isEmpty
        if !dallaStazione, let catalogo, !artistiInOnda.isEmpty {
            // l'elenco è finito: le radio di tre artisti passati in onda, a turno, tengono l'aria della stazione (una
            // sola la tirava verso il suo artista: da Post Malone in Late night arrivavano Ed Sheeran e Drake)
            let semi = Array(artistiInOnda.shuffled().prefix(3))
            let radio = await withTaskGroup(of: [Track].self) { gruppo in
                for seme in semi {
                    gruppo.addTask { ((try? await catalogo.artistRadio(id: seme, limit: 25)) ?? []).shuffled() }
                }
                var tutte: [[Track]] = []
                for await una in gruppo { tutte.append(una) }
                return tutte
            }
            nuovi = Self.aTurno(radio).filter { !evitando.contains(SongIdentity.key($0)) }
        }
        guard inOnda == id, !nuovi.isEmpty else { return nil }
        let presi = Array(nuovi.prefix(max(quanti, 10)))
        braniInOnda.formUnion(presi.map(SongIdentity.key))
        // i semi restano gli artisti della stazione: con quelli delle radio degli artisti si andrebbe alla deriva
        if dallaStazione { ricordaArtisti(presi) }
        return presi
    }

    /// Gli artisti passati in onda nella stazione (gli identificativi del catalogo): i semi quando il suo elenco finisce.
    @ObservationIgnored private var artistiInOnda: [String] = []
    private func ricordaArtisti(_ brani: [Track]) {
        for id in brani.compactMap({ $0.artists.first?.id }) where !artistiInOnda.contains(id) { artistiInOnda.append(id) }
    }

    @ObservationIgnored private var catalogo: CatalogRouter?
    private func stationTracks(_ stazione: Stazione) async throws -> [Track] {
        guard let catalogo else { return [] }
        return try await catalogo.stationTracks(id: stazione.id, limit: Self.braniPerRifornimento)
    }

    /// Un brano di una radio partita da qui che non si trova fra le sorgenti: il lettore lo salta da solo, come quelli
    /// arrivati col rifornimento, invece di fermare la radio.
    func daSaltare(_ brano: Track) -> Bool {
        inOnda != nil && braniInOnda.contains(SongIdentity.key(brano))
    }

    /// Fa partire «Your station».
    func suonaTua(in app: AppModel) {
        guard disponibile(app), !tua.isEmpty else { return }
        scelta += 1
        parti(Self.senzaRecenti(tua, app), id: Self.tuaId, app)
    }

    private func parti(_ brani: [Track], id: Int, _ app: AppModel) {
        guard let primo = brani.first else { return }
        catalogo = app.nucleo.catalogo
        inOnda = id
        braniInOnda = Set(brani.map(SongIdentity.key))
        artistiInOnda = []
        ricordaArtisti(brani)
        app.lettore.suona(primo, coda: brani)
    }
}
