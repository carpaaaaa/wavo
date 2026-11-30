import Foundation
import PlayerModels

// Amici, profili, classifica, account, jam e impostazioni di prova: un piccolo mondo inventato che vive in memoria,
// abbastanza vero da disegnarci sopra e da provare ogni gesto. Da sostituire, un servizio alla volta, con quelli veri.

/// Interruttori per mettere le pagine in uno stato preciso quando le si prova da sole (solo nelle build di sviluppo):
/// `PROVA_JAM` (`mia`, `ospite`; con `PROVA_JAM_AUTOPLAY=1` in coda ci sono i consigliati), `PROVA_ACCESSO` (`crea`, `codice`), `PROVA_IMPORTA` (`scelta`, `avanzamento`, `esito`, `spotify`; con `PROVA_IMPORTA_TUTTO=1` l'archivio intero),
/// `PROVA_SCHEDA` (la scheda del foglio del profilo), `PROVA_STAGIONE` (`amici` o una stagione passata),
/// `PROVA_GIF` (un file animato da usare come foto, banner e sfondo del mio profilo),
/// `PROVA_NOME`, `PROVA_CARATTERE`, `PROVA_EFFETTO`, `PROVA_VUOTO`, `PROVA_TINTE` (vedi `mioProfilo`).
enum Prova {
    static func valore(_ chiave: String) -> String? {
        #if DEBUG
        ProcessInfo.processInfo.environment[chiave]
        #else
        nil
        #endif
    }
}

/// Il mondo di prova, uno solo: persone, amicizie, il mio profilo. I servizi di prova leggono e scrivono qui.
@MainActor
final class MondoProva {
    static let comune = MondoProva()

    struct Materiale: Sendable { var brani: [Track]; var album: [Album] }

    let persone: [Persona]
    var amici: [String]
    var ricevute: [String]
    var inviate: [String]
    var riservatezza = Riservatezza()
    weak var conto: ProvaAccount?

    private var mio: Profilo?
    private var scarico: Task<Materiale, Never>?
    private var pronto: Materiale?

    private static let tinte: [UInt32] = [0xFFB199, 0xB6D7A8, 0xA7C7FF, 0xE8C1FF, 0xF2C66D, 0xB7E0D2, 0xF4A9C0, 0xCDB8F0, 0xE6B58F, 0xBFD7EA]

    private init() {
        let nomi: [(String, String)] = [
            ("Giulia", "giuli"), ("Tommi", "tommi.wav"), ("Sara", "sarabanda"), ("Leo", "leo_nardo"), ("Marta", "martaviola"),
            ("Nico", "nico.fm"), ("Elena", "elenoir"), ("Pietro", "pietro_b"), ("Chiara", "chiaroscuro"), ("Dario", "dario.exe"),
            ("Bea", "beatape"), ("Luca", "lucabasso"), ("Irene", "irene.mp3"), ("Fede", "fedeloop"), ("Anna", "annalog"),
            ("Samu", "samu_808"), ("Viola", "violavinile"), ("Ale", "ale.side_b"), ("Greta", "gretagroove"), ("Mattia", "mattiamono"),
            ("Noemi", "noemi.flac"), ("Davide", "davidub"), ("Alice", "alice_in_fm"), ("Simo", "simosynth"), ("Carlo", "carlotape"),
            ("Emma", "emmaecho"), ("Jacopo", "jacopolo"), ("Sofia", "sofiastereo"), ("Ricky", "ricky.rec"), ("Linda", "lindalento"),
            ("Teo", "teotempo"), ("Gaia", "gaiagain"), ("Fra", "fra_delay"), ("Michi", "michimix"), ("Olga", "olga.ogg"),
            ("Enea", "eneanalog"), ("Bianca", "biancanoise"), ("Pablo", "pablopad"), ("Zoe", "zoezero"), ("Ivan", "ivanvibe"),
        ]
        persone = nomi.enumerated().map { posto, nome in
            Persona(id: nome.1, handle: nome.1, nome: nome.0, foto: nil, colore: Self.tinte[posto % Self.tinte.count])
        }
        amici = persone.prefix(11).map(\.handle)
        ricevute = [persone[12].handle, persone[13].handle]
        inviate = [persone[14].handle, persone[15].handle]
    }

    // MARK: Copertine e titoli

    /// Chi ha già copertine e titoli (le classifiche del catalogo) li passa qui e si evita di scaricarli due volte.
    func usa(brani: [Track], album: [Album]) {
        guard !brani.isEmpty, !album.isEmpty else { return }
        pronto = Materiale(brani: brani, album: album)
    }

    func materiale() async -> Materiale {
        if let pronto { return pronto }
        if scarico == nil { scarico = Task { await Self.scarica() } }
        let preso = await scarico!.value
        if pronto == nil { pronto = preso }
        return pronto ?? preso
    }

    private nonisolated static func scarica() async -> Materiale {
        async let brani = elenco("https://api.deezer.com/chart/0/tracks?limit=24")
        async let dischi = elenco("https://api.deezer.com/chart/0/albums?limit=16")
        var tracce = await brani.compactMap(brano)
        var album = await dischi.compactMap(disco)
        // senza rete: titoli inventati e niente copertine, le pagine si disegnano lo stesso
        if tracce.isEmpty {
            let titoli = ["Viale d'inverno", "Luce bassa", "Tangenziale est", "Nastro due", "Mare fermo", "Quasi casa", "Nove e un quarto",
                          "Finestre", "Controluce", "Passo lento", "Radio accesa", "Lato B"]
            tracce = titoli.enumerated().map { posto, titolo in
                Track(key: TrackKey.provider("prova", String(posto)), title: titolo, artists: [ArtistRef(name: "Orchestra di prova")],
                      album: AlbumRef(title: "Prove"), durationMs: 180_000 + posto * 7_000)
            }
        }
        if album.isEmpty {
            album = ["Prove", "Stanze", "Notturni", "Piano terra", "Domeniche", "Corsie", "Sale d'attesa", "Vetri", "Binari", "Cortili"]
                .enumerated().map { Album(id: "prova\($0.offset)", title: $0.element, artists: [ArtistRef(name: "Orchestra di prova")]) }
        }
        return Materiale(brani: tracce, album: album)
    }

    private nonisolated static func elenco(_ indirizzo: String) async -> [[String: String]] {
        guard let url = URL(string: indirizzo), let (dati, _) = try? await URLSession.shared.data(from: url),
              let json = try? JSONSerialization.jsonObject(with: dati) as? [String: Any],
              let voci = json["data"] as? [[String: Any]] else { return [] }
        // solo i campi che servono, in una forma che può passare da un compito all'altro
        return voci.map { voce in
            var riga: [String: String] = [:]
            if let id = voce["id"] as? Int { riga["id"] = String(id) }
            riga["titolo"] = voce["title"] as? String
            riga["artista"] = (voce["artist"] as? [String: Any])?["name"] as? String
            if let durata = voce["duration"] as? Int { riga["durata"] = String(durata) }
            let album = voce["album"] as? [String: Any]
            riga["album"] = album?["title"] as? String
            riga["copertina"] = album?["cover_xl"] as? String ?? album?["cover_big"] as? String
                ?? voce["cover_xl"] as? String ?? voce["cover_big"] as? String
            return riga
        }
    }

    private nonisolated static func brano(_ o: [String: String]) -> Track? {
        guard let id = o["id"], let titolo = o["titolo"] else { return nil }
        return Track(key: TrackKey.provider("dz", id), title: titolo, artists: [ArtistRef(name: o["artista"] ?? "")],
                     album: o["album"].map { AlbumRef(title: $0) }, durationMs: o["durata"].flatMap(Int.init).map { $0 * 1000 },
                     artwork: o["copertina"].flatMap(URL.init(string:)), refs: ["deezer": id])
    }

    private nonisolated static func disco(_ o: [String: String]) -> Album? {
        guard let id = o["id"], let titolo = o["titolo"] else { return nil }
        return Album(id: id, title: titolo, artists: [ArtistRef(name: o["artista"] ?? "")], artwork: o["copertina"].flatMap(URL.init(string:)))
    }

    // MARK: Persone

    var io: Persona {
        Persona(id: "io", handle: conto?.account?.handle ?? mio?.handle ?? "carpa", nome: mio?.nome ?? conto?.account?.nome ?? "carpa",
                foto: mio?.foto, colore: mio?.sfumatura.first ?? Tema.accentoScelto, amicizia: .io, anello: mio?.anelloVisibile)
    }

    /// Una persona con l'anello del suo profilo inventato, come lo manda il server fra le persone di una jam: la
    /// decorazione che ha scelto, il tema solo se è membro.
    func conAnello(_ persona: Persona) async -> Persona {
        var con = persona
        con.anello = persona.id == "io" ? await mioProfilo().anelloVisibile : (try? await profilo(di: persona.handle))?.anelloVisibile
        return con
    }

