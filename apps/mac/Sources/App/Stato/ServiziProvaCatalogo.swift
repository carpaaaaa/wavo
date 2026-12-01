import Foundation
import PlayerModels

// Catalogo e libreria di prova: brani, dischi e artisti veri presi dal catalogo pubblico, e una libreria tenuta in
// memoria. Servono a disegnare e provare le pagine: restano semplici apposta, si buttano quando arrivano i servizi veri.

// MARK: - Il catalogo pubblico

/// Legge il catalogo pubblico e lo traduce nei tipi dell'app. Lavora fuori dal filo principale e restituisce
/// solo valori che lo possono attraversare.
enum CatalogoPubblico {
    private static let base = "https://api.deezer.com"

    static func brani(_ percorso: String) async -> [Track] { await elenco(percorso).compactMap { brano($0) } }
    static func dischi(_ percorso: String, di chi: Artist? = nil) async -> [Album] { await elenco(percorso).compactMap { disco($0, di: chi) } }
    static func artisti(_ percorso: String) async -> [Artist] { await elenco(percorso).compactMap(artista) }

    /// Una classifica: i brani e, senza doppioni, chi li suona (con la foto).
    static func classifica(_ percorso: String) async -> (brani: [Track], artisti: [Artist]) {
        let righe = await elenco(percorso)
        var visti: Set<String> = []
        let artisti = righe.compactMap { ($0["artist"] as? [String: Any]).flatMap(artista) }.filter { visti.insert($0.id).inserted }
        return (righe.compactMap { brano($0) }, artisti)
    }

    /// Un disco con i suoi brani.
    static func disco(_ id: String) async -> Album? {
        guard let o = await oggetto("/album/\(id)"), var trovato = disco(o) else { return nil }
        let righe = (o["tracks"] as? [String: Any])?["data"] as? [[String: Any]] ?? []
        trovato.tracks = righe.compactMap { brano($0, disco: trovato) }
        return trovato
    }

    static func artista(_ id: String) async -> Artist? {
        guard let o = await oggetto("/artist/\(id)") else { return nil }
        return artista(o)
    }

    /// Il percorso di una ricerca, col testo scritto in modo che un indirizzo lo regga.
    static func ricerca(_ percorso: String, _ testo: String, limite: Int) -> String {
        var ammessi = CharacterSet.urlQueryAllowed
        ammessi.remove(charactersIn: "&=+?#")
        return "\(percorso)?q=\(testo.addingPercentEncoding(withAllowedCharacters: ammessi) ?? "")&limit=\(limite)"
    }

    private static func oggetto(_ percorso: String) async -> [String: Any]? {
        guard let url = URL(string: base + percorso), let (dati, _) = try? await URLSession.shared.data(from: url),
              let json = try? JSONSerialization.jsonObject(with: dati) as? [String: Any], json["error"] == nil else { return nil }
        return json
    }

    private static func elenco(_ percorso: String) async -> [[String: Any]] {
        await oggetto(percorso)?["data"] as? [[String: Any]] ?? []
    }

    private static func indirizzo(_ o: [String: Any]?, _ chiavi: String...) -> URL? {
        chiavi.lazy.compactMap { o?[$0] as? String }.first.flatMap(URL.init(string:))
    }

    /// Un brano. Dentro un disco le righe non ripetono copertina e titolo dell'album: arrivano dal disco.
    private static func brano(_ o: [String: Any], disco: Album? = nil) -> Track? {
        guard let id = o["id"] as? Int, let titolo = o["title"] as? String else { return nil }
        let artista = o["artist"] as? [String: Any]
        let album = o["album"] as? [String: Any]
        let nomeAlbum = album?["title"] as? String ?? disco?.title
        return Track(key: TrackKey.provider("dz", String(id)), title: titolo,
                     artists: [ArtistRef(name: artista?["name"] as? String ?? disco?.artistLine ?? "", id: (artista?["id"] as? Int).map(String.init))],
                     album: nomeAlbum.map { AlbumRef(title: $0, id: (album?["id"] as? Int).map(String.init) ?? disco?.id) },
                     durationMs: (o["duration"] as? Int).map { $0 * 1000 }, isrc: o["isrc"] as? String,
                     artwork: indirizzo(album, "cover_xl", "cover_big") ?? disco?.artwork, explicit: o["explicit_lyrics"] as? Bool,
                     refs: ["deezer": String(id)], preview: indirizzo(o, "preview"))
    }

