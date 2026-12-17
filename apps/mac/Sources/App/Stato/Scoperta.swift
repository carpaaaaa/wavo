import Foundation
import PlayerCloud
import PlayerCore
import PlayerModels
import SwiftUI

/// Una sezione della Home: un titolo e quello che ci sta dentro.
struct SezioneHome: Identifiable {
    enum Contenuto {
        case brani([Track])
        case album([Album])
        case artisti([Artist])
        case playlist([Raccolta])
        case generi([Genre])
        /// Le stanze pubbliche, ordinate sui gusti («Rooms for you»).
        case stanze([StanzaPubblica])
    }

    let id: String
    /// Dove sta nella pagina: le sezioni si mettono in ordine di posto, comunque arrivino.
    var posto: Int
    var titolo: String
    var contenuto: Contenuto
    /// Per le sezioni di un genere: il genere, che porta alla sua pagina.
    var genere: Genre? = nil
}

/// Quello che sta sulla Home: sezioni fatte sui gusti di chi ascolta (cosa ha suonato, a cosa ha messo il cuore, chi
/// segue) e sulle classifiche, un genere alla volta. Le sezioni arrivano una per volta, appena pronte.
///
/// Tutto viene dal catalogo pubblico, chiesto dal Mac: il server di Wavo non vede né i gusti né le domande.
@MainActor @Observable
final class Scoperta {
    private var parti: [String: SezioneHome] = [:]
    private(set) var caricando = false
    /// Falso finché non si è provato almeno una volta: la Home non dice «niente da mostrare» prima di aver chiesto.
    private(set) var provato = false

    /// Le sezioni nell'ordine della pagina.
    var sezioni: [SezioneHome] { parti.values.sorted { $0.posto != $1.posto ? $0.posto < $1.posto : $0.id < $1.id } }

    /// Perché non si è entrati in una stanza di «Rooms for you», per codice: la sua scheda lo mostra sulla copertina.
    /// Sta qui e non nella scheda: le schede della fila sono per posto, e la fila cambia ordine quando la Home si rilegge
    /// (all'arrivo del profilo si riordina sui gusti). Nella scheda l'avviso resterebbe al posto, sopra un'altra stanza.
    private(set) var avvisiStanze: [String: String] = [:]
    /// Le stanze in cui si sta entrando adesso (la scheda si vela e non si ripreme), per lo stesso motivo.
    private(set) var stanzeInEntrata: Set<String> = []

    func avvisa(stanza codice: String, _ testo: String?) { avvisiStanze[codice] = testo }

    func entrando(_ codice: String, _ si: Bool) {
        if si { stanzeInEntrata.insert(codice) } else { stanzeInEntrata.remove(codice) }
    }

    /// Toglie da «Rooms for you» e dalla pagina Rooms una stanza che non c'è più (entrando, il server ha risposto 404);
    /// senza più stanze la fila sparisce. Alla prossima lettura l'elenco torna quello del server.
    func togliStanza(_ codice: String) {
        avvisiStanze[codice] = nil
        stanze.removeAll { $0.codice == codice }
        mettiStanze()
    }

    // MARK: Stanze pubbliche

    /// Le stanze pubbliche aperte adesso, dalla musica più vicina ai miei gusti (`RoomCloseness`); a pari vicinanza
    /// l'ordine del server, più persone dentro prima, poi le più nuove. Le mostrano «Rooms for you» nella Home e la
    /// pagina Rooms. Anche una sola si consiglia.
    private(set) var stanze: [StanzaPubblica] = []
    /// Falso finché le stanze non sono state chieste almeno una volta: la pagina non dice «nessuna» prima di aver chiesto.
    private(set) var stanzeProvate = false
    @ObservationIgnored private var stanzeIl: Date?
    @ObservationIgnored private var stanzeInCorso = false
    /// La mia sintesi dei gusti, quella che si confronta con gli amici, fatta qui sul Mac per mettere in ordine le stanze.
    @ObservationIgnored private var mieiGusti: TasteSummary?
    @ObservationIgnored private var mieiGustiIl: Date?
    @ObservationIgnored private var mieiGustiVersione = -1

    /// Ogni quanto si richiedono le stanze: il server tiene la lista in cache 30 secondi, prima non cambierebbe niente.
    static let ogniStanze: TimeInterval = 30