    func amicizia(_ handle: String) -> StatoAmicizia {
        if amici.contains(handle) { return .amico }
        if ricevute.contains(handle) { return .richiestaRicevuta }
        if inviate.contains(handle) { return .richiestaInviata }
        return .nessuno
    }

    func persona(_ handle: String) -> Persona? {
        guard var persona = persone.first(where: { $0.handle == handle }) else { return nil }
        persona.amicizia = amicizia(handle)
        if persona.amicizia == .amico { persona.vivo = vivoDi(handle) }
        return persona
    }

    /// Note veloci inventate per qualche amico (con scadenze da qui a poche ore), e per due di loro cosa ascoltano e, per
    /// una, la stanza che ospita: così profili ed elenchi si vedono vivi. Lo stato scritto non si mostra più: qui non c'è.
    func vivoDi(_ handle: String) -> Vivo {
        let ora = Date()
        func dopo(_ ore: Double) -> Date { ora.addingTimeInterval(ore * 3600) }
        switch handle {
        case "giuli":
            return Vivo(nota: NotaVeloce(testo: "new Khruangbin on repeat", scade: dopo(21)))
        case "sarabanda":
            return Vivo(nota: NotaVeloce(testo: "anyone up for a jam tonight?", scade: dopo(12)), stanza: "K7RM2X")
        case "martaviola":
            return Vivo(nota: NotaVeloce(testo: "back from Lisbon, send me your fado", scade: dopo(9)))
        case "elenoir":
            return Vivo(nota: NotaVeloce(testo: "on a diet of only B-sides", scade: dopo(4)))
        default:
            return Vivo()
        }
    }

    /// Cosa ascolta un amico, con dov'era arrivato e quando l'ha detto: i primi quattro suonano, il quinto è in pausa.
    func ascoltoDi(_ handle: String, brani: [Track]) -> AscoltoVivo? {
        guard let posto = amici.firstIndex(of: handle), posto < 6, let brano = brani.dropFirst(4 + posto).first else { return nil }
        let suona = posto < 4
        let dove = [71.0, 48.0, 133.0, 20.0, 97.0, 12.0][posto]
        // chi ha detto «suona» lo ha detto da pochi secondi; chi è in pausa da un po'
        return AscoltoVivo(brano: brano, suona: suona, posizione: dove, aggiornato: Date().addingTimeInterval(suona ? -6 : -(posto == 4 ? 240 : 4 * 3600)))
    }

    // MARK: Stagioni

    /// `2026-11` per il mese di oggi, spostato di qualche mese.
    static func stagione(mesiFa: Int = 0) -> String {
        let calendario = Calendar(identifier: .gregorian)
        let giorno = calendario.date(byAdding: .month, value: -mesiFa, to: Date()) ?? Date()
        let parti = calendario.dateComponents([.year, .month], from: giorno)
        return String(format: "%04d-%02d", parti.year ?? 2026, parti.month ?? 1)
    }

    /// Il primo istante del mese dopo quello della stagione.
    static func fine(_ stagione: String) -> Date {
        let parti = stagione.split(separator: "-").compactMap { Int($0) }
        var calendario = Calendar(identifier: .gregorian)
        calendario.timeZone = .current
        let inizio = calendario.date(from: DateComponents(year: parti.first ?? 2026, month: parti.last ?? 1, day: 1)) ?? Date()
        return calendario.date(byAdding: .month, value: 1, to: inizio) ?? inizio
    }

    func classifica(stagione richiesta: String?, soloAmici: Bool) -> Stagione {
        let corrente = Self.stagione()
        let id = richiesta ?? corrente
        let passate = [Self.stagione(mesiFa: 1), Self.stagione(mesiFa: 2)]
        // ogni mese un ordine diverso, sempre lo stesso a ogni apertura
        let passo = id == corrente ? 7 : (id == passate[0] ? 11 : 13)
        let ordine = persone.indices.map { persone[($0 * passo + 3) % persone.count] }
        // dove sto io: terzo questo mese, primo il mese scorso, lontano due mesi fa
        let mioPosto = id == corrente ? 3 : (id == passate[0] ? 1 : 143)

        var voci: [VoceClassifica] = []
        var posto = 1
        for persona in ordine {
            if posto == mioPosto {
                voci.append(VoceClassifica(posto: posto, persona: io, secondi: Self.secondi(posto, passo)))
                posto += 1
            }
            var conAmicizia = persona
            conAmicizia.amicizia = amicizia(persona.handle)
            voci.append(VoceClassifica(posto: posto, persona: conAmicizia, secondi: Self.secondi(posto, passo)))
            posto += 1
        }
        var mia = voci.first { $0.persona.amicizia == .io }
        if mia == nil { mia = VoceClassifica(posto: mioPosto, persona: io, secondi: 4 * 3600 + 38 * 60) }

        if soloAmici {
            let cerchia = voci.filter { $0.persona.amicizia == .amico || $0.persona.amicizia == .io }
            voci = cerchia.enumerated().map { VoceClassifica(posto: $0.offset + 1, persona: $0.element.persona, secondi: $0.element.secondi) }
            if mioPosto > 100 {
                // fuori dalla lista generale ma ultimo fra gli amici
                voci.append(VoceClassifica(posto: voci.count + 1, persona: io, secondi: mia?.secondi ?? 0))
            }
            mia = voci.first { $0.persona.amicizia == .io }
        }
        return Stagione(id: id, fine: Self.fine(id), definitiva: id != corrente, voci: voci, io: riservatezza.inClassifica ? mia : nil)
    }

    /// I secondi di ascolto di chi sta a un certo posto: scendono piano, con qualche minuto di scarto.
    private static func secondi(_ posto: Int, _ seme: Int) -> Int {
        switch posto {
        case 1: 71 * 3600 + 40 * 60
        case 2: 68 * 3600 + 5 * 60
        case 3: 64 * 3600 + 12 * 60
        default: Int(221_000 * pow(0.945, Double(posto - 4))) - (posto * seme * 131) % 900
        }
    }

    // MARK: Profili

    /// Vero se gli amici vedrebbero cosa ascolto: condivisione accesa e niente sessione privata.
    private var condivideAscolto: Bool { riservatezza.condividiAscolto && !riservatezza.sessionePrivata }

