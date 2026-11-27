import Darwin
import Foundation
import PlayerModels

// «Sta ascoltando» su Discord, attraverso il canale locale che Discord apre sul computer: un socket nella cartella
// temporanea, cornici con otto byte d'intestazione e un corpo JSON. Qui sta solo quello che la documentazione dice.

/// Le cornici del canale locale: funzioni pure, che si provano da sole senza Discord.
enum CorniceDiscord {
    static let saluto: UInt32 = 0, messaggio: UInt32 = 1, chiusura: UInt32 = 2, ping: UInt32 = 3, pong: UInt32 = 4

    /// Dove può stare il socket: le cartelle che Discord guarda, nel suo ordine, poi `/tmp`; in ognuna da 0 a 9.
    static func percorsi(ambiente: [String: String]) -> [String] {
        var cartelle: [String] = []
        for chiave in ["XDG_RUNTIME_DIR", "TMPDIR", "TMP", "TEMP"] {
            guard let valore = ambiente[chiave], !valore.isEmpty else { continue }
            let pulita = valore.count > 1 && valore.hasSuffix("/") ? String(valore.dropLast()) : valore
            if !cartelle.contains(pulita) { cartelle.append(pulita) }
        }
        if !cartelle.contains("/tmp") { cartelle.append("/tmp") }
        return cartelle.flatMap { cartella in (0...9).map { "\(cartella)/discord-ipc-\($0)" } }
    }

    /// Una cornice: codice e lunghezza a 32 bit, dal byte meno pesante, poi il corpo. Tutto in un pezzo solo.
    static func cornice(_ codice: UInt32, _ corpo: Data) -> Data {
        var dati = Data(capacity: 8 + corpo.count)
        withUnsafeBytes(of: codice.littleEndian) { dati.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(corpo.count).littleEndian) { dati.append(contentsOf: $0) }
        dati.append(corpo)
        return dati
    }

    /// Stacca la prima cornice intera da quello che è arrivato; `nil` se manca ancora qualcosa.
    static func stacca(da dati: inout Data) -> (codice: UInt32, corpo: Data)? {
        guard dati.count >= 8 else { return nil }
        let byte = [UInt8](dati.prefix(8))
        let codice = UInt32(byte[0]) | UInt32(byte[1]) << 8 | UInt32(byte[2]) << 16 | UInt32(byte[3]) << 24
        let lunga = Int(UInt32(byte[4]) | UInt32(byte[5]) << 8 | UInt32(byte[6]) << 16 | UInt32(byte[7]) << 24)
        guard dati.count >= 8 + lunga else { return nil }
        let corpo = Data(dati.dropFirst(8).prefix(lunga))
        dati = Data(dati.dropFirst(8 + lunga))
        return (codice, corpo)
    }

    /// Il primo messaggio: la versione del protocollo e l'applicazione che si presenta.
    static func corpoSaluto(clientID: String) -> Data {
        json(["v": 1, "client_id": clientID])
    }

    /// Quello che si vede su Discord: tipo «ascolta», titolo, artista, copertina con il nome dell'album, inizio e
    /// fine in millisecondi dal 1970. I testi stanno fra 2 e 128 caratteri.
    static func attivita(titolo: String, artista: String, album: String?, copertina: URL?, inizio: Date, durata: Double) -> [String: Any] {
        let partenza = Int64((inizio.timeIntervalSince1970 * 1000).rounded())
        var tempi: [String: Any] = ["start": partenza]
        if durata > 0 { tempi["end"] = partenza + Int64((durata * 1000).rounded()) }
        var attivita: [String: Any] = ["type": 2, "details": misurato(titolo), "timestamps": tempi]
        if !artista.isEmpty { attivita["state"] = misurato(artista) }
        var immagini: [String: Any] = [:]
        // un'immagine esterna si passa con il suo indirizzo
        if let copertina, copertina.scheme == "https" { immagini["large_image"] = copertina.absoluteString }
        if let album, !album.isEmpty, immagini["large_image"] != nil { immagini["large_text"] = misurato(album) }
        if !immagini.isEmpty { attivita["assets"] = immagini }
        return attivita
    }