    /// Chiede le stanze pubbliche (al massimo ogni 30 secondi, se non `forza`) e le mette in ordine sui miei gusti. Le
    /// stanze di prima restano se la rete non risponde.
    func caricaStanze(_ app: AppModel, forza: Bool = false) async {
        if !forza, let stanzeIl, Date().timeIntervalSince(stanzeIl) < Self.ogniStanze { return }
        guard !stanzeInCorso else { return }
        stanzeInCorso = true
        defer { stanzeInCorso = false; stanzeProvate = true }
        let chi = app.servizi.account.account?.id
        guard let lette = try? await app.servizi.jam.stanzePubbliche() else { return }
        // nel frattempo è entrato un altro account: quello che è tornato non è per lui
        guard chi == app.servizi.account.account?.id else { return }
        stanzeIl = Date()
        let gusti = await gustiPerStanze(app)
        // i generi degli album che suonano nelle stanze, se il Mac non li sa ancora: pochi per volta, e si ricordano
        await app.cronologia.completaGeneri(per: lette.flatMap(\.album), massimo: 6)
        let generi = app.cronologia.generi
        stanze = RoomCloseness.ranked(lette, mine: gusti) { stanza in
            var perGenere: [String: Double] = [:]
            for id in stanza.album { for genere in generi[id] ?? [] { perGenere[genere.name, default: 0] += 1 } }
            return RoomCloseness.summary(artists: stanza.artisti.map { ($0.nome, $0.brani) },
                                         genres: perGenere.map { ($0.key, $0.value) })
        }
        mettiStanze()
    }

    /// La sezione della Home dalle stanze in ordine: c'è se c'è almeno una stanza.
    private func mettiStanze() {
        if stanze.isEmpty { parti["stanze"] = nil } else {
            metti(SezioneHome(id: "stanze", posto: 5, titolo: "Rooms for you", contenuto: .stanze(stanze)))
        }
    }

    /// La mia sintesi (`TasteProfile.summary`, la stessa che si pubblica e si confronta con gli amici), rifatta al più
    /// ogni dieci minuti o dopo qualche ascolto nuovo. Nulla se non ho ancora ascoltato niente: allora resta l'ordine
    /// del server.
    private func gustiPerStanze(_ app: AppModel) async -> TasteSummary? {
        let versione = app.cronologia.versione
        if let mieiGusti, let mieiGustiIl, Date().timeIntervalSince(mieiGustiIl) < 600, versione - mieiGustiVersione < 3 { return mieiGusti }
        let (preferiti, seguiti, salvati) = await Self.gusti(app)
        let sintesi = TasteProfile.summary(plays: app.cronologia.ascolti, hearts: preferiti, followed: seguiti, albums: salvati,
                                           albumGenres: app.cronologia.generi)
        mieiGusti = sintesi.isEmpty ? nil : sintesi
        mieiGustiIl = Date()
        mieiGustiVersione = versione
        return mieiGusti
    }

    @ObservationIgnored private var ultimoCarico: Date?
    @ObservationIgnored private var account: String?

    /// Per quanto una Home fatta resta buona: tre ore, se nel frattempo non si sono ascoltati almeno tre brani. Vale
    /// anche per quella salvata sul disco: riaprendo l'app non si richiede niente al catalogo.
    static let durata: TimeInterval = 3 * 3600

    /// La Home com'era, sul disco: solo le sezioni fatte dal catalogo. Le stanze sono di adesso, «Recently played» e
    /// «Your most played» si rifanno dalla cronologia, «Popular playlists» si rilegge dal server.
    private struct CopiaHome: Codable, Sendable {
        struct Sezione: Codable, Sendable {
            var id: String
            var posto: Int
            var titolo: String
            var brani: [Track]?
            var album: [Album]?
            var artisti: [Artist]?
            var generi: [Genre]?
            var genere: Genre?
        }
        var sezioni: [Sezione]
        var fatta: Date
    }

    private func salvaCopia(fatta: Date) {
        guard let account else { return }
        let sezioni: [CopiaHome.Sezione] = parti.values.compactMap { sezione in
            var copia = CopiaHome.Sezione(id: sezione.id, posto: sezione.posto, titolo: sezione.titolo, genere: sezione.genere)
            switch sezione.contenuto {
            case .brani(let brani) where !["recenti", "piu-ascoltate"].contains(sezione.id): copia.brani = brani
            case .album(let album): copia.album = album
            case .artisti(let artisti): copia.artisti = artisti
            case .generi(let generi): copia.generi = generi
            default: return nil
            }
            return copia
        }
        CopieLocali.scrivi(CopiaHome(sezioni: sezioni, fatta: fatta), "home", account: account)
    }

