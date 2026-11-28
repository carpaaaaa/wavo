import Foundation
import PlayerCore
import PlayerModels

/// Cosa si è ascoltato su questo Mac, per consigliare meglio e per non rimettere le stesse canzoni.
///
/// Resta sul Mac: un file nella cartella dell'app, uno per account, e niente va al server (nessuna richiesta in più,
/// niente da dire nell'informativa). Negli scatti fuori schermo e nelle prove sta solo in memoria: non scrive mai i
/// gusti di chi le fa girare.
@MainActor @Observable
final class Cronologia {
    struct Voce: Codable, Hashable, Identifiable {
        var brano: Track
        var quando: Date
        var id: String { "\(brano.key)@\(quando.timeIntervalSince1970)" }
    }

    /// Quante volte si è ascoltata una canzone, per sempre (le voci della cronologia sono solo le ultime).
    struct Conteggio: Codable, Hashable {
        var brano: Track
        var volte: Int
        var ultimo: Date
    }

    /// Dal più recente al più vecchio.
    private(set) var voci: [Voce] = []
    /// Per canzone (`SongIdentity`).
    private(set) var conteggi: [String: Conteggio] = [:]
    /// Cresce a ogni brano registrato: la Home sa quando rileggere i gusti.
    private(set) var versione = 0
    /// I generi degli album già incontrati, per identificativo dell'album: si chiedono una volta sola.
    private(set) var generi: [String: [Genre]] = [:]

    /// Chi trova i generi di un album (lo imposta l'app).
    @ObservationIgnored var trovaGeneri: (@MainActor (String) async -> [Genre])?

    static let massimo = 600
    /// Quante canzoni diverse si contano: oltre, si lasciano andare quelle ascoltate una volta sola da più tempo.
    static let massimoConteggi = 2000
    /// Quanti brani recenti contano per «non rimettere quello che hai appena sentito», anche a un altro avvio.
    static let memoria = 150

    @ObservationIgnored private var cartella: URL?
    /// Di chi è la cronologia in memoria; nulla finché non si sa (nessun file letto).
    @ObservationIgnored private var chiave: String?
    @ObservationIgnored private var salvataggio: Task<Void, Never>?
    @ObservationIgnored private var chiestiGeneri: Set<String> = []

    /// `cartella` nulla: solo in memoria.
    init(cartella: URL?) {
        self.cartella = cartella
        generi = leggi([String: [Genre]].self, "Generi.json") ?? [:]
    }

    /// Cambia chi ascolta: si legge la cronologia di quell'account (o quella «locale», senza account).
    func usa(account id: String?) {
        // la cronologia di prova (`riempi`) non si sostituisce con quella di un file: resta com'è
        guard chiave != "prova" else { return }
        let nuova = id.map { "account-" + $0.filter { $0.isLetter || $0.isNumber || $0 == "-" } } ?? "locale"
        guard nuova != chiave else { return }
        // quello che aspettava di essere scritto va nel file di chi c'era, non in quello di chi arriva
        scriviSubito()
        chiave = nuova
        voci = (leggi([Voce].self, "Cronologia-\(chiave).json") ?? []).sorted { $0.quando > $1.quando }
        conteggi = leggi([String: Conteggio].self, "Conteggi-\(chiave).json") ?? [:]
        versione += 1
    }

    /// Un brano è partito.
    func registra(_ brano: Track, quando: Date = Date()) {
        // prima di sapere di chi è, la cronologia è quella «locale»
        if chiave == nil { usa(account: nil) }
        // lo stesso brano due volte di fila (la jam che riallinea, la ripetizione) è un ascolto solo
        if let ultima = voci.first, ultima.brano.key == brano.key, quando.timeIntervalSince(ultima.quando) < 60 { return }
        voci.insert(Voce(brano: brano, quando: quando), at: 0)
        if voci.count > Self.massimo { voci.removeLast(voci.count - Self.massimo) }
        let identita = SongIdentity.key(brano)
        var conto = conteggi[identita] ?? Conteggio(brano: brano, volte: 0, ultimo: quando)
        conto.brano = brano
        conto.volte += 1
        conto.ultimo = quando
        conteggi[identita] = conto
        if conteggi.count > Self.massimoConteggi {
            let via = conteggi.sorted { ($0.value.volte, $0.value.ultimo) < ($1.value.volte, $1.value.ultimo) }
                .prefix(conteggi.count - Self.massimoConteggi + 100).map(\.key)
            for chiave in via { conteggi[chiave] = nil }
        }
        versione += 1
        salva()
        cercaGeneri(di: brano)
    }

    /// Le ultime canzoni ascoltate, ognuna una volta sola, la più recente per prima.
    func ultime(_ quante: Int) -> [Track] {
        var viste: Set<String> = []
        var fuori: [Track] = []
        for voce in voci where viste.insert(SongIdentity.key(voce.brano)).inserted {
            fuori.append(voce.brano)
            if fuori.count == quante { break }
        }
        return fuori
    }

    /// Le canzoni ascoltate più volte, da sempre: la più ascoltata per prima. Una sola volta non basta a metterla qui.
    func piuAscoltate(_ quante: Int, almeno: Int = 2) -> [Track] {
        conteggi.values
            .filter { $0.volte >= almeno }
            .sorted { $0.volte != $1.volte ? $0.volte > $1.volte : $0.ultimo > $1.ultimo }
            .prefix(quante)
            .map(\.brano)
    }