    /// Un disco. Nell'elenco dei dischi di un artista il nome dell'artista non c'è: lo si passa.
    private static func disco(_ o: [String: Any], di chi: Artist? = nil) -> Album? {
        guard let id = o["id"] as? Int, let titolo = o["title"] as? String else { return nil }
        let artista = o["artist"] as? [String: Any]
        let nome = artista?["name"] as? String ?? chi?.name ?? ""
        return Album(id: String(id), title: titolo, artists: [ArtistRef(name: nome, id: (artista?["id"] as? Int).map(String.init) ?? chi?.id)],
                     artwork: indirizzo(o, "cover_xl", "cover_big"), year: (o["release_date"] as? String).flatMap { Int($0.prefix(4)) },
                     trackCount: o["nb_tracks"] as? Int, kind: o["record_type"] as? String, refs: ["deezer": String(id)])
    }

    private static func artista(_ o: [String: Any]) -> Artist? {
        guard let id = o["id"] as? Int, let nome = o["name"] as? String else { return nil }
        return Artist(id: String(id), name: nome, image: indirizzo(o, "picture_xl", "picture_big"), fans: o["nb_fan"] as? Int,
                      refs: ["deezer": String(id)])
    }
}

// MARK: - Le persone inventate

/// Le stesse persone della Home, più due che non sono ancora amici.
enum PersoneProva {
    static let io = Persona(id: "io", handle: "carpa", nome: "carpa", amicizia: .io)
    static let giulia = Persona(id: "giuli", handle: "giuli", nome: "Giulia", colore: 0xFFB199, amicizia: .amico)
    static let tommi = Persona(id: "tommi.wav", handle: "tommi.wav", nome: "Tommi", colore: 0xB6D7A8, amicizia: .amico)
    static let sara = Persona(id: "sarabanda", handle: "sarabanda", nome: "Sara", colore: 0xA7C7FF, amicizia: .amico)
    static let leo = Persona(id: "leo_nardo", handle: "leo_nardo", nome: "Leo", colore: 0xE8C1FF, amicizia: .richiestaInviata)
    static let bea = Persona(id: "bea.trice", handle: "bea.trice", nome: "Bea", colore: 0xF3D9A4)
    static let dario = Persona(id: "dariolino", handle: "dariolino", nome: "Dario", colore: 0xBFD7EA, amicizia: .richiestaRicevuta)
    static let tutte = [giulia, tommi, sara, leo, bea, dario]

    /// Con la chiocciola si cerca per handle; senza, per come comincia il nome o l'handle.
    static func cerca(_ testo: String) -> [Persona] {
        let cercato = Normalize.fold(testo)
        if testo.hasPrefix("@") {
            return cercato.isEmpty ? tutte : tutte.filter { Normalize.fold($0.handle).contains(cercato) || Normalize.fold($0.nome).hasPrefix(cercato) }
        }
        guard cercato.count >= 2 else { return [] }
        return tutte.filter { Normalize.fold($0.nome).hasPrefix(cercato) || Normalize.fold($0.handle).hasPrefix(cercato) }
    }
}

// MARK: - Catalogo

@MainActor final class ProvaCatalogo: ServizioCatalogo {
    // Le pagine già lette restano in memoria: tornando indietro si ritrovano subito.
    private var album: [String: Raccolta] = [:]
    private var artisti: [String: PaginaArtista] = [:]

    func cerca(_ testo: String) async throws -> RisultatiRicerca {
        let domanda = testo.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !domanda.isEmpty else { return RisultatiRicerca() }
        let persone = PersoneProva.cerca(domanda)
        // con la chiocciola si cercano solo le persone
        if domanda.hasPrefix("@") { return RisultatiRicerca(persone: persone) }
        async let brani = CatalogoPubblico.brani(CatalogoPubblico.ricerca("/search", domanda, limite: 20))
        async let dischi = CatalogoPubblico.dischi(CatalogoPubblico.ricerca("/search/album", domanda, limite: 12))
        async let artisti = CatalogoPubblico.artisti(CatalogoPubblico.ricerca("/search/artist", domanda, limite: 12))
        let esito = await RisultatiRicerca(brani: brani, album: dischi, artisti: artisti, persone: persone)
        // una ricerca superata non deve sostituire quella nuova
        try Task.checkCancellation()
        return esito
    }