    /// Il comando che imposta l'attività. Senza attività la toglie.
    static func corpoComando(pid: Int32, attivita: [String: Any]?, nonce: String) -> Data {
        var argomenti: [String: Any] = ["pid": Int(pid)]
        if let attivita { argomenti["activity"] = attivita }
        return json(["cmd": "SET_ACTIVITY", "args": argomenti, "nonce": nonce])
    }

    /// Fra 2 e 128 caratteri: più corto si allunga con uno spazio, più lungo si taglia.
    static func misurato(_ testo: String) -> String {
        let tagliato = String(testo.prefix(128))
        return tagliato.count < 2 ? tagliato + String(repeating: " ", count: 2 - tagliato.count) : tagliato
    }

    private static func json(_ oggetto: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: oggetto, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }

    #if DEBUG
    /// Controlla le cornici contro gli esempi della documentazione. Torna quello che non torna (vuoto se va tutto bene).
    static func provaDiSe() -> [String] {
        var sbagli: [String] = []
        func controlla(_ vero: Bool, _ cosa: String) { if !vero { sbagli.append(cosa) } }

        // l'esempio della documentazione: codice 0, poi la lunghezza, poi il corpo
        let corpo = corpoSaluto(clientID: "123456789012345678")
        controlla(String(data: corpo, encoding: .utf8) == #"{"client_id":"123456789012345678","v":1}"#, "corpo del saluto")
        let prima = cornice(saluto, corpo)
        controlla([UInt8](prima.prefix(8)) == [0, 0, 0, 0, UInt8(corpo.count), 0, 0, 0], "intestazione del saluto")
        controlla(prima.count == 8 + corpo.count, "lunghezza della cornice")
        controlla([UInt8](cornice(messaggio, Data(count: 300)).prefix(8)) == [1, 0, 0, 0, 0x2C, 0x01, 0, 0], "lunghezza su due byte")

        // due cornici attaccate e una a metà: si staccano una alla volta
        var arrivati = cornice(ping, Data("a".utf8)) + cornice(messaggio, Data("{}".utf8)) + cornice(chiusura, Data("xyz".utf8)).prefix(9)
        let uno = stacca(da: &arrivati), due = stacca(da: &arrivati), tre = stacca(da: &arrivati)
        controlla(uno?.codice == ping && uno?.corpo == Data("a".utf8), "prima cornice")
        controlla(due?.codice == messaggio && due?.corpo == Data("{}".utf8), "seconda cornice")
        controlla(tre == nil && arrivati.count == 9, "cornice a metà")

        let cartelle = percorsi(ambiente: ["TMPDIR": "/var/folders/x/T/", "TEMP": "/altro"])
        controlla(cartelle.first == "/var/folders/x/T/discord-ipc-0" && cartelle.count == 30 && cartelle.last == "/tmp/discord-ipc-9", "percorsi")
        controlla(percorsi(ambiente: ["XDG_RUNTIME_DIR": "/run/user/1", "TMPDIR": "/t"]).first == "/run/user/1/discord-ipc-0", "ordine delle cartelle")

        let inizio = Date(timeIntervalSince1970: 1_700_000_000)
        let mostrata = attivita(titolo: "Luce bassa", artista: "X", album: "Stanze", copertina: URL(string: "https://example.com/c.jpg"),
                                inizio: inizio, durata: 200)
        let comando = corpoComando(pid: 42, attivita: mostrata, nonce: "n1")
        let atteso = #"{"args":{"activity":{"assets":{"large_image":"https://example.com/c.jpg","large_text":"Stanze"},"#
            + #""details":"Luce bassa","state":"X ","timestamps":{"end":1700000200000,"start":1700000000000},"type":2},"pid":42},"#
            + #""cmd":"SET_ACTIVITY","nonce":"n1"}"#
        controlla(String(data: comando, encoding: .utf8) == atteso, "comando con attività")
        controlla(String(data: corpoComando(pid: 42, attivita: nil, nonce: "n2"), encoding: .utf8)
                  == #"{"args":{"pid":42},"cmd":"SET_ACTIVITY","nonce":"n2"}"#, "comando che toglie l'attività")
        controlla(misurato(String(repeating: "a", count: 200)).count == 128, "testo lungo")
        return sbagli
    }
    #endif
}

/// Il filo con Discord. Vive tutto sulla sua coda, mai sul filo principale: aprire, scrivere e leggere possono aspettare.
private final class FiloDiscord: @unchecked Sendable {
    enum Saluto { case pronto, rifiutato, muto }

    private var presa: Int32 = -1
    private var arrivati = Data()

    var collegato: Bool { presa >= 0 }

    /// Prova i socket uno alla volta e si presenta al primo che risponde.
    func collega(clientID: String, percorsi: [String]) -> Saluto {
        chiudi()
        var esito = Saluto.muto
        for percorso in percorsi {
            guard let aperta = Self.apri(percorso) else { continue }
            presa = aperta
            arrivati = Data()
            guard scrivi(CorniceDiscord.cornice(CorniceDiscord.saluto, CorniceDiscord.corpoSaluto(clientID: clientID))),
                  let risposta = leggi(aspettando: true) else { chiudi(); continue }
            if risposta.codice == CorniceDiscord.messaggio,
               let oggetto = try? JSONSerialization.jsonObject(with: risposta.corpo) as? [String: Any], oggetto["evt"] as? String == "READY" {
                return .pronto
            }
            // una chiusura al saluto vuol dire che l'applicazione non è riconosciuta
            if risposta.codice == CorniceDiscord.chiusura { esito = .rifiutato }
            chiudi()
        }
        return esito
    }

    /// Manda un comando e sbriga quello che Discord ha da dire. Falso se il filo è caduto.
    func manda(_ corpo: Data) -> Bool {
        guard collegato, scrivi(CorniceDiscord.cornice(CorniceDiscord.messaggio, corpo)) else { chiudi(); return false }
        return ascolta()
    }

    /// Legge senza aspettare quello che è arrivato: risponde ai ping, si accorge se Discord ha chiuso.
    func ascolta() -> Bool {
        guard collegato else { return false }
        while let cornice = leggi(aspettando: false) {
            switch cornice.codice {
            case CorniceDiscord.ping: _ = scrivi(CorniceDiscord.cornice(CorniceDiscord.pong, cornice.corpo))
            case CorniceDiscord.chiusura: chiudi()
            default: break
            }
            if !collegato { return false }
        }
        return collegato
    }

    func chiudi() {
        if presa >= 0 { close(presa) }
        presa = -1
        arrivati = Data()
    }

    private func scrivi(_ dati: Data) -> Bool {
        guard presa >= 0 else { return false }
        return dati.withUnsafeBytes { memoria -> Bool in
            var fatti = 0
            while fatti < memoria.count {
                let scritti = send(presa, memoria.baseAddress!.advanced(by: fatti), memoria.count - fatti, 0)
                if scritti <= 0 { return false }
                fatti += scritti
            }
            return true
        }
    }

    /// Una cornice intera. Aspettando, al massimo il tempo impostato sul socket; senza aspettare, solo se c'è già.
    private func leggi(aspettando: Bool) -> (codice: UInt32, corpo: Data)? {
        let capienza = 4096
        var pezzo = [UInt8](repeating: 0, count: capienza)
        while presa >= 0 {
            if let cornice = CorniceDiscord.stacca(da: &arrivati) { return cornice }
            let letti = recv(presa, &pezzo, capienza, aspettando ? 0 : MSG_DONTWAIT)
            if letti > 0 {
                arrivati.append(contentsOf: pezzo[0..<letti])
            } else if letti == 0 {
                // Discord ha chiuso
                chiudi()
            } else {
                // niente da leggere adesso (o tempo scaduto): il filo resta su, salvo errori veri
                if errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR { chiudi() }
                return nil
            }
        }
        return nil
    }

    private static func apri(_ percorso: String) -> Int32? {
        let presa = socket(AF_UNIX, SOCK_STREAM, 0)
        guard presa >= 0 else { return nil }
        var indirizzo = sockaddr_un()
        indirizzo.sun_family = sa_family_t(AF_UNIX)
        let byte = Array(percorso.utf8)
        guard byte.count < MemoryLayout.size(ofValue: indirizzo.sun_path) else { close(presa); return nil }
        withUnsafeMutableBytes(of: &indirizzo.sun_path) { $0.copyBytes(from: byte) }
        let lunghezza = socklen_t(MemoryLayout<sockaddr_un>.size)
        let esito = withUnsafePointer(to: &indirizzo) { puntatore in
            puntatore.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(presa, $0, lunghezza) }
        }
        guard esito == 0 else { close(presa); return nil }
        // scrivere su un filo caduto deve dare errore, non chiudere l'app; leggere non aspetta più di due secondi
        var uno: Int32 = 1
        setsockopt(presa, SOL_SOCKET, SO_NOSIGPIPE, &uno, socklen_t(MemoryLayout<Int32>.size))
        var tempo = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(presa, SOL_SOCKET, SO_RCVTIMEO, &tempo, socklen_t(MemoryLayout<timeval>.size))
        return presa
    }
}

/// Mostra su Discord quello che suona. Si accende dalle Impostazioni; il lettore le dice cosa c'è in ascolto con
/// `aggiorna`. Se Discord non è aperto riprova da sola, sempre più di rado.
@MainActor @Observable
final class PresenzaDiscord {
    enum Stato: Hashable {
        case spenta
        /// Manca l'applicazione Discord dell'app: non c'è niente da collegare.
        case nonConfigurata
        case discordChiuso
        case collegata
    }