    /// Le canzoni sentite da poco (chiavi di `SongIdentity`): la radio non le rimette neanche dopo un riavvio.
    func recenti() -> Set<String> {
        Set(voci.prefix(Self.memoria).map { SongIdentity.key($0.brano) })
    }

    /// Gli ascolti nella forma che serve ai gusti.
    var ascolti: [Taste.Play] { voci.map { Taste.Play(track: $0.brano, at: $0.quando) } }

    /// I generi più ascoltati, dai brani recenti e dai generi dei loro album.
    func generiPrincipali(limit: Int = 4, adesso: Date = Date()) -> [Genre] {
        let pesi: [(weight: Double, genres: [Genre])] = voci.prefix(300).compactMap { voce in
            guard let album = voce.brano.album?.id, let trovati = generi[album] else { return nil }
            let giorni = max(0, adesso.timeIntervalSince(voce.quando)) / 86_400
            return (pow(0.5, giorni / Taste.halfLifeDays), trovati)
        }
        return Taste.topGenres(pesi, limit: limit)
    }

    /// Gli album dei brani recenti, uno per album, dal più recente.
    func albumRecenti(limit: Int) -> [Album] {
        var visti: Set<String> = []
        var fuori: [Album] = []
        for voce in voci {
            guard let riferimento = voce.brano.album, let id = riferimento.id, visti.insert(id).inserted else { continue }
            fuori.append(Album(id: id, title: riferimento.title, artists: voce.brano.artists, artwork: voce.brano.artwork))
            if fuori.count == limit { break }
        }
        return fuori
    }

    /// Per le prove e le catture: riempie la cronologia di brani dati, il primo il più recente.
    func riempi(con brani: [Track], generi nuovi: [String: [Genre]] = [:], ripetuti: [Track] = []) {
        // i dati di prova non finiscono mai su disco
        cartella = nil
        chiave = "prova"
        let adesso = Date()
        voci = brani.enumerated().map { Voce(brano: $1, quando: adesso.addingTimeInterval(-Double($0) * 3600 * 5)) }
        conteggi = [:]
        // i brani «ripetuti» hanno un conteggio che scende: il primo il più ascoltato
        for (posto, brano) in ripetuti.enumerated() {
            conteggi[SongIdentity.key(brano)] = Conteggio(brano: brano, volte: 40 - posto * 3, ultimo: adesso.addingTimeInterval(-Double(posto) * 86_400))
        }
        for (album, elenco) in nuovi { generi[album] = elenco }
        versione += 1
    }

    // MARK: Generi

    /// Dei brani nuovi si chiede il genere dell'album, una volta, e si ricorda su disco: la Home non chiede mai niente
    /// per disegnarsi.
    private func cercaGeneri(di brano: Track) {
        guard let album = brano.album?.id, generi[album] == nil, chiestiGeneri.insert(album).inserted, let trovaGeneri else { return }
        Task { [weak self] in
            let trovati = await trovaGeneri(album)
            guard let self else { return }
            // un album senza genere si ricorda lo stesso (vuoto): non si richiede a ogni brano
            self.generi[album] = trovati
            self.versione += 1
            self.salvaGeneri()
        }
    }

    /// Gli album senza genere fra quelli dati (per i cuori e gli album salvati, che non passano da `registra`).
    func completaGeneri(per album: [String], massimo: Int = 6) async {
        guard let trovaGeneri else { return }
        var fatti = 0
        for id in album where generi[id] == nil && chiestiGeneri.insert(id).inserted {
            guard fatti < massimo else { break }
            generi[id] = await trovaGeneri(id)
            fatti += 1
        }
        if fatti > 0 { versione += 1; salvaGeneri() }
    }

    // MARK: Disco

    private func percorso(_ nome: String) -> URL? { cartella?.appending(path: nome) }

    private func leggi<T: Decodable>(_ tipo: T.Type, _ nome: String) -> T? {
        guard let percorso = percorso(nome), let dati = try? Data(contentsOf: percorso) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        do { return try decoder.decode(tipo, from: dati) } catch {
            // un file che non si legge non si butta: si mette da parte, e il prossimo salvataggio non lo cancella
            let da_parte = percorso.appendingPathExtension("bak")
            try? FileManager.default.removeItem(at: da_parte)
            try? FileManager.default.moveItem(at: percorso, to: da_parte)
            return nil
        }
    }

    private func scrivi<T: Encodable>(_ valore: T, _ nome: String) {
        guard let percorso = percorso(nome) else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let dati = try? encoder.encode(valore) else { return }
        // fuori dal thread principale: sono poche centinaia di brani, ma non si scrive mai mentre si disegna
        Task.detached(priority: .utility) { try? dati.write(to: percorso, options: .atomic) }
    }

    /// Dopo un attimo dall'ultimo brano: più brani di fila fanno una scrittura sola.
    private func salva() {
        guard cartella != nil else { return }
        salvataggio?.cancel()
        salvataggio = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self else { return }
            self.scriviSubito()
        }
    }

    /// Scrive adesso la cronologia dell'account in uso.
    private func scriviSubito() {
        salvataggio?.cancel()
        salvataggio = nil
        guard cartella != nil, let chiave else { return }
        scrivi(voci, "Cronologia-\(chiave).json")
        scrivi(conteggi, "Conteggi-\(chiave).json")
    }

    private func salvaGeneri() {
        guard cartella != nil else { return }
        scrivi(generi, "Generi.json")
    }
}