    func album(_ id: String) async throws -> Raccolta {
        if let letto = album[id] { return letto }
        guard let disco = await CatalogoPubblico.disco(id) else { throw Avviso("Can't open this album") }
        let raccolta = Raccolta(id: disco.id, tipo: .album, titolo: disco.title, sottotitolo: disco.artistLine, copertina: disco.artwork,
                                visibilita: .pubblica, voci: (disco.tracks ?? []).map { VoceRaccolta(id: $0.key, brano: $0) })
        album[id] = raccolta
        return raccolta
    }

    func artista(_ id: String) async throws -> PaginaArtista {
        if let letto = artisti[id] { return letto }
        async let chi = CatalogoPubblico.artista(id)
        async let brani = CatalogoPubblico.brani("/artist/\(id)/top?limit=10")
        async let simili = CatalogoPubblico.artisti("/artist/\(id)/related?limit=12")
        guard let artista = await chi else { throw Avviso("Can't open this artist") }
        let dischi = await CatalogoPubblico.dischi("/artist/\(id)/albums?limit=40", di: artista)
        let pagina = await PaginaArtista(artista: artista, brani: brani, album: dischi, simili: simili)
        artisti[id] = pagina
        return pagina
    }
}

// MARK: - Libreria

/// Quello che il protocollo della libreria non ha ancora: salvare un album e seguire un artista.
/// Una libreria in memoria, riempita la prima volta con le classifiche del catalogo.
@MainActor final class ProvaLibreria: ServizioLibreria {
    private var raccolte: [Raccolta] = []
    private var amati: [Track] = []
    private var dischi: [Album] = []
    private var artisti: [Artist] = []
    private var semina: Task<Void, Never>?
    private var contatore = 0

    func playlist() async throws -> [Raccolta] {
        await pronta()
        return raccolte.filter { $0.mia || $0.seguita }
    }

    func playlist(_ id: String) async throws -> Raccolta {
        await pronta()
        guard let trovata = raccolte.first(where: { $0.id == id }) else { throw Avviso("This playlist is gone") }
        return trovata
    }

    /// Come il server: le pubbliche (anche le mie) per pezzo del nome o della descrizione, le più seguite prima.
    func cercaPlaylist(_ testo: String) async throws -> [Raccolta] {
        let cercato = Normalize.fold(testo.trimmingCharacters(in: .whitespacesAndNewlines))
        guard cercato.count >= 2 else { return [] }
        await pronta()
        return raccolte
            .filter { $0.visibilita == .pubblica && (Normalize.fold($0.titolo).contains(cercato) || Normalize.fold($0.descrizione).contains(cercato)) }
            .sorted { ($0.seguaci ?? 0) > ($1.seguaci ?? 0) }
            .map { var trovata = $0; trovata.voci = []; trovata.copertina = $0.figura; return trovata }
    }

    /// Come il server: le pubbliche degli altri con almeno un brano, le più seguite prima.
    func playlistPopolari() async throws -> [Raccolta] {
        await pronta()
        return raccolte
            .filter { $0.visibilita == .pubblica && !$0.mia && !$0.voci.isEmpty }
            .sorted { ($0.seguaci ?? 0) > ($1.seguaci ?? 0) }
            .prefix(12)
            .map { var trovata = $0; trovata.voci = []; trovata.copertina = $0.figura; return trovata }
    }

    func crea(nome: String) async throws -> Raccolta {
        await pronta()
        #if DEBUG
        // per provare un import in cui una playlist non si salva: `PROVA_IMPORTA_ROTTA=<nome>`
        if let rotta = Prova.valore("PROVA_IMPORTA_ROTTA"), rotta == nome { throw Avviso("The server is busy right now. Try again in a moment.") }
        #endif
        contatore += 1
        let nuova = Raccolta(id: "nuova-\(contatore)", tipo: .playlist, titolo: nome, sottotitolo: PersoneProva.io.nome, mia: true)
        raccolte.insert(nuova, at: 0)
        return nuova
    }

    func salva(_ raccolta: Raccolta) async throws {
        await pronta()
        try cambia(raccolta.id) {
            $0.titolo = raccolta.titolo
            $0.descrizione = raccolta.descrizione
            $0.visibilita = raccolta.visibilita
            $0.collaborativa = raccolta.collaborativa
            $0.fissata = raccolta.fissata
            // seguirla conta una persona in più, come sul server
            if $0.seguita != raccolta.seguita, let seguaci = $0.seguaci { $0.seguaci = max(0, seguaci + (raccolta.seguita ? 1 : -1)) }
            $0.seguita = raccolta.seguita
        }
    }