    static let comune = PresenzaDiscord()

    private(set) var stato: Stato = .spenta
    var attiva: Bool {
        didSet {
            guard attiva != oldValue else { return }
            if ricorda { UserDefaults.standard.set(attiva, forKey: "discordPresenza") }
            if attiva { avvia() } else { ferma() }
        }
    }

    /// Quello che va mostrato: l'inizio serve a capire quando ci si è spostati nel brano.
    private struct Mostra: Equatable {
        var chiave: String
        var titolo: String
        var artista: String
        var album: String?
        var copertina: URL?
        var inizio: Date
        var durata: Double
    }

    @ObservationIgnored private let filo = FiloDiscord()
    @ObservationIgnored private let coda = DispatchQueue(label: "presenza-discord", qos: .utility)
    @ObservationIgnored private var clientID = Marchio.discordClientID
    @ObservationIgnored private var voluta: Mostra?
    @ObservationIgnored private var mandata: Mostra?
    @ObservationIgnored private var haMandato = false
    @ObservationIgnored private var ultimoInvio = Date.distantPast
    @ObservationIgnored private var giro: Task<Void, Never>?
    @ObservationIgnored private var rimandato: Task<Void, Never>?
    /// Fra un aggiornamento e l'altro: Discord ne accetta cinque ogni venti secondi.
    @ObservationIgnored private var respiro = 4.0
    /// Falso solo nelle prove: la scelta non va scritta fra le preferenze.
    @ObservationIgnored private var ricorda = true

