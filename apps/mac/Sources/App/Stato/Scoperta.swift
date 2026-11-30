import Foundation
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
        let libreria = app.servizi.libreria
        let preferiti = (try? await libreria.preferiti()) ?? []
        let seguiti = (try? await libreria.artistiSeguiti()) ?? []
        let salvati = (try? await libreria.albumSalvati()) ?? []
        let sintesi = TasteProfile.summary(plays: app.cronologia.ascolti, hearts: preferiti, followed: seguiti, albums: salvati,
                                           albumGenres: app.cronologia.generi)
        mieiGusti = sintesi.isEmpty ? nil : sintesi
        mieiGustiIl = Date()
        mieiGustiVersione = versione
        return mieiGusti
    }

    @ObservationIgnored private var ultimoCarico: Date?
    @ObservationIgnored private var versioneCarico = -1
    @ObservationIgnored private var account: String?
    /// Cresce a ogni lettura nuova: quella di prima, se non è finita, non scrive più niente.
    @ObservationIgnored private var generazione = 0

    /// I generi di base, per chi non ha ancora ascoltato abbastanza: i più larghi del catalogo.
    static let generiDiBase = [Genre(id: 132, name: "Pop"), Genre(id: 116, name: "Rap/Hip Hop"),
                               Genre(id: 152, name: "Rock"), Genre(id: 113, name: "Dance")]

    /// Legge cosa ha già ascoltato chi usa l'app e costruisce la Home. Una Home appena fatta (meno di dieci minuti e
    /// senza ascolti nuovi) si lascia com'è; altrimenti si rifà, tenendo le sezioni vecchie finché arrivano le nuove.
    func carica(_ app: AppModel) async {
        let chi = app.servizi.account.account?.id
        // un altro account: i consigli di chi c'era prima non restano
        if chi != account { account = chi; ultimoCarico = nil; parti = [:]; dimenticaStanze() }
        app.cronologia.usa(account: chi)
        aggiornaLocali(app)
        if let ultimoCarico, Date().timeIntervalSince(ultimoCarico) < 600, app.cronologia.versione - versioneCarico < 3, !parti.isEmpty {
            // la Home resta com'è, ma le stanze si rileggono (al più ogni 30 secondi): una stanza appena aperta si consiglia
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
        func metti(_ sezione: SezioneHome) { rifatte.insert(sezione.id); self.metti(sezione) }

        let catalogo = app.nucleo.catalogo
        let consigli = app.nucleo.consigli
        let freddo = app.cronologia.ultime(1).isEmpty

        // le classifiche e l'elenco dei generi non dipendono da chi ascolta: partono subito
        async let classifiche = try? catalogo.charts()
        async let elenco = try? catalogo.genres()

        // i gusti: cosa ha ascoltato, i cuori, gli artisti seguiti, gli album salvati
        let preferiti = (try? await app.servizi.libreria.preferiti()) ?? []
        let seguiti = (try? await app.servizi.libreria.artistiSeguiti()) ?? []
        let salvati = (try? await app.servizi.libreria.albumSalvati()) ?? []
        let gusti = Taste.topArtists(plays: app.cronologia.ascolti, hearts: preferiti, followed: seguiti, albums: salvati, limit: 8)
        let riferimenti = gusti.map(\.artist)
        if fermato() { return }

        // le stanze pubbliche degli altri, in ordine sui miei gusti: prima quelle con la musica più vicina alla mia
        // (`caricaStanze`, al più ogni 30 secondi, anche quando il resto della Home è fatto da poco)
        await caricaStanze(app)
        if fermato() { return }

        // il genere dei dischi dei cuori e degli album salvati, se ancora non si sa (pochi, e si ricorda su disco)
        await app.cronologia.completaGeneri(per: preferiti.prefix(8).compactMap { $0.album?.id } + salvati.prefix(4).map(\.id))
        let propri = app.cronologia.generiPrincipali(limit: 3)
        let generi = propri.isEmpty ? Array(Self.generiDiBase.prefix(3)) : propri

        // chi ha già ascoltato brani non se li sente riproporre
        let gia = app.cronologia.recenti().union(preferiti.map(SongIdentity.key))

        // 1. le classifiche: bastano per riempire la pagina a chi comincia adesso
        let globali = await classifiche
        if fermato() { return }
        if let globali {
            if !globali.tracks.isEmpty {
                metti(SezioneHome(id: "popolari", posto: freddo ? 10 : 100, titolo: "Popular right now", contenuto: .brani(Array(globali.tracks.prefix(16)))))
            }
            if !globali.albums.isEmpty {
                metti(SezioneHome(id: "dischi", posto: 110, titolo: "Popular albums", contenuto: .album(Array(globali.albums.prefix(12)))))
            }
        }
        if fermato() { return }

        // 2. quello che è fatto sui gusti, tutto insieme
        async let scelta: [Track] = riferimenti.isEmpty ? [] : await consigli.mix(taste: riferimenti, avoiding: gia, count: 16)
        async let perPrimo: [Track] = riferimenti.count > 0 ? await consigli.becauseYouListen(to: riferimenti[0], avoiding: gia, count: 12) : []
        async let perSecondo: [Track] = riferimenti.count > 1 ? await consigli.becauseYouListen(to: riferimenti[1], avoiding: gia, count: 12) : []
        let seguitiNomi = Set(seguiti.flatMap { [$0.id, Normalize.fold($0.name)] })
            .union(riferimenti.flatMap { [$0.id ?? "", Normalize.fold($0.name)] })
        async let simili: [Artist] = riferimenti.isEmpty ? [] : await consigli.similarArtists(to: riferimenti, excluding: seguitiNomi, count: 12)

        // 3. i generi di chi ascolta, uno per uno, con la classifica del genere
        var perGenere: [(Genre, Charts)] = []
        for genere in generi {
            if let letta = try? await catalogo.genreCharts(id: genere.id, limit: 24) { perGenere.append((genere, letta)) }
            if fermato() { return }
        }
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
        ultimoCarico = Date()
        versioneCarico = app.cronologia.versione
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