    func impostaCopertina(_ id: String, file: URL?) async throws -> URL? {
        await pronta()
        // un servizio vero carica il file e rende l'indirizzo in rete: qui resta il file sul disco
        try cambia(id) { $0.copertina = file }
        return file
    }

    func elimina(_ id: String) async throws {
        await pronta()
        raccolte.removeAll { $0.id == id }
    }

    func aggiungi(_ brani: [Track], a id: String) async throws {
        await pronta()
        try cambia(id) { raccolta in
            for brano in brani where !raccolta.voci.contains(where: { $0.brano.key == brano.key }) {
                contatore += 1
                raccolta.voci.append(VoceRaccolta(id: "\(id)-n\(contatore)", brano: brano, aggiuntoDa: PersoneProva.io, aggiuntoIl: Date()))
            }
        }
    }

    func togli(voci: [String], da id: String) async throws {
        await pronta()
        try cambia(id) { raccolta in raccolta.voci.removeAll { voci.contains($0.id) } }
    }

    func sposta(voce: String, dopo: String?, in id: String) async throws {
        await pronta()
        try cambia(id) { raccolta in
            guard let da = raccolta.voci.firstIndex(where: { $0.id == voce }) else { return }
            let presa = raccolta.voci.remove(at: da)
            let posto = dopo.flatMap { prima in raccolta.voci.firstIndex { $0.id == prima } }.map { $0 + 1 } ?? 0
            raccolta.voci.insert(presa, at: posto)
        }
    }

    func preferiti() async throws -> [Track] {
        await pronta()
        return amati
    }

    func imposta(preferito: Bool, _ brano: Track) async throws {
        await pronta()
        amati.removeAll { $0.key == brano.key }
        if preferito { amati.insert(brano, at: 0) }
    }

    func albumSalvati() async throws -> [Album] {
        await pronta()
        return dischi
    }

    func artistiSeguiti() async throws -> [Artist] {
        await pronta()
        return artisti
    }

    func imposta(salvato: Bool, _ album: Album) async throws {
        await pronta()
        dischi.removeAll { $0.id == album.id }
        if salvato { dischi.insert(album, at: 0) }
    }

    func imposta(seguito: Bool, _ artista: Artist) async throws {
        await pronta()
        artisti.removeAll { $0.id == artista.id }
        if seguito { artisti.insert(artista, at: 0) }
    }

    func imposta(collaboratori: [Persona], in id: String) async throws {
        await pronta()
        // come sul server: solo amici, al massimo cinquanta
        guard collaboratori.count <= 50 else { throw Avviso("A playlist can have up to 50 collaborators.") }
        try cambia(id) { $0.collaboratori = collaboratori }
    }

    private func cambia(_ id: String, _ modifica: (inout Raccolta) -> Void) throws {
        guard let posto = raccolte.firstIndex(where: { $0.id == id }) else { throw Avviso("This playlist is gone") }
        modifica(&raccolte[posto])
    }

    /// La prima volta riempie la libreria; chi arriva nel frattempo aspetta la stessa lettura.
    private func pronta() async {
        if semina == nil { semina = Task { await riempi() } }
        await semina?.value
    }