    /// La Home salvata, nelle sezioni vuote (quello che è già arrivato non si copre). Vero se c'era.
    private func ripristina(_ copia: CopiaHome) {
        for sezione in copia.sezioni where parti[sezione.id] == nil {
            let contenuto: SezioneHome.Contenuto
            if let brani = sezione.brani { contenuto = .brani(brani) }
            else if let album = sezione.album { contenuto = .album(album) }
            else if let artisti = sezione.artisti { contenuto = .artisti(artisti) }
            else if let generi = sezione.generi { contenuto = .generi(generi) }
            else { continue }
            metti(SezioneHome(id: sezione.id, posto: sezione.posto, titolo: sezione.titolo, contenuto: contenuto, genere: sezione.genere))
        }
        provato = true
    }

    /// Passa all'account (dall'avvio, appena si sa chi è, così la Home di ieri è pronta prima che la pagina compaia):
    /// via i consigli di chi c'era prima, dentro la sua copia dal disco.
    func apri(account chi: String?) async {
        guard chi != account else { await apertura?.value; return }
        account = chi
        ultimoCarico = nil
        parti = [:]
        dimenticaStanze()
        guard let chi else { apertura = nil; return }
        let compito = Task { @MainActor [weak self] in
            guard let copia = await CopieLocali.leggi(CopiaHome.self, "home", account: chi), let self, self.account == chi else { return }
            self.ripristina(copia)
            self.ultimoCarico = copia.fatta
            Tempi.segna("home: dalla copia (\(copia.sezioni.count) sezioni)")
        }
        apertura = compito
        await compito.value
    }
    /// La lettura della copia in corso: chi carica la Home la aspetta, invece di chiedere tutto alla rete.
    @ObservationIgnored private var apertura: Task<Void, Never>?

    /// Quanti brani sono partiti dopo `data` (la cronologia è dalla più recente).
    private static func ascoltiDopo(_ data: Date, _ app: AppModel) -> Int {
        app.cronologia.ascolti.prefix { $0.at > data }.count
    }

    /// I gusti della libreria (cuori, artisti seguiti, album salvati) per fare consigli: dalla copia sull'apparecchio se
    /// c'è (non serve la rete per sapere cosa mi piace, e non deve essere fresca al secondo), se no dal server, tutti
    /// e tre insieme.
    static func gusti(_ app: AppModel) async -> (preferiti: [Track], seguiti: [Artist], salvati: [Album]) {
        if let copia = app.servizi.libreria.copiaGusti() { return (copia.preferiti, copia.artisti, copia.album) }
        let preferiti = Task { @MainActor in try? await app.servizi.libreria.preferiti() }
        let seguiti = Task { @MainActor in try? await app.servizi.libreria.artistiSeguiti() }
        let salvati = Task { @MainActor in try? await app.servizi.libreria.albumSalvati() }
        return (await preferiti.value ?? [], await seguiti.value ?? [], await salvati.value ?? [])
    }
    /// I brani caricati su Wavo (`GET /v1/featured`), da mettere in cima a «Popular right now». Vuoti coi dati di prova,
    /// senza server o se il server non risponde entro tre secondi: allora la fila resta quella delle classifiche.
    static func inEvidenza() async -> [Track] { await leggiEvidenza() ?? [] }

    /// Come `inEvidenza`, ma nil quando non si sa (niente server, errore o nessuna risposta in tre secondi): chi ha già
    /// una fila la lascia com'è.
    static func leggiEvidenza() async -> [Track]? {
        #if DEBUG
        // per gli scatti: un brano in evidenza finto, senza server
        if ProcessInfo.processInfo.environment["PROVA_EVIDENZA"] == "1" {
            return [Track(key: "wv:aaaaaaaaaaaaaaaa", title: "Featured on Wavo", artists: [ArtistRef(name: "Wavo")], durationMs: 141_000)]
        }
        #endif
        guard Server.comune.inUso else { return nil }
        let client = Server.comune.client
        return await withTaskGroup(of: [Track]?.self) { gruppo in
            gruppo.addTask { try? await client.featuredTracks() }
            gruppo.addTask { try? await Task.sleep(for: .seconds(3)); return nil }
            let primo = await gruppo.next() ?? nil
            gruppo.cancelAll()
            return primo
        }
    }