    private init() {
        attiva = UserDefaults.standard.bool(forKey: "discordPresenza")
        // senza applicazione Discord non c'è niente da collegare: lo si dice subito, acceso o spento che sia
        if clientID.isEmpty { stato = .nonConfigurata }
        #if DEBUG
        let sbagli = CorniceDiscord.provaDiSe()
        assert(sbagli.isEmpty, "Cornici di Discord sbagliate: \(sbagli)")
        // per provare il filo contro un Discord finto: un'applicazione di prova e un brano mandato subito
        if let prova = Prova.valore("PROVA_DISCORD_ID"), !prova.isEmpty {
            FileHandle.standardError.write(Data("PresenzaDiscord: cornici a posto, \(sbagli.count) sbagli\n".utf8))
            clientID = prova
            respiro = 0.5
            ricorda = false
            stato = .spenta
            attiva = true
            avvia()
            Task {
                let brano = Track(key: "prova:1", title: "Brano di prova", artists: [ArtistRef(name: "Orchestra di prova")],
                                  album: AlbumRef(title: "Prove"), durationMs: 200_000, artwork: URL(string: "https://example.com/copertina.jpg"))
                aggiorna(brano: brano, posizione: 12, durata: 200, suona: true)
                try? await Task.sleep(for: .seconds(1.5))
                aggiorna(brano: brano, posizione: 13.5, durata: 200, suona: false)
            }
            return
        }
        #endif
        if attiva { avvia() }
    }

    /// Il lettore dice cosa suona. In pausa, o senza brano, su Discord non resta niente.
    func aggiorna(brano: Track?, posizione: Double, durata: Double, suona: Bool) {
        var nuova: Mostra?
        if let brano, suona {
            nuova = Mostra(chiave: brano.key, titolo: brano.title, artista: brano.artistLine, album: brano.album?.title,
                           copertina: brano.artwork, inizio: Date().addingTimeInterval(-max(0, posizione)), durata: durata)
            // lo stesso brano che va avanti da solo non è una novità: lo è solo uno spostamento
            if let voluta, voluta.chiave == brano.key, abs(voluta.inizio.timeIntervalSince(nuova!.inizio)) < 2, voluta.durata == durata { return }
        }
        guard nuova != voluta else { return }
        voluta = nuova
        if stato == .collegata { Task { await allinea() } }
    }