    private func riempi() async {
        async let generale = CatalogoPubblico.classifica("/chart/0/tracks?limit=60")
        async let notte = CatalogoPubblico.brani("/chart/165/tracks?limit=18")
        async let allegre = CatalogoPubblico.brani("/chart/132/tracks?limit=20")
        async let svelte = CatalogoPubblico.brani("/chart/113/tracks?limit=46")
        async let rime = CatalogoPubblico.brani("/chart/116/tracks?limit=22")
        async let corde = CatalogoPubblico.brani("/chart/152/tracks?limit=16")
        async let lente = CatalogoPubblico.brani("/chart/85/tracks?limit=14")
        // le stesse copertine che la fila a sinistra dà alle playlist
        async let copertine = CatalogoPubblico.dischi("/chart/0/albums?limit=20")
        let tutti = await generale
        let figure = await Array(copertine.dropFirst(2))
        let (blu, pop, dance, rap, rock, quiete) = await (notte, allegre, svelte, rime, corde, lente)

        let io = PersoneProva.io, giulia = PersoneProva.giulia, tommi = PersoneProva.tommi, sara = PersoneProva.sara, leo = PersoneProva.leo
        let bea = PersoneProva.bea, dario = PersoneProva.dario
        // `seguita` di base: le mie no, quelle degli altri sì (stanno nella libreria perché le seguo)
        func lista(_ nome: String, _ testo: String, _ scelti: [Track], da chi: [Persona], _ visibilita: Raccolta.Visibilita,
                   di padrone: Persona, con collaboratori: [Persona] = [], insieme: Bool = false,
                   seguita: Bool? = nil, seguaci: Int? = nil, figura: Int? = nil) -> Raccolta {
            let posto = raccolte.count
            // se una classifica di genere non risponde, un pezzo di quella generale
            let brani = scelti.count >= 6 ? scelti : Array(tutti.brani.dropFirst(posto * 7).prefix(14))
            // l'identificativo è il nome, come nella fila a sinistra
            return Raccolta(id: nome, tipo: .playlist, titolo: nome, sottotitolo: padrone.nome, descrizione: testo,
                            copertina: figure.dropFirst(figura ?? posto).first?.artwork, visibilita: visibilita, collaborativa: insieme,
                            collaboratori: collaboratori, proprietario: padrone, mia: padrone.id == io.id,
                            seguita: seguita ?? (padrone.id != io.id), seguaci: visibilita == .pubblica ? (seguaci ?? 0) : nil,
                            voci: brani.enumerated().map { riga, brano in
                                VoceRaccolta(id: "\(nome)-\(riga)", brano: brano, aggiuntoDa: chi[riga % chi.count],
                                             aggiuntoIl: Date(timeIntervalSinceNow: -Double(riga * 41 + 9) * 3600))
                            })
        }
        raccolte.append(lista("notti in tangenziale", "For when you're heading home late and the road is empty.", blu, da: [io], .privata, di: io))
        raccolte.append(lista("buonumore", "Three of us keep it: everyone adds whatever they feel like.", pop,
                              da: [io, giulia, io, tommi, giulia, io, io, tommi], .pubblica, di: io, con: [giulia, tommi], insieme: true, seguaci: 12))
        raccolte.append(lista("da corsa", "", dance, da: [io], .link, di: io))
        // nelle playlist degli altri il primo collaboratore è chi l'ha fatta
        raccolte.append(lista("rap ita", "Only stuff that hits, updated whenever something good comes out.", rap, da: [sara], .pubblica, di: sara, con: [sara],
                              seguaci: 845))
        raccolte.append(lista("chitarre", "", rock, da: [io], .privata, di: io))
        raccolte.append(lista("piano piano", "Slow Sundays.", quiete, da: [leo], .pubblica, di: leo, con: [leo], seguaci: 156))
        // pubbliche degli altri che non seguo: non stanno nella libreria, si trovano cercando (e si possono seguire).
        // Copertine da 8 in su: le prime le usa già la colonna fissa della dimostrazione.
        let fette = { (da: Int) in Array(tutti.brani.dropFirst(da).prefix(12)) }
        raccolte.append(lista("late night drives", "Empty roads, low lights, one more song before home.", blu.count >= 6 ? blu : fette(4),
                              da: [tommi], .pubblica, di: tommi, con: [tommi], seguita: false, seguaci: 1284, figura: 8))
        raccolte.append(lista("night swim", "Warm water, cold drinks, slow synths after midnight.", fette(16),
                              da: [giulia], .pubblica, di: giulia, con: [giulia], seguita: false, seguaci: 362, figura: 9))
        raccolte.append(lista("focus, no lyrics", "Instrumental only. For deep work and long reads.", quiete.count >= 6 ? quiete : fette(28),
                              da: [bea], .pubblica, di: bea, con: [bea], seguita: false, seguaci: 2041, figura: 10))
        raccolte.append(lista("sunday reset", "Coffee, plants, laundry. Nothing loud, all night long if needed.", fette(40),
                              da: [dario], .pubblica, di: dario, con: [dario], seguita: false, seguaci: 97, figura: 11))
        raccolte.append(lista("gym at night", "", Array(dance.dropFirst(23)).count >= 6 ? Array(dance.dropFirst(23)) : fette(48),
                              da: [leo], .pubblica, di: leo, con: [leo], seguita: false, seguaci: 0, figura: 12))

        amati = [0, 2, 3, 5, 7, 8, 10, 11, 13, 15, 18, 21].compactMap { tutti.brani.dropFirst($0).first }
        var visti: Set<String> = []
        dischi = tutti.brani.dropFirst(1).compactMap { brano -> Album? in
            guard let disco = brano.album, let id = disco.id, visti.insert(id).inserted else { return nil }
            return Album(id: id, title: disco.title, artists: brano.artists, artwork: brano.artwork)
        }
        .prefix(10).map { $0 }
        artisti = Array(tutti.artisti.prefix(12))
    }
}