    /// Rilegge i brani caricati su Wavo e li rimette in cima a «Popular right now», sopra la fila delle classifiche che
    /// c'è già. Se il server non risponde la fila resta com'è.
    private func aggiornaEvidenza() async {
        guard let primi = await Self.leggiEvidenza(), let sezione = parti["popolari"],
              case .brani(let brani) = sezione.contenuto else { return }
        let classifiche = brani.filter { !$0.key.hasPrefix(HostedSource.keyPrefix) }
        let fila = primi + Array(classifiche.filter { brano in !primi.contains { $0.key == brano.key } }.prefix(16))
        guard fila.map(\.key) != brani.map(\.key) else { return }
        metti(SezioneHome(id: sezione.id, posto: sezione.posto, titolo: sezione.titolo, contenuto: .brani(fila)))
    }

    /// Cresce a ogni lettura nuova: quella di prima, se non è finita, non scrive più niente.
    @ObservationIgnored private var generazione = 0

    /// I generi di base, per chi non ha ancora ascoltato abbastanza: i più larghi del catalogo.
    static let generiDiBase = [Genre(id: 132, name: "Pop"), Genre(id: 116, name: "Rap/Hip Hop"),
                               Genre(id: 152, name: "Rock"), Genre(id: 113, name: "Dance")]