    // MARK: Il giro

    /// Com'è andato un giro sulla coda: se il filo c'è, e se è appena stato aperto.
    private struct Giro: Sendable {
        var saluto: FiloDiscord.Saluto
        var nuovo: Bool
    }

    private func avvia() {
        guard giro == nil else { return }
        guard !clientID.isEmpty else { stato = .nonConfigurata; return }
        stato = .discordChiuso
        let clientID = clientID
        let percorsi = CorniceDiscord.percorsi(ambiente: ProcessInfo.processInfo.environment)
        giro = Task { [weak self] in
            var attesa = 2.0
            while !Task.isCancelled {
                guard let self else { return }
                let esito = await self.suCoda { filo -> Giro in
                    if filo.collegato && filo.ascolta() { return Giro(saluto: .pronto, nuovo: false) }
                    return Giro(saluto: filo.collega(clientID: clientID, percorsi: percorsi), nuovo: true)
                }
                guard !Task.isCancelled else { return }
                switch esito.saluto {
                case .pronto:
                    self.stato = .collegata
                    // su un filo nuovo Discord non sa niente: quello che c'è da mostrare va mandato di nuovo
                    if esito.nuovo {
                        self.haMandato = false
                        self.mandata = nil
                    }
                    attesa = 2
                    await self.allinea()
                    // ogni tanto si torna a sentire se Discord c'è ancora
                    try? await Task.sleep(for: .seconds(10))
                case .rifiutato:
                    self.stato = .nonConfigurata
                    self.giro = nil
                    return
                case .muto:
                    self.stato = .discordChiuso
                    try? await Task.sleep(for: .seconds(attesa))
                    attesa = min(60, attesa * 2)
                }
            }
        }
    }

    private func ferma() {
        giro?.cancel()
        giro = nil
        rimandato?.cancel()
        rimandato = nil
        mandata = nil
        haMandato = false
        stato = clientID.isEmpty ? .nonConfigurata : .spenta
        // si toglie quello che c'era e si chiude
        let comando = CorniceDiscord.corpoComando(pid: ProcessInfo.processInfo.processIdentifier, attivita: nil, nonce: UUID().uuidString)
        coda.async { [filo] in
            if filo.collegato { _ = filo.manda(comando) }
            filo.chiudi()
        }
    }

    /// Porta su Discord quello che va mostrato adesso, se è cambiato. Non più spesso di quanto Discord accetta.
    private func allinea() async {
        guard attiva, stato == .collegata else { return }
        guard !haMandato || voluta != mandata else { return }
        let manca = respiro - Date().timeIntervalSince(ultimoInvio)
        if manca > 0 {
            guard rimandato == nil else { return }
            rimandato = Task { [weak self] in
                try? await Task.sleep(for: .seconds(manca))
                guard !Task.isCancelled, let self else { return }
                self.rimandato = nil
                await self.allinea()
            }
            return
        }
        let daMandare = voluta
        let attivita = daMandare.map {
            CorniceDiscord.attivita(titolo: $0.titolo, artista: $0.artista, album: $0.album, copertina: $0.copertina, inizio: $0.inizio, durata: $0.durata)
        }
        let comando = CorniceDiscord.corpoComando(pid: ProcessInfo.processInfo.processIdentifier, attivita: attivita, nonce: UUID().uuidString)
        ultimoInvio = Date()
        let arrivato = await suCoda { $0.manda(comando) }
        if arrivato {
            mandata = daMandare
            haMandato = true
        } else if attiva {
            // il filo è caduto: il giro riprova a collegarsi
            stato = .discordChiuso
        }
    }

    private func suCoda<Esito: Sendable>(_ lavoro: @escaping @Sendable (FiloDiscord) -> Esito) async -> Esito {
        await withCheckedContinuation { continuazione in
            coda.async { [filo] in continuazione.resume(returning: lavoro(filo)) }
        }
    }
}