    func mioProfilo() async -> Profilo {
        // le visite seguono la riservatezza anche sul profilo già pronto
        if var mio { mio.visite = riservatezza.mostraVisite ? 2418 : nil; mio.vivo.condivide = condivideAscolto; return mio }
        let m = await materiale()
        if var mio { mio.visite = riservatezza.mostraVisite ? 2418 : nil; mio.vivo.condivide = condivideAscolto; return mio }
        let album = m.album, brani = m.brani
        let calendario = Calendar(identifier: .gregorian)
        func giorno(_ anno: Int, _ mese: Int, _ g: Int) -> Date? { calendario.date(from: DateComponents(year: anno, month: mese, day: g)) }
        let scorsa = Self.stagione(mesiFa: 1)
        // `PROVA_SENZA_BADGE=1`: solo due badge, per vedere le decorazioni chiuse; `PROVA_SOSTEGNO=caffe`: gli stessi due più
        // supporter, cioè chi ha offerto un caffè una volta (le stanze pubbliche sì, la personalizzazione del profilo no)
        let caffe = Prova.valore("PROVA_SOSTEGNO") == "caffe"
        let pochi = Prova.valore("PROVA_SENZA_BADGE") != nil || caffe
        let ottenuti = pochi ? [Badge(id: "mover"), Badge(id: "host")] + (caffe ? [Badge(id: "supporter")] : []) : [
            Badge(id: "founder", ottenuto: giorno(2026, 3, 2)), Badge(id: "early_supporter", ottenuto: giorno(2026, 3, 2)),
            Badge(id: "season_champion", stagione: scorsa, posto: 1, ottenuto: Self.fine(scorsa)),
            Badge(id: "streak_30", ottenuto: giorno(2026, 10, 16)), Badge(id: "host", ottenuto: giorno(2026, 9, 21)),
            Badge(id: "member", livello: 2, ottenuto: giorno(2026, 6, 1)), Badge(id: "minutes_10k", ottenuto: giorno(2026, 8, 4)),
            Badge(id: "curator", ottenuto: giorno(2026, 7, 19)), Badge(id: "mover", ottenuto: giorno(2026, 3, 5)),
            Badge(id: "minutes_1k", ottenuto: giorno(2026, 3, 20)), Badge(id: "streak_7", ottenuto: giorno(2026, 9, 23)),
        ]
        let mia = classifica(stagione: nil, soloAmici: false).io
        var profilo = Profilo(nome: "carpa", handle: conto?.account?.handle ?? "carpa",
                              bio: "Warm synths, round bass, records to play all the way through.",
                              foto: album.dropFirst(8).first?.artwork, banner: album.dropFirst(7).first?.artwork,
                              sfumatura: [0x6E7FD8, 0xD07AA8], badge: Array(ottenuti.prefix(6)),
                              vetrina: Array(album.dropFirst(2).prefix(4)), amici: amici.count,
                              oreStagione: (mia?.secondi ?? 0) / 3600, postoStagione: mia?.posto, giorniDiFila: 41)
        profilo.id = "io"
        profilo.amicizia = .io
        profilo.badgeOttenuti = ottenuti
        // i numeri dell'avanzamento, coerenti coi badge qui sopra: 10k minuti verso i 100k, 30 giorni verso i 100,
        // curatore verso i 100 follower, host già preso
        profilo.progressi = Profilo.Progressi(minuti: 14_820, serie: 41, follower: 64, stanze: 12)
        // founder: i bonus dei membri sono tutti aperti. Di base bordo Gold e anello Shadow, come sulla tavola; si cambiano
        // con `PROVA_BORDO=gold|shadow|neon|none` e `PROVA_ANELLO=gold|shadow|neon|line|double|none` (`dither`, il nome di
        // prima di neon, vale ancora neon). L'immagine dietro
        // tutta la scheda solo con `PROVA_SFONDO=1` (o `PROVA_GIF`), così le prove delle tinte si vedono.
        profilo.membro = Profilo.membro(ottenuti)
        profilo.stanzePubbliche = Profilo.stanzePubbliche(ottenuti)
        profilo.bordo = Prova.valore("PROVA_BORDO").map { TemaMembro(id: $0) } ?? (profilo.membro ? .oro : nil)
        if Prova.valore("PROVA_SFONDO") != nil { profilo.sfondo = album.dropFirst(4).first?.artwork }
        profilo.schedaOpacita = Double(Prova.valore("PROVA_VELO") ?? "") ?? SfondoIntero.veloDiBase
        profilo.schedaSfocatura = Double(Prova.valore("PROVA_SFOCATURA") ?? "") ?? 0
        profilo.mix = Int(Prova.valore("PROVA_MIX") ?? "") ?? 50
        // `PROVA_BIO=<testo>`: un'altra bio, per vedere la scheda (e il suo bordo) a un'altra altezza
        if let bio = Prova.valore("PROVA_BIO") { profilo.bio = bio }
        profilo.accento = 0x6E7FD8
        profilo.effettoNome = .nessuno
        // la decorazione si cambia con `PROVA_DECORAZIONE=<id>` (`none` la toglie)
        let decorazione = Prova.valore("PROVA_DECORAZIONE").map { $0 == "none" ? nil : $0 } ?? (pochi ? nil : "laurel")
        let anello = Prova.valore("PROVA_ANELLO") ?? (pochi ? "line" : "shadow")
        profilo.anello = Profilo.Anello(colore: 0x6E7FD8, doppio: anello == "double", linea: anello != "none", decorazione: decorazione,
                                        tema: TemaMembro(id: anello))
        profilo.inni = Array(brani.dropFirst(2).prefix(3))
        profilo.luogo = "Milano"
        profilo.pronomi = "he/him"
        // tre con l'anteprima ricca (YouTube, Spotify, SoundCloud), poi un social, il codice e un sito
        profilo.legami = [
            Profilo.Legame(tipo: "video", url: URL(string: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")!, etichetta: nil),
            Profilo.Legame(tipo: "musica", url: URL(string: "https://open.spotify.com/track/4cOdK2wGLETKBW3PvgPWqT")!, etichetta: nil),
            Profilo.Legame(tipo: "musica", url: URL(string: "https://soundcloud.com/forss/flickermood")!, etichetta: nil),
            Profilo.Legame(tipo: "social", url: URL(string: "https://instagram.com/carpa")!, etichetta: nil),
            Profilo.Legame(tipo: "codice", url: URL(string: "https://github.com/carpaaaaa/wavo")!, etichetta: nil),
            Profilo.Legame(tipo: "sito", url: URL(string: "https://carpa.example.com")!, etichetta: nil),
        ]
        profilo.visite = riservatezza.mostraVisite ? 2418 : nil
        profilo.discord = "carpa"
        // `PROVA_SENZA_NOTA=1`: il mio profilo senza la nota (si vede il segno per scriverne una)
        profilo.vivo = Vivo(nota: Prova.valore("PROVA_SENZA_NOTA") == nil
                                ? NotaVeloce(testo: "slow records only today", scade: Date().addingTimeInterval(19 * 3600)) : nil)
        profilo.playlist = zip(["notti in tangenziale", "buonumore", "da corsa"], album.dropFirst(2))
            .map { Profilo.Lista(id: $0.0, nome: $0.0, copertina: $0.1.artwork) }
        if let animata = Prova.valore("PROVA_GIF") {
            let file = URL(fileURLWithPath: animata)
            profilo.foto = file
            profilo.banner = file
            profilo.sfondo = file
        }
        // per le prove della scheda: `PROVA_NOME` (un nome lungo), `PROVA_CARATTERE` e `PROVA_EFFETTO` (i valori grezzi
        // degli elenchi del profilo), `PROVA_VUOTO` (un account appena nato: niente tinte, foto, banner né anello)
        if Prova.valore("PROVA_SENZA_VISITE") != nil { riservatezza.mostraVisite = false; profilo.visite = nil }
        if let nome = Prova.valore("PROVA_NOME") { profilo.nome = nome }
        // `PROVA_TINTE=000000,6E7FD8`: le due tinte della scheda, in esadecimale
        if let tinte = Prova.valore("PROVA_TINTE") { profilo.sfumatura = tinte.split(separator: ",").compactMap { UInt32($0, radix: 16) } }
        if let carattere = Prova.valore("PROVA_CARATTERE").flatMap(Profilo.CarattereNome.init(rawValue:)) { profilo.carattereNome = carattere }
        if let effetto = Prova.valore("PROVA_EFFETTO").flatMap(Profilo.EffettoNome.init(rawValue:)) { profilo.effettoNome = effetto }
        if Prova.valore("PROVA_VUOTO") != nil {
            profilo.sfumatura = []
            profilo.accento = nil
            profilo.foto = nil
            profilo.banner = nil
            profilo.anello = nil
        }
        profilo.vivo.condivide = condivideAscolto
        mio = profilo
        return profilo
    }

    func imposta(mio profilo: Profilo) { mio = profilo }

    /// Solo per le prove (`PROVA_DIVENTA_MEMBRO`): il mio profilo diventa membro come quando il badge `member` arriva dal
    /// server, e il server rimanda il bordo e l'anello Gold salvati prima.
    func diventaMembro() async {
        var profilo = await mioProfilo()
        guard !profilo.membro else { return }
        profilo.badgeOttenuti.append(Badge(id: "member", livello: 1, ottenuto: Date()))
        profilo.membro = true
        profilo.stanzePubbliche = true
        profilo.bordo = .oro
        profilo.anello?.tema = .oro
        mio = profilo
    }

    /// Com'è vestito il profilo inventato di chi sta a quel posto dell'elenco: badge, tinte, banner, anello, decorazione,
    /// nome e bordo. Sincrono, con le copertine già lette: lo usano il profilo e la classifica, che così mostrano la stessa
    /// persona allo stesso modo.
    func vestito(_ posto: Int, album: [Album]) -> Profilo {
        let persona = persone[posto]
        let scorsa = Self.stagione(mesiFa: 1)
        var badge: [Badge] = []
        if posto < 20 { badge.append(Badge(id: "early_supporter")) }
        if posto % 4 == 0 { badge.append(Badge(id: "season_podium", stagione: scorsa, posto: 2 + posto % 2, ottenuto: Self.fine(scorsa))) }
        if posto % 3 == 0 { badge.append(Badge(id: "streak_30")) } else { badge.append(Badge(id: "streak_7")) }
        if posto % 2 == 0 { badge.append(Badge(id: "minutes_10k")) }
        if posto % 5 == 0 { badge.append(Badge(id: "curator")) }
        if posto % 6 == 1 { badge.append(Badge(id: "member", livello: 1 + posto % 3)) }

        var profilo = Profilo(nome: persona.nome, handle: persona.handle, bio: "", foto: nil,
                              banner: posto % 3 == 1 && !album.isEmpty ? album[(posto + 5) % album.count].artwork : nil,
                              sfumatura: [persona.colore, Self.tinte[(posto + 3) % Self.tinte.count]], verso: Double(100 + posto * 23 % 120),
                              badge: badge, vetrina: [], amici: 0, oreStagione: 0, postoStagione: nil, giorniDiFila: 0)
        profilo.id = persona.id
        profilo.amicizia = amicizia(persona.handle)
        profilo.badgeOttenuti = badge
        // il diritto ai bonus degli altri si legge dai badge, come col server
        profilo.membro = Profilo.membro(badge)
        profilo.stanzePubbliche = Profilo.stanzePubbliche(badge)
        profilo.accento = persona.colore
        // qualcuno si è sbizzarrito, per vedere ogni personalizzazione
        switch posto {
        case 0:
            if !album.isEmpty { profilo.banner = album[6 % album.count].artwork }
            profilo.effettoNome = .tinta
            profilo.carattereNome = .grotesk
            profilo.anello = Profilo.Anello(colore: persona.colore, doppio: true, linea: false, decorazione: "gems")
        case 1:
            // membro (livello 2): bordo Neon e anello Gold, per vedere i temi sul profilo di un altro
            profilo.effettoNome = .luccichio
            profilo.bordo = .neon
            profilo.anello = Profilo.Anello(colore: persona.colore, tema: .oro)
        case 2:
            profilo.effettoNome = .sfumato
            profilo.carattereNome = .serif
        case 3:
            profilo.effettoNome = .rilievo
            profilo.carattereNome = .wide
        // tre membri che nella classifica di prova stanno fra i primi quindici, uno per tema dell'anello
        case 7:
            // bordo e anello Shadow, con la decorazione nei colori del tema
            profilo.bordo = .ombra
            profilo.anello = Profilo.Anello(colore: persona.colore, decorazione: "rays", tema: .ombra)
        case 19:
            // anello Gold con i gioielli d'oro, bordo Gold
            profilo.bordo = .oro
            profilo.effettoNome = .sfumato
            profilo.anello = Profilo.Anello(colore: persona.colore, decorazione: "gems", tema: .oro)
        case 31:
            // anello Neon con la decorazione accesa, bordo Neon
            profilo.bordo = .neon
            profilo.carattereNome = .serif
            profilo.anello = Profilo.Anello(colore: persona.colore, decorazione: "gems", tema: .neon)
        default: break
        }
        // le decorazioni degli altri, ognuna fra quelle che avrebbero sbloccato: chi è membro i gioielli, chi è stato sul podio
        // l'alloro, qualcuno una delle libere
        if profilo.anello == nil && posto > 3 {
            let libere = ["stitch", "beads", "dial", "grooves"]
            let scelta = posto % 6 == 1 ? "gems" : posto % 4 == 0 ? "laurel" : posto % 3 == 0 ? libere[posto % 4] : nil
            if let scelta { profilo.anello = Profilo.Anello(colore: persona.colore, linea: posto % 2 == 0, decorazione: scelta) }
        }
        return profilo
    }

    /// Il profilo di un'altra persona: inventato a partire dal suo posto nell'elenco, sempre uguale.
    func profilo(di handle: String) async throws -> Profilo {
        guard let posto = persone.firstIndex(where: { $0.handle == handle }) else { throw Avviso("Can't find anyone with this name.") }
        let m = await materiale()
        let album = m.album, brani = m.brani
        let frasi = ["Whole records, closed headphones, no skipping.", "Four on the floor at night, pianos in the morning.",
                     "I collect B-sides and train rides.", "Here for the Friday jams.", "More bass, please.",
                     "I listen to everything, remember little, save it all.", "Crooked guitars and close voices.", "I make a playlist for every season."]
        let citta = ["Bologna", "Torino", "Roma", "Napoli", "Bari", "Genova", "Firenze", "Padova"]
        let nomiListe = ["domenica lenta", "in treno", "per cucinare", "solo bassi", "cassa dritta", "da leggere", "pioggia sui vetri", "prima di uscire"]
        let voce = classifica(stagione: nil, soloAmici: false).voci.first { $0.persona.handle == handle }

        func giro<T>(_ elenco: [T], da inizio: Int, _ quanti: Int) -> [T] {
            guard !elenco.isEmpty else { return [] }
            return (0..<min(quanti, elenco.count)).map { elenco[(inizio + $0) % elenco.count] }
        }
        var profilo = vestito(posto, album: album)
        profilo.bio = frasi[posto % frasi.count]
        profilo.vetrina = giro(album, da: posto * 3, 3 + posto % 4)
        profilo.amici = 12 + posto * 3
        profilo.oreStagione = (voce?.secondi ?? 0) / 3600
        profilo.postoStagione = voce?.posto
        profilo.giorniDiFila = 3 + posto * 5 % 60
        if posto % 2 == 0 { profilo.luogo = citta[posto / 2 % citta.count] }
        if posto % 3 == 0 { profilo.pronomi = posto % 2 == 0 ? "she/her" : "he/him" }
        profilo.playlist = giro(Array(nomiListe.indices), da: posto, 2 + posto % 3).map {
            Profilo.Lista(id: "\(handle)-\($0)", nome: nomiListe[$0], copertina: album[($0 + posto) % album.count].artwork)
        }
        if amici.contains(handle) {
            profilo.inComune = amici.enumerated().filter { $0.element != handle && ($0.offset + posto) % 3 == 0 }
                .compactMap { self.persona($0.element) }
            if let ascolto = amici.firstIndex(of: handle), ascolto < 6 {
                profilo.ascolta = brani.dropFirst(4 + ascolto).first
                profilo.suona = ascolto < 4
            }
            profilo.vivo = vivoDi(handle)
            profilo.vivo.ascolto = ascoltoDi(handle, brani: brani)
        }
        // il resto di chi si è sbizzarrito: l'immagine dietro la scheda, le canzoni, le visite, i link
        switch posto {
        case 0:
            profilo.sfondo = album[9 % album.count].artwork
            profilo.schedaOpacita = 0.78
            profilo.schedaSfocatura = 22
            profilo.inno = brani.dropFirst(7).first
            profilo.visite = 1206
            profilo.legami = [Profilo.Legame(tipo: "sito", url: URL(string: "https://giulia.example.com")!, etichetta: nil),
                              Profilo.Legame(tipo: "video", url: URL(string: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")!, etichetta: nil)]
        case 1:
            profilo.inno = brani.dropFirst(9).first
            profilo.visite = 418
        case 2:
            profilo.visite = 96
        case 3:
            profilo.inno = brani.dropFirst(11).first
        default: break
        }
        // qualche link in più per vedere le pillole: un social col suo nome, e il codice
        if posto > 3 {
            if posto % 2 == 0 { profilo.legami.append(Profilo.Legame(tipo: "social", url: URL(string: "https://instagram.com/\(handle.replacingOccurrences(of: ".", with: "_"))")!, etichetta: nil)) }
            if posto % 5 == 0 { profilo.legami.append(Profilo.Legame(tipo: "codice", url: URL(string: "https://github.com/\(handle.replacingOccurrences(of: ".", with: "-"))")!, etichetta: nil)) }
            if posto % 3 == 0 { profilo.legami.append(Profilo.Legame(tipo: "musica", url: URL(string: "https://soundcloud.com/\(handle.replacingOccurrences(of: ".", with: "-"))/mix-\(posto)")!, etichetta: nil)) }
        }
        return profilo
    }

    /// Com'è vestita ogni voce della classifica di prova: gli altri come i loro profili inventati, io come il mio. Il
    /// banner solo per chi ha i bonus, come fa il server.
    func vestiClassifica(_ tavola: Stagione) async -> Stagione {
        let album = await materiale().album
        var mio = await mioProfilo()
        if !mio.membro { mio.banner = nil }
        func veste(_ voce: VoceClassifica) -> VoceClassifica {
            var voce = voce
            if voce.persona.amicizia == .io {
                voce.aspetto = mio
            } else if let posto = persone.firstIndex(where: { $0.id == voce.persona.id }) {
                var aspetto = vestito(posto, album: album)
                if !aspetto.membro { aspetto.banner = nil }
                voce.aspetto = aspetto
            }
            return voce
        }
        var vestita = tavola
        vestita.voci = tavola.voci.map(veste)
        vestita.io = tavola.io.map(veste)
        return vestita
    }
}

// MARK: - Amici, profili, classifica

@MainActor final class ProvaSociale: ServizioSociale {
    private var mondo: MondoProva { .comune }

    init() {
        // le copertine arrivano dalla rete: meglio partire subito
        Task { _ = await MondoProva.comune.materiale() }
    }

    func amiciInAscolto() async throws -> [AmicoInAscolto] {
        // per provare la lastra vuota della Home
        if Prova.valore("PROVA_AMICI") == "nessuno" { return [] }
        let brani = await mondo.materiale().brani
        return mondo.amici.prefix(6).enumerated().compactMap { posto, handle in
            guard let persona = mondo.persona(handle) else { return nil }
            var vivo = persona.vivo
            vivo.ascolto = mondo.ascoltoDi(handle, brani: brani)
            return AmicoInAscolto(id: persona.id, nome: persona.nome, handle: persona.handle, foto: persona.foto, colore: persona.colore,
                                  brano: brani.dropFirst(4 + posto).first, suona: posto < 4, vivo: vivo)
        }
    }

    func amici() async throws -> [Persona] { mondo.amici.compactMap(mondo.persona) }

    func richieste() async throws -> [RichiestaAmicizia] {
        mondo.ricevute.compactMap(mondo.persona).map { RichiestaAmicizia(id: $0.id, persona: $0, ricevuta: true) }
            + mondo.inviate.compactMap(mondo.persona).map { RichiestaAmicizia(id: $0.id, persona: $0, ricevuta: false) }
    }

    func chiediAmicizia(handle scritto: String) async throws {
        let handle = scritto.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "@")).lowercased()
        guard !handle.isEmpty else { throw Avviso("Enter the name of the person you want to add.") }
        if handle == mondo.io.handle { throw Avviso("That's you.") }
        guard mondo.persone.contains(where: { $0.handle == handle }) else { throw Avviso("Can't find anyone called @\(handle).") }
        switch mondo.amicizia(handle) {
        case .amico: throw Avviso("You're already friends.")
        case .richiestaInviata: throw Avviso("You already asked. Wait for the reply.")
        case .richiestaRicevuta:
            // chi chiede a chi aveva già chiesto: amici subito
            mondo.ricevute.removeAll { $0 == handle }
            mondo.amici.append(handle)
        case .nessuno, .io:
            mondo.inviate.append(handle)
        }
    }

    func rispondi(richiesta id: String, accetta: Bool) async throws {
        guard mondo.ricevute.contains(id) else { return }
        mondo.ricevute.removeAll { $0 == id }
        if accetta { mondo.amici.append(id) }
    }

    func annulla(richiesta id: String) async throws { mondo.inviate.removeAll { $0 == id } }

    func rimuoviAmico(_ id: String) async throws { mondo.amici.removeAll { $0 == id } }

    func cercaPersone(_ testo: String) async throws -> [Persona] {
        let cercato = testo.trimmingCharacters(in: CharacterSet(charactersIn: "@ ")).lowercased()
        guard !cercato.isEmpty else { return [] }
        return mondo.persone.filter { $0.handle.contains(cercato) || $0.nome.lowercased().hasPrefix(cercato) }
            .compactMap { mondo.persona($0.handle) }
    }

    func profilo(handle: String?) async throws -> Profilo {
        guard let handle, handle != mondo.io.handle else { return await mondo.mioProfilo() }
        var altro = try await mondo.profilo(di: handle)
        ProvaGusti.arricchisci(&altro)
        return altro
    }

    func anteprimaLegame(handle: String, url: URL) async -> AnteprimaLegame? {
        // un'attesa breve come quella della rete, poi quello che direbbe il sito; le miniature sono copertine del mondo di prova
        try? await Task.sleep(for: .milliseconds(Prova.valore("PROVA_ANTEPRIMA") == "lenta" ? 600_000 : 350))
        let album = await mondo.materiale().album
        let miniatura = album.dropFirst(url.absoluteString.utf8.reduce(0) { $0 &+ Int($1) } % max(1, album.count)).first?.artwork
        let host = url.host() ?? ""
        if host.contains("youtube") || host == "youtu.be" {
            return AnteprimaLegame(fornitore: "YouTube", tipo: "video", titolo: "Slow synths for rainy Sundays (live in the studio)", autore: "carpa", miniatura: miniatura)
        }
        if host.contains("spotify") { return AnteprimaLegame(fornitore: "Spotify", tipo: "track", titolo: "Notti in tangenziale", miniatura: miniatura) }
        if host.contains("soundcloud") { return AnteprimaLegame(fornitore: "SoundCloud", tipo: "track", titolo: "Flickermood", autore: "Forss", miniatura: miniatura) }
        return nil
    }

    func salva(_ modifica: ModificaProfilo, passo: (PassoSalvataggio) -> Void) async throws -> Profilo {
        var profilo = await mondo.mioProfilo()
        let nome = modifica.nome.trimmingCharacters(in: .whitespaces)
        guard (1...32).contains(nome.count) else { throw Avviso("The name must be 1 to 32 characters.") }
        guard modifica.bio.count <= 190 else { throw Avviso("The bio can be up to 190 characters.") }
        if modifica.handle != profilo.handle {
            if let difetto = RegoleHandle.difetto(modifica.handle) { throw Avviso(difetto + ".") }
            guard await ProvaAccount.esito(modifica.handle, mio: profilo.handle) == .libero else { throw Avviso("@\(modifica.handle) is already taken.") }
        }
        guard modifica.legami.count <= 6, modifica.legami.allSatisfy({ $0.url.scheme == "https" }) else {
            throw Avviso("Up to six links, each starting with https.")
        }
        if let id = modifica.anello?.decorazione, !profilo.puoUsare(id: id) { throw Avviso("That photo decoration isn't unlocked yet. Pick another one.") }
        // come il server: i bonus dei membri senza il diritto rispondono «members_only»
        if !profilo.membro, modifica.bordo != nil || modifica.anello?.tema != nil || modifica.nuovoSfondo != nil {
            throw Avviso(TestiMembri.soloMembri)
        }
        profilo.nome = nome
        profilo.handle = modifica.handle
        profilo.bio = modifica.bio
        profilo.pronomi = modifica.pronomi
        profilo.luogo = modifica.luogo
        profilo.accento = modifica.accento
        profilo.sfumatura = modifica.sfumatura
        profilo.verso = modifica.verso
        // in memoria il file scelto fa da immagine: il server vero lo riceve e rimanda il suo indirizzo
        if modifica.togliFoto { profilo.foto = nil } else if let file = modifica.nuovaFoto { profilo.foto = file }
        if modifica.togliBanner { profilo.banner = nil } else if let file = modifica.nuovoBanner { profilo.banner = file }
        if modifica.togliSfondo { profilo.sfondo = nil } else if let file = modifica.nuovoSfondo { profilo.sfondo = file }
        profilo.schedaOpacita = min(1, max(0.2, modifica.schedaOpacita))
        profilo.schedaSfocatura = min(40, max(0, modifica.schedaSfocatura))
        profilo.mix = min(100, max(0, modifica.mix))
        profilo.bordo = modifica.bordo
        profilo.effettoNome = modifica.effettoNome
        profilo.carattereNome = modifica.carattereNome
        profilo.anello = modifica.anello
        profilo.inni = Array(modifica.inni.prefix(3))
        profilo.vetrina = Array(modifica.vetrina.prefix(6))
        profilo.legami = modifica.legami
        let discord = modifica.discord.trimmingCharacters(in: .whitespaces)
        profilo.discord = discord.isEmpty ? nil : discord
        profilo.badge = Array(modifica.badgeInVista.prefix(6))
        mondo.imposta(mio: profilo)
        if var conto = mondo.conto?.account {
            conto.handle = profilo.handle
            conto.nome = profilo.nome
            mondo.conto?.account = conto
        }
        // in memoria tutto arriva insieme: i passi si dicono uno dopo l'altro, come col server
        passo(.profilo)
        if modifica.nuovaFoto != nil || modifica.togliFoto { passo(.foto) }
        if modifica.nuovoBanner != nil || modifica.togliBanner { passo(.banner) }
        if modifica.nuovoSfondo != nil || modifica.togliSfondo { passo(.sfondo) }
        return profilo
    }

    func imposta(stato: StatoScritto?) async throws {
        var profilo = await mondo.mioProfilo()
        profilo.vivo.stato = stato.flatMap { $0.vuoto ? nil : $0 }
        mondo.imposta(mio: profilo)
    }

    func imposta(nota: String?) async throws {
        var profilo = await mondo.mioProfilo()
        let testo = String((nota ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(NotaVeloce.massimo))
        profilo.vivo.nota = testo.isEmpty ? nil : NotaVeloce(testo: testo, scade: Date().addingTimeInterval(24 * 3600))
        mondo.imposta(mio: profilo)
    }

    func riservatezza() async throws -> Riservatezza { mondo.riservatezza }

    func salva(_ riservatezza: Riservatezza) async throws { mondo.riservatezza = riservatezza }

    func classifica(stagione: String?, soloAmici: Bool) async throws -> Stagione {
        await mondo.vestiClassifica(mondo.classifica(stagione: stagione, soloAmici: soloAmici))
    }

    func stagioniPassate() async throws -> [String] { [MondoProva.stagione(mesiFa: 1), MondoProva.stagione(mesiFa: 2)] }
}

// MARK: - Account

@MainActor @Observable final class ProvaAccount: ServizioAccount {
    var account: Account? = Account(id: "io", email: "carpa@example.com", handle: "carpa", nome: "carpa")

    @ObservationIgnored private var inAttesa: Account?
    private static let riservati: Set<String> = ["admin", "support", "official", "staff", "system", "aiuto", "profilo", "classifica",
                                                 "amici", "impostazioni", Marchio.nome.lowercased()]

    init() { MondoProva.comune.conto = self }

    func registra(email: String, password: String, handle: String, nome: String) async throws {
        try await Task.sleep(for: .milliseconds(350))
        guard Self.sembraEmail(email) else { throw Avviso("This email doesn't look right.") }
        guard password.count >= 8 else { throw Avviso("The password needs at least 8 characters.") }
        if email.lowercased() == "carpa@example.com" { throw Avviso("There's already an account with this email. Try signing in.") }
        switch await handleLibero(handle) {
        case .libero: break
        case .occupato: throw Avviso("@\(handle) is already taken.")
        case .riservato: throw Avviso("@\(handle) can't be used.")
        case .nonValido(let difetto): throw Avviso(difetto + ".")
        }
        let mostrato = nome.trimmingCharacters(in: .whitespaces)
        inAttesa = Account(id: "nuovo", email: email, handle: handle, nome: mostrato.isEmpty ? handle : mostrato)
    }

    func verifica(email: String, codice: String) async throws {
        try await Task.sleep(for: .milliseconds(350))
        guard codice == "123456" else { throw Avviso("That code isn't right. Check the email and try again.") }
        account = inAttesa ?? Account(id: "nuovo", email: email, handle: "new", nome: "New")
        inAttesa = nil
    }

    func rimandaCodice(email: String) async throws { try await Task.sleep(for: .milliseconds(350)) }

    func entra(login: String, password: String) async throws {
        try await Task.sleep(for: .milliseconds(350))
        let chi = login.trimmingCharacters(in: CharacterSet(charactersIn: "@ ")).lowercased()
        guard !chi.isEmpty, !password.isEmpty else { throw Avviso("Enter your email and password.") }
        guard chi == "carpa" || chi == "carpa@example.com", password.count >= 8 else { throw Avviso("Wrong email or password.") }
        account = Account(id: "io", email: "carpa@example.com", handle: "carpa", nome: "carpa")
    }

    func entraConDiscord() async throws {
        try await Task.sleep(for: .milliseconds(600))
        account = Account(id: "io", email: "carpa@example.com", handle: "carpa", nome: "carpa")
    }

    func entraConGoogle() async throws {
        try await Task.sleep(for: .milliseconds(600))
        account = Account(id: "io", email: "carpa@example.com", handle: "carpa", nome: "carpa")
    }

    func collega(_ esterno: AccountEsterno) async throws {
        try await Task.sleep(for: .milliseconds(400))
        if esterno == .google { account?.google = true } else { account?.discord = "carpa" }
    }

    func scollega(_ esterno: AccountEsterno) async throws {
        try await Task.sleep(for: .milliseconds(250))
        if esterno == .google { account?.google = false } else { account?.discord = nil }
    }

    func scegliHandle(_ handle: String) async throws {
        try await Task.sleep(for: .milliseconds(300))
        account?.handle = handle
        account?.scegliHandle = false
    }

    func esci() async { account = nil }

    func elimina() async throws {
        try await Task.sleep(for: .milliseconds(350))
        account = nil
    }

    func handleLibero(_ handle: String) async -> EsitoHandle { await Self.esito(handle, mio: account?.handle) }

    /// La stessa risposta del controllo del server: regole, parole riservate, nomi già presi.
    static func esito(_ handle: String, mio: String?) async -> EsitoHandle {
        try? await Task.sleep(for: .milliseconds(250))
        if let difetto = RegoleHandle.difetto(handle) { return .nonValido(difetto) }
        if handle == mio { return .libero }
        if riservati.contains(handle) { return .riservato }
        if handle == "carpa" || MondoProva.comune.persone.contains(where: { $0.handle == handle }) { return .occupato }
        return .libero
    }

    static func sembraEmail(_ testo: String) -> Bool {
        let parti = testo.split(separator: "@", omittingEmptySubsequences: false)
        return parti.count == 2 && !parti[0].isEmpty && parti[1].contains(".") && !parti[1].hasSuffix(".") && !testo.contains(" ")
    }
}

// MARK: - Jam

@MainActor @Observable final class ProvaJam: ServizioJam {
    var stato: StatoJam?

    /// Sei caratteri senza quelli che si confondono (0 e O, 1 e I).
    static let alfabeto = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
    private var mondo: MondoProva { .comune }

    init() {
        if let modo = Prova.valore("PROVA_JAM") {
            Task { await self.riempi(mia: modo != "ospite") }
        }
        // `PROVA_ASCOLTA_CON=giuli`: come se si fosse appena premuto «Listen with me» sul profilo di quell'amico
        if let handle = Prova.valore("PROVA_ASCOLTA_CON") {
            Task {
                let brani = await MondoProva.comune.materiale().brani
                guard let persona = MondoProva.comune.persona(handle), let ascolto = MondoProva.comune.ascoltoDi(handle, brani: brani) else { return }
                try? await self.ascolta(con: persona, brano: ascolto.brano, posizione: ascolto.posizioneOra())
            }
        }
    }

    func apri() async throws { try await apri(annuncio: AnnuncioStanza()) }

    func apri(annuncio: AnnuncioStanza) async throws {
        // come il server: titolo, riga e pubblica vengono con qualsiasi sostegno (le stanze pubbliche)
        if !annuncio.vuoto, !(await mondo.mioProfilo().stanzePubbliche) { throw Avviso(TestiMembri.soloSostenitori) }
        try await Task.sleep(for: .milliseconds(250))
        let codice = String((0..<6).map { _ in Self.alfabeto.randomElement()! })
        var nuova = StatoJam(codice: codice, padrone: mondo.io, persone: [mondo.io], coda: [], corrente: nil, sonoIlPadrone: true)
        nuova.annuncio = Self.pulito(annuncio)
        stato = nuova
    }

    func imposta(annuncio: AnnuncioStanza) async throws {
        guard let adesso = stato?.annuncio, stato?.sonoIlPadrone == true else { throw Avviso("Only the host can change the room.") }
        // come il server (e come JamVera, che manda solo quello che cambia): un titolo o una riga nuovi, o la stanza che
        // diventa pubblica, vengono con un sostegno; togliere, o lasciare com'è, no
        let voluto = Self.pulito(annuncio)
        let aggiunge = (!voluto.titolo.isEmpty && voluto.titolo != adesso.titolo) || (!voluto.riga.isEmpty && voluto.riga != adesso.riga)
            || (voluto.pubblica && !adesso.pubblica)
        if aggiunge, !(await mondo.mioProfilo().stanzePubbliche) { throw Avviso(TestiMembri.soloSostenitori) }
        stato?.annuncio = voluto
    }

    /// Senza titolo una stanza non è pubblica, come sul server; titolo e riga tagliati come li conta lui.
    private static func pulito(_ a: AnnuncioStanza) -> AnnuncioStanza {
        let titolo = AnnuncioStanza.taglia(a.titolo.trimmingCharacters(in: .whitespaces), AnnuncioStanza.massimoTitolo)
        let riga = AnnuncioStanza.taglia(a.riga.trimmingCharacters(in: .whitespaces), AnnuncioStanza.massimoRiga)
        return AnnuncioStanza(titolo: titolo, riga: riga, pubblica: a.pubblica && !titolo.isEmpty)
    }

    /// Sei stanze pubbliche inventate, nell'ordine del server (più persone prima), con le copertine del mondo di prova.
    /// Tre suonano artisti delle classifiche (quelli della cronologia di prova: vicine ai miei gusti, chi più chi meno),
    /// tre musica lontana, senza copertina: così l'ordine sui gusti si vede.
    /// `PROVA_STANZE=nessuna` non ne dà nessuna (la fila sparisce dalla Home), `PROVA_STANZE=una` una sola, la più lontana.
    func stanzePubbliche() async throws -> [StanzaPubblica] {
        let quante = Prova.valore("PROVA_STANZE")
        if quante == "nessuna" { return [] }
        let brani = await mondo.materiale().brani
        let ospiti = ["martaviola", "pietro_b", "elenoir", "dario.exe", "beatape", "lucabasso"].compactMap(mondo.persona)
        let righe = [("Rainy desk", "Lo-fi and jazz to work to", 23), ("Late night synths", "Slow and shiny, for after midnight", 14),
                     ("Gym hour", "Loud, fast, no ballads", 9), ("Sunday cleaning", "", 6),
                     ("Blue notes", "Only records from before 1965", 4), ("Choir practice", "Sacred music, start to end", 2)]
        let codici = ["M3KXFA", "TQ4WPN", "Y6CJBE", "H8VZRD", "B5NQTS", "C9WMRL"]
        // la musica di ogni stanza: (posti dei brani di classifica in coda) oppure artisti lontani, senza copertina vera
        let lontane: [Int: [String]] = [0: ["Bill Evans", "Chet Baker", "Bill Evans"], 4: ["John Coltrane", "Miles Davis", "Thelonious Monk"],
                                        5: ["Arvo Pärt", "Hildegard von Bingen"]]
        let vicine: [Int: [Int]] = [1: [1, 1, 4, 1], 2: [7, 9, 7], 3: [0, 2, 3, 5]]
        let stanze = zip(ospiti, righe).enumerated().map { posto, coppia in
            let (ospite, riga) = coppia
            var artisti: [StanzaPubblica.Artista] = []
            let brano: Track?
            if let nomi = lontane[posto] {
                for nome in nomi {
                    if let i = artisti.firstIndex(where: { $0.nome == nome }) { artisti[i].brani += 1 } else { artisti.append(.init(nome: nome, brani: 1)) }
                }
                brano = nil
            } else {
                let coda = (vicine[posto] ?? []).compactMap { brani.dropFirst($0).first }
                for b in coda {
                    let nome = b.artists.first?.name ?? ""
                    if let i = artisti.firstIndex(where: { $0.nome == nome }) { artisti[i].brani += 1 } else { artisti.append(.init(nome: nome, brani: 1)) }
                }
                brano = coda.first
            }
            return StanzaPubblica(codice: codici[posto], titolo: riga.0, riga: riga.1, ospite: ospite, ascoltano: riga.2,
                                  brano: brano?.title ?? (posto == 0 ? "Peace Piece" : posto == 4 ? "Naima" : "Spiegel im Spiegel"),
                                  artista: brano?.artists.first?.name ?? artisti.first?.nome,
                                  // le lontane senza copertina (il mondo di prova non ha dischi jazz): si vede il riempimento
                                  copertina: brano?.artwork,
                                  artisti: artisti.sorted { $0.brani > $1.brani })
        }
        let date = quante == "una" ? [stanze[5]] : stanze
        ultimeStanze = date
        return date
    }

    func entra(codice scritto: String) async throws {
        let codice = scritto.uppercased().filter { !$0.isWhitespace }
        guard codice.count == 6 else { throw Avviso("The code has six characters.") }
        try await Task.sleep(for: .milliseconds(250))
        guard codice.allSatisfy({ Self.alfabeto.contains($0) }), Set(codice).count > 1 else {
            throw Avviso("Can't find a jam with this code.")
        }
        // solo nelle prove: `PROVA_STANZA_CHIUSA=<codice>` risponde come il server per una stanza che non c'è più (404),
        // `PROVA_STANZA_RETE=<codice>` come quando il server non si raggiunge
        if Prova.valore("PROVA_STANZA_CHIUSA") == codice { throw StanzaChiusa() }
        if Prova.valore("PROVA_STANZA_RETE") == codice { throw Avviso("Can't reach the server.") }
        await riempi(mia: false, codice: codice)
    }

    func esci() async { stato = nil }

    func aggiungi(_ brani: [Track]) async throws {
        guard var jam = stato else { return }
        guard jam.sonoIlPadrone || jam.ospitiAggiungono else { throw Avviso("In this jam, only the host picks the songs.") }
        jam.coda += brani.map { VoceRaccolta(id: UUID().uuidString, brano: $0, aggiuntoDa: mondo.io, aggiuntoIl: Date()) }
        if jam.corrente == nil { jam.corrente = jam.coda.first?.brano }
        stato = jam
    }

    func togli(voce: String) async throws { stato?.coda.removeAll { $0.id == voce } }

    func imposta(ospitiAggiungono: Bool, ospitiControllano: Bool) async throws {
        guard stato?.sonoIlPadrone == true else { return }
        stato?.ospitiAggiungono = ospitiAggiungono
        stato?.ospitiControllano = ospitiControllano
    }

    func invita(_ persone: [String]) async throws {
        guard stato != nil else { throw Avviso("Start a jam first.") }
        stato?.invitati.formUnion(persone)
        // nel mondo di prova chi è invitato arriva dopo un attimo
        Task {
            try? await Task.sleep(for: .seconds(2))
            for id in persone {
                guard let persona = mondo.persona(id), let jam = stato, !jam.persone.contains(where: { $0.id == id }) else { continue }
                stato?.persone.append(persona)
            }
        }
    }

    func ascolta(con persona: Persona, brano: Track, posizione: Double) async throws {
        if let attuale = stato, !attuale.sonoIlPadrone, !attuale.ospitiControllano {
            throw Avviso("You're in someone else's jam. Leave it first to listen with \(persona.nome).")
        }
        if stato == nil { try await apri() }
        guard var jam = stato else { return }
        // il brano passa in testa alla coda e parte; lei è solo invitata, e arriva dopo un attimo
        jam.coda.insert(VoceRaccolta(id: UUID().uuidString, brano: brano, aggiuntoDa: mondo.io, aggiuntoIl: Date()), at: 0)
        jam.corrente = brano
        stato = jam
        try await invita([persona.id])
    }

    /// Una jam già avviata, con gente e coda: mia o di un'amica.
    private func riempi(mia: Bool, codice: String = "K7RM2X") async {
        let brani = await mondo.materiale().brani
        // ognuno con l'anello del suo profilo, come lo manda il server: io founder (Shadow e alloro), giuli i gioielli
        // senza linea, tommi membro (Gold), sara e leo niente, marta l'alloro con la linea. `PROVA_JAM_GENTE=<n>` ne
        // mette meno (o di più: oltre sei la fila mostra «+N»)
        let quanti = Int(Prova.valore("PROVA_JAM_GENTE") ?? "") ?? 5
        var ospiti: [Persona] = []
        for persona in mondo.amici.prefix(max(1, quanti)).compactMap(mondo.persona) { ospiti.append(await mondo.conAnello(persona)) }
        guard let amica = ospiti.first else { return }
        // il mio profilo prima: `io` prende da lì foto, colore e anello (se no, appena avviati, sarebbe un'iniziale)
        _ = await mondo.mioProfilo()
        let io = mondo.io
        let gente = mia ? [io] + ospiti : [amica, io] + ospiti.dropFirst()
        var coda = brani.dropFirst(5).prefix(5).enumerated().map { posto, brano in
            VoceRaccolta(id: "jam\(posto)", brano: brano, aggiuntoDa: gente[posto % gente.count], aggiuntoIl: Date())
        }
        // `PROVA_JAM_AUTOPLAY=1`: la coda è finita e la stanza continua coi consigliati (due brani a mano, tre dell'Autoplay)
        if Prova.valore("PROVA_JAM_AUTOPLAY") != nil {
            coda = Array(coda.prefix(2)) + brani.dropFirst(12).prefix(3).enumerated().map { posto, brano in
                VoceRaccolta(id: "auto\(posto)", brano: brano, aggiuntoDa: nil, aggiuntoIl: Date(), automatico: true)
            }
        }
        var nuova = StatoJam(codice: codice, padrone: mia ? io : amica, persone: gente, coda: coda, corrente: coda.first?.brano,
                             ospitiAggiungono: true, ospitiControllano: false, sonoIlPadrone: mia)
        // `PROVA_JAM=titolo`: la mia stanza col titolo e pubblica; entrando da «Rooms for you» la stanza ha il suo
        if mia, Prova.valore("PROVA_JAM") == "titolo" {
            nuova.annuncio = AnnuncioStanza(titolo: "Late night synths", riga: "Slow and shiny, for after midnight", pubblica: true)
        } else if let pubblica = ultimeStanze.first(where: { $0.codice == codice }) {
            nuova.annuncio = AnnuncioStanza(titolo: pubblica.titolo, riga: pubblica.riga, pubblica: true)
            nuova.padrone = pubblica.ospite
            nuova.persone[0] = pubblica.ospite
        }
        stato = nuova
    }

    /// Le ultime stanze pubbliche date alla Home: entrando in una, la stanza ha il suo titolo e il suo ospite.
    @ObservationIgnored private var ultimeStanze: [StanzaPubblica] = []
}

// MARK: - Impostazioni e importazione

@MainActor final class ProvaImpostazioni: ServizioImpostazioni {
    private var voci: [VoceSorgente] = [
        VoceSorgente(id: "local", nome: "Files on this Mac", spiegazione: "The music already on your computer.", accesa: true),
        VoceSorgente(id: "subsonic", nome: "Personal server", spiegazione: "Your own OpenSubsonic-compatible server, like Navidrome.",
                     accesa: false, chiedeAccesso: true),
        VoceSorgente(id: "audius", nome: "Audius", spiegazione: "An open catalog of independent artists.", accesa: true),
        VoceSorgente(id: "archive", nome: "Internet Archive", spiegazione: "Recorded concerts and public domain records.", accesa: true),
        VoceSorgente(id: "web", nome: "Web player", spiegazione: "The official YouTube Music web player, controlled by the app.",
                     accesa: true, chiedeAccesso: true, accessoFatto: false, bloccaPubblicita: true),
        VoceSorgente(id: "preview", nome: "Previews", spiegazione: "Thirty seconds from the catalog, when nothing else has the song.", accesa: true),
    ]
    private var incerti: [EsitoImportazione.Incerto] = []

    func sorgenti() async -> [VoceSorgente] { voci }

    func imposta(sorgente id: String, accesa: Bool) async { cambia(id) { $0.accesa = accesa } }

    func ordina(sorgenti ids: [String]) async {
        voci.sort { (ids.firstIndex(of: $0.id) ?? .max) < (ids.firstIndex(of: $1.id) ?? .max) }
    }

    func imposta(sorgente id: String, bloccaPubblicita: Bool) async { cambia(id) { if $0.bloccaPubblicita != nil { $0.bloccaPubblicita = bloccaPubblicita } } }

    func imposta(sorgente id: String, accessoFatto: Bool) async { cambia(id) { $0.accessoFatto = accessoFatto } }

    private func cambia(_ id: String, _ modifica: (inout VoceSorgente) -> Void) {
        guard let posto = voci.firstIndex(where: { $0.id == id }) else { return }
        modifica(&voci[posto])
    }

    func importa(file: [URL], link: String?, avanzamento: @escaping @MainActor (Double, String) -> Void) async throws -> EsitoImportazione {
        let indirizzo = (link ?? "").trimmingCharacters(in: .whitespaces)
        guard !file.isEmpty || !indirizzo.isEmpty else { throw Avviso("Choose a file or paste a link.") }
        if file.isEmpty, URL(string: indirizzo)?.scheme != "https" { throw Avviso("The link must start with https://") }
        let brani = await MondoProva.comune.materiale().brani
        avanzamento(0, file.isEmpty ? "Opening the playlist page" : "Reading the files")
        try await Task.sleep(for: .milliseconds(500))
        let passi = 22
        for passo in 1...passi {
            try Task.checkCancellation()
            let brano = brani[passo % max(1, brani.count)]
            avanzamento(Double(passo) / Double(passi), "\(brano.title), \(brano.artistLine)")
            try await Task.sleep(for: .milliseconds(110))
        }
        let liste: [EsitoImportazione.Lista] = file.isEmpty
            ? [.init(id: "link", nome: "Playlist from the link", trovati: 46, incerti: 2, mancanti: 1)]
            : [.init(id: "preferiti", nome: "Liked songs", trovati: 412, incerti: 2, mancanti: 6),
               .init(id: "notti", nome: "notti in tangenziale", trovati: 58, incerti: 1, mancanti: 0),
               .init(id: "corsa", nome: "da corsa", trovati: 33, incerti: 0, mancanti: 2)]
        func candidati(_ da: Int) -> [Track] { Array(brani.dropFirst(da).prefix(3)) }
        incerti = [
            .init(id: "i1", lista: liste[0].nome, cercato: "Luce bassa (versione 2019), Orchestra di prova", candidati: candidati(3)),
            .init(id: "i2", lista: liste[0].nome, cercato: "Tangenziale est, dal vivo", candidati: candidati(8)),
        ] + (liste.count > 1 ? [.init(id: "i3", lista: liste[1].nome, cercato: "Nastro due, lato B", candidati: candidati(12))] : [])
        return EsitoImportazione(liste: liste, avvisi: [], incerti: incerti)
    }

    func risolvi(incerto id: String, con brano: Track?) async { incerti.removeAll { $0.id == id } }

    /// L'ultima anteprima finta: da file un archivio intero, da link una playlist sola.
    private var anteprima: AnteprimaImportazione?

    func anteprimaImportazione(file: [URL], link: String?) async throws -> AnteprimaImportazione {
        let indirizzo = (link ?? "").trimmingCharacters(in: .whitespaces)
        guard !file.isEmpty || !indirizzo.isEmpty || !collegati.isEmpty else { throw Avviso("Connect an account, choose a file or paste a link.") }
        if file.isEmpty, !indirizzo.isEmpty, URL(string: indirizzo)?.scheme != "https" { throw Avviso("The link must start with https://") }
        let figure = await MondoProva.comune.materiale().brani.compactMap(\.artwork)
        func figura(_ posto: Int) -> URL? { figure.isEmpty ? nil : figure[posto % figure.count] }
        try await Task.sleep(for: .milliseconds(300))
        var voci: [AnteprimaImportazione.Voce]
        // `PROVA_IMPORTA_TUTTO=1`: anche dal link finto arriva l'archivio intero, per provare l'elenco lungo
        if file.isEmpty, collegati.isEmpty, Prova.valore("PROVA_IMPORTA_TUTTO") == nil {
            voci = [.init(id: "link", tipo: .playlist, nome: "Playlist from the link", quanti: 49, copertina: figura(2))]
        } else {
            voci = [.init(id: "preferiti", tipo: .preferiti, nome: "Liked songs", quanti: 420),
                    .init(id: "notti", tipo: .playlist, nome: "notti in tangenziale", quanti: 59, copertina: figura(1)),
                    .init(id: "corsa", tipo: .playlist, nome: "da corsa", quanti: 35, copertina: figura(4)),
                    .init(id: "domenica", tipo: .playlist, nome: "domenica mattina", quanti: 22, copertina: figura(6)),
                    .init(id: "cucina", tipo: .playlist, nome: "Kitchen radio", quanti: 41),
                    .init(id: "studio", tipo: .playlist, nome: "focus, no words", quanti: 118, copertina: figura(9)),
                    .init(id: "estate", tipo: .playlist, nome: "summer 2019", quanti: 64, copertina: figura(11)),
                    .init(id: "daily", tipo: .playlist, nome: "Daily Mix 1", quanti: 50, copertina: figura(13)),
                    .init(id: "album", tipo: .album, nome: "Saved albums", quanti: 24),
                    .init(id: "artisti", tipo: .artisti, nome: "Followed artists", quanti: 31)]
        }
        if youtubeCollegato || Prova.valore("PROVA_IMPORTA_TUTTO") != nil {
            voci += [.init(id: "yt-piaciuti", tipo: .preferiti, nome: "Liked music", quanti: 318),
                     .init(id: "yt-viaggio", tipo: .playlist, nome: "in treno", quanti: 27, copertina: figura(15)),
                     .init(id: "yt-live", tipo: .playlist, nome: "live sessions", quanti: 12, copertina: figura(17))]
        }
        if collegati.contains(.apple) || Prova.valore("PROVA_IMPORTA_TUTTO") != nil {
            voci += [.init(id: "am-preferiti", tipo: .playlist, nome: "Favorite Songs", quanti: 96, copertina: figura(19)),
                     .init(id: "am-auto", tipo: .playlist, nome: "road trip", quanti: 44, copertina: figura(21))]
        }
        let letta = AnteprimaImportazione(voci: voci)
        anteprima = letta
        return letta
    }

    func importa(scelte: Set<String>, avanzamento: @escaping @MainActor (Double, String) -> Void) async throws -> EsitoImportazione {
        guard let anteprima else { throw Avviso("Read your files again, then choose what to import.") }
        let scelte = anteprima.sceglibili.filter { scelte.contains($0.id) }
        guard !scelte.isEmpty else { throw Avviso("Choose at least one list to import.") }
        let brani = await MondoProva.comune.materiale().brani
        let passi = 22
        for passo in 1...passi {
            try Task.checkCancellation()
            let brano = brani[passo % max(1, brani.count)]
            avanzamento(Double(passo) / Double(passi), "\(brano.title), \(brano.artistLine)")
            try await Task.sleep(for: .milliseconds(110))
        }
        // circa un brano su cento resta incerto e qualcuno manca: come un'importazione vera
        let liste = scelte.map { voce -> EsitoImportazione.Lista in
            let brani = voce.tipo == .playlist || voce.tipo == .preferiti
            let incerti = brani ? (voce.quanti >= 100 ? 2 : voce.quanti >= 40 ? 1 : 0) : 0
            let mancanti = voce.quanti / 30
            return .init(id: voce.id, nome: voce.nome, trovati: voce.quanti - incerti - mancanti, incerti: incerti, mancanti: mancanti, diBrani: brani)
        }
        func candidati(_ da: Int) -> [Track] { Array(brani.dropFirst(da).prefix(3)) }
        var nuovi: [EsitoImportazione.Incerto] = []
        for lista in liste {
            for numero in 0..<lista.incerti {
                nuovi.append(.init(id: "\(lista.id).\(numero)", lista: lista.nome,
                                   cercato: numero == 0 ? "Luce bassa (versione 2019), Orchestra di prova" : "Tangenziale est, dal vivo",
                                   candidati: candidati(3 + nuovi.count * 4)))
            }
        }
        incerti = nuovi
        return EsitoImportazione(liste: liste, avvisi: [], incerti: nuovi)
    }

    private var collegati: Set<ServizioMusica> = []
    private var youtubeCollegato: Bool { collegati.contains(.youtube) }

    func collega(musica: ServizioMusica) async throws {
        try await Task.sleep(for: .milliseconds(600))
        collegati.insert(musica)
    }

    func scollega(musica: ServizioMusica) async { collegati.remove(musica) }

    func collegato(_ musica: ServizioMusica) -> Bool { collegati.contains(musica) }
}