    /// Legge cosa ha già ascoltato chi usa l'app e costruisce la Home. Una Home appena fatta (meno di tre ore e meno di
    /// tre ascolti nuovi) si lascia com'è, tranne le stanze e i brani caricati su Wavo, che si rileggono; altrimenti si
    /// rifà, tenendo le sezioni vecchie finché arrivano le nuove.
    func carica(_ app: AppModel) async {
        let chi = app.servizi.account.account?.id
        // un altro account: i consigli di chi c'era prima non restano; quelli suoi di ieri invece arrivano subito dal disco
        await apri(account: chi)
        // senza nessuno dentro la Home non si vede (c'è la pagina d'accesso): niente da chiedere
        guard chi != nil else { return }
        app.cronologia.usa(account: chi)
        aggiornaLocali(app)
        if let ultimoCarico, Date().timeIntervalSince(ultimoCarico) < Self.durata, Self.ascoltiDopo(ultimoCarico, app) < 3, !parti.isEmpty {
            // la Home resta com'è, ma le stanze si rileggono (al più ogni 30 secondi): una stanza appena aperta si consiglia
            Tempi.segna("home: ancora buona, niente catalogo")
            // anche i brani caricati su Wavo: uno nuovo non aspetta tre ore, e nemmeno una Home salvata da una versione
            // che non li aveva (17 dic: dopo l'aggiornamento il brano di Wavo non c'era)
            Task { await aggiornaEvidenza() }
            await caricaStanze(app)
            return
        }
        // una lettura nuova prende il posto di quella in corso (la Home riparte quando arriva il profilo)
        generazione += 1
        let mia = generazione
        caricando = true
        defer { if mia == generazione { caricando = false; provato = true } }
        func fermato() -> Bool { Task.isCancelled || mia != generazione }
        // le sezioni dei generi di prima: a fine lettura quelle che non sono tornate si tolgono (un genere non più fra i primi).
        // Le altre restano se la rete non risponde: meglio una sezione di ieri che una Home vuota.
        let vecchie = Set(parti.keys.filter { $0.hasPrefix("genere-") || $0 == "dischi-genere" })
        var rifatte: Set<String> = []
        Tempi.segna("home: lettura")
        func metti(_ sezione: SezioneHome) {
            if rifatte.isEmpty { Tempi.segna("home: prima sezione dalla rete (\(sezione.id))") }
            rifatte.insert(sezione.id)
            self.metti(sezione)
        }

        let catalogo = app.nucleo.catalogo
        let consigli = app.nucleo.consigli
        let freddo = app.cronologia.ultime(1).isEmpty

        // le classifiche e l'elenco dei generi non dipendono da chi ascolta: partono subito, e così i gusti della libreria
        // (dalla copia sull'apparecchio, o dal server tutti insieme)
        async let classifiche = try? catalogo.charts()
        async let evidenza = Self.inEvidenza()
        async let elenco = try? catalogo.genres()
        async let libreria = Self.gusti(app)

        // le stanze pubbliche degli altri, in ordine sui miei gusti: per conto loro, la Home non le aspetta
        // (`caricaStanze`, al più ogni 30 secondi, anche quando il resto della Home è fatto da poco)
        Task { await caricaStanze(app) }

        // 1. le classifiche appena arrivano: bastano per riempire la pagina a chi comincia adesso
        let globali = await classifiche
        // i brani caricati su Wavo vanno per primi nella fila delle classifiche (partiti insieme, di solito sono già qui)
        let primi = await evidenza
        if fermato() { return }
        let braniPopolari = primi + Array((globali?.tracks ?? []).filter { brano in !primi.contains { $0.key == brano.key } }.prefix(16))
        if !braniPopolari.isEmpty {
            metti(SezioneHome(id: "popolari", posto: freddo ? 10 : 100, titolo: "Popular right now", contenuto: .brani(braniPopolari)))
        }
        if let globali {
            if !globali.albums.isEmpty {
                metti(SezioneHome(id: "dischi", posto: 110, titolo: "Popular albums", contenuto: .album(Array(globali.albums.prefix(12)))))
            }
        }

        // i gusti: cosa ha ascoltato, i cuori, gli artisti seguiti, gli album salvati
        let (preferiti, seguiti, salvati) = await libreria
        let gusti = Taste.topArtists(plays: app.cronologia.ascolti, hearts: preferiti, followed: seguiti, albums: salvati, limit: 8)
        let riferimenti = gusti.map(\.artist)
        if fermato() { return }

        // il genere dei dischi dei cuori e degli album salvati, se ancora non si sa (pochi, e si ricorda su disco)
        await app.cronologia.completaGeneri(per: preferiti.prefix(8).compactMap { $0.album?.id } + salvati.prefix(4).map(\.id))
        let propri = app.cronologia.generiPrincipali(limit: 3)
        let generi = propri.isEmpty ? Array(Self.generiDiBase.prefix(3)) : propri

        // chi ha già ascoltato brani non se li sente riproporre
        let gia = app.cronologia.recenti().union(preferiti.map(SongIdentity.key))
        if fermato() { return }

        // 2. quello che è fatto sui gusti, tutto insieme
        async let scelta: [Track] = riferimenti.isEmpty ? [] : await consigli.mix(taste: riferimenti, avoiding: gia, count: 16)
        async let perPrimo: [Track] = riferimenti.count > 0 ? await consigli.becauseYouListen(to: riferimenti[0], avoiding: gia, count: 12) : []
        async let perSecondo: [Track] = riferimenti.count > 1 ? await consigli.becauseYouListen(to: riferimenti[1], avoiding: gia, count: 12) : []
        let seguitiNomi = Set(seguiti.flatMap { [$0.id, Normalize.fold($0.name)] })
            .union(riferimenti.flatMap { [$0.id ?? "", Normalize.fold($0.name)] })
        async let simili: [Artist] = riferimenti.isEmpty ? [] : await consigli.similarArtists(to: riferimenti, excluding: seguitiNomi, count: 12)

        // 3. i generi di chi ascolta, con la classifica di ognuno: chiesti tutti insieme, messi nell'ordine dei gusti
        let lette = await withTaskGroup(of: (Int, Charts?).self) { gruppo in
            for (posto, genere) in generi.enumerated() {
                gruppo.addTask { (posto, try? await catalogo.genreCharts(id: genere.id, limit: 24)) }
            }
            var tutte: [Int: Charts] = [:]
            for await (posto, letta) in gruppo { if let letta { tutte[posto] = letta } }
            return tutte
        }
        if fermato() { return }
        let perGenere: [(Genre, Charts)] = generi.enumerated().compactMap { posto, genere in lette[posto].map { (genere, $0) } }
        for (posto, (genere, letta)) in perGenere.enumerated() where !letta.tracks.isEmpty {
            metti(SezioneHome(id: "genere-\(genere.id)", posto: 70 + posto * 10, titolo: "Trending in \(genere.name)",
                              contenuto: .brani(Array(letta.tracks.prefix(16))), genere: genere))
        }
        if let (genere, letta) = perGenere.first, !letta.albums.isEmpty {
            metti(SezioneHome(id: "dischi-genere", posto: 105, titolo: "Top \(genere.name) albums", contenuto: .album(Array(letta.albums.prefix(12))), genere: genere))
        }

        let sceltaPronta = await scelta
        if fermato() { return }
        if !sceltaPronta.isEmpty { metti(SezioneHome(id: "scelta", posto: 20, titolo: "Picked for you", contenuto: .brani(sceltaPronta))) }
        let primo = await perPrimo
        if fermato() { return }
        if !primo.isEmpty, let nome = riferimenti.first?.name {
            metti(SezioneHome(id: "perche-1", posto: 30, titolo: "Because you listen to \(nome)", contenuto: .brani(primo)))
        }
        let secondo = await perSecondo
        if fermato() { return }
        if !secondo.isEmpty, riferimenti.count > 1 {
            metti(SezioneHome(id: "perche-2", posto: 60, titolo: "Because you listen to \(riferimenti[1].name)", contenuto: .brani(secondo)))
        }
        let vicini = await simili
        if fermato() { return }
        if !vicini.isEmpty { metti(SezioneHome(id: "simili", posto: 50, titolo: "Artists you might like", contenuto: .artisti(vicini))) }

        // 4. le playlist delle altre persone e tutti i generi
        let popolari = (try? await app.servizi.libreria.playlistPopolari()) ?? []
        let tutti = await elenco
        if fermato() { return }
        if !popolari.isEmpty {
            metti(SezioneHome(id: "playlist", posto: 120, titolo: "Popular playlists", contenuto: .playlist(Array(popolari.prefix(12)))))
        }
        if let tutti, !tutti.isEmpty {
            metti(SezioneHome(id: "generi", posto: 200, titolo: "Browse by genre", contenuto: .generi(tutti)))
        }

        for id in vecchie.subtracting(rifatte) { parti[id] = nil }
        Tempi.segna("home: completa (\(rifatte.count) sezioni)")
        let fatta = Date()
        // una Home venuta male (classifiche o consigli persi per strada) non vale tre ore e non va sul disco: si rifà
        // fra dieci minuti, come prima
        let riuscita = globali != nil && (riferimenti.isEmpty || !sceltaPronta.isEmpty)
        if riuscita {
            ultimoCarico = fatta
            salvaCopia(fatta: fatta)
        } else {
            ultimoCarico = fatta.addingTimeInterval(600 - Self.durata)
        }
    }

    /// Le sezioni che vengono solo da quello che si è ascoltato qui: si rifanno subito, senza rete.
    func aggiornaLocali(_ app: AppModel) {
        let ultime = app.cronologia.ultime(20)
        if ultime.isEmpty { parti["recenti"] = nil } else {
            metti(SezioneHome(id: "recenti", posto: 0, titolo: "Recently played", contenuto: .brani(ultime)))
        }
        // «le più ascoltate»: servono almeno quattro canzoni ripetute, se no sarebbe la stessa fila di sopra
        let ripetute = app.cronologia.piuAscoltate(20)
        if ripetute.count >= 4 {
            metti(SezioneHome(id: "piu-ascoltate", posto: 40, titolo: "Your most played", contenuto: .brani(ripetute)))
        } else {
            parti["piu-ascoltate"] = nil
        }
    }

    /// Si ricomincia da capo: chi esce dall'account non deve vedere i consigli di chi c'era prima.
    func svuota() {
        parti = [:]
        ultimoCarico = nil
        provato = false
        dimenticaStanze()
    }

    private func dimenticaStanze() {
        stanze = []
        stanzeIl = nil
        stanzeProvate = false
        mieiGusti = nil
        mieiGustiIl = nil
        avvisiStanze = [:]
    }

    private func metti(_ sezione: SezioneHome) { parti[sezione.id] = sezione }
}

/// Il colore di un genere: pieno, scuro abbastanza per il testo bianco (contrasto 4,5 a 1 o più).
enum ColoreGenere {
    static let tinte: [Int: UInt32] = [
        132: 0xB83A5E, 116: 0x3A3F4A, 152: 0x9A3B2B, 113: 0x4F46A5, 165: 0x7A3F8F, 85: 0x3E6B5A, 106: 0x2F6F8F, 466: 0x8A6A2F,
        144: 0x3F7A45, 129: 0x7B4B2A, 98: 0x55606E, 173: 0x6B4C9A, 464: 0x2E2E33, 169: 0xA4502B, 2: 0x9B6A12, 16: 0xB03D4D,
        153: 0x2F5A8A, 75: 0x2F7D5B, 81: 0xA8512F, 95: 0x2F7F96, 197: 0xB8452F,
    ]
    /// Per un genere che non è in elenco: una tinta qualunque ma sempre la stessa.
    static let riserva: [UInt32] = [0x3E6B5A, 0x7A3F8F, 0x2F6F8F, 0xA4502B, 0x4F46A5]

    static func colore(_ genere: Genre) -> Color {
        Color(hex: tinte[genere.id] ?? riserva[abs(genere.id) % riserva.count])
    }
}
