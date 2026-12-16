import Foundation
import PlayerCore
import PlayerModels

/// I pezzi veri che stanno dietro all'interfaccia: catalogo, testi, sorgenti. Uno solo per tutta l'app.
@MainActor
final class Nucleo {
    let identita: ClientIdentity
    let rete: any HTTPClient
    let catalogo: CatalogRouter
    /// Le risposte del catalogo tenute su disco (`CatalogDiskCache`): la Home e le pagine si riaprono senza richiederle,
    /// e senza rete resta quello che si è già visto.
    let catalogoSuDisco: CatalogDiskCache
    /// Chi trova musica nuova: la radio dei brani, i consigli della Home.
    let consigli: Discovery
    let testi: LyricsService
    let scarti: LyricsOffsetStore
    let sorgentiAperte: [any PlaybackSource]

    init() {
        identita = ClientIdentity(name: Marchio.nome, version: Marchio.versione, homepage: URL(string: Marchio.sito))
        // nelle prove di velocità (`PROVA_RETE`) il catalogo passa da `ReteDiProva`, che conta, rallenta o spegne
        let vera = URLSessionHTTPClient()
        rete = PoliteHTTPClient(ReteDiProva.modo == nil ? vera : ReteDiProva(tipo: .catalogo) { try await vera.send($0) })
        let cartella = Self.cartella()
        catalogoSuDisco = CatalogDiskCache(directory: Self.cache().appending(path: "Catalogo"))
        let deezer = DeezerCatalog(http: rete, identity: identita, cache: catalogoSuDisco)
        let itunes = ITunesCatalog(http: rete, identity: identita, country: Locale.current.region?.identifier ?? "US")
        catalogo = CatalogRouter(primary: deezer, secondary: itunes)
        consigli = Discovery(catalog: catalogo)
        testi = LyricsService(http: rete, identity: identita, cacheDirectory: cartella.appending(path: "Testi"))
        scarti = LyricsOffsetStore(directory: cartella.appending(path: "Testi"))
        // Le sorgenti aperte: chi ha il brano intero, per ultima l'anteprima di trenta secondi. Il lettore ci mette
        // davanti il lettore web, che nasce con lui.
        sorgentiAperte = [AudiusSource(http: rete, identity: identita),
                          InternetArchiveSource(http: rete, identity: identita),
                          PreviewSource(catalog: catalogo)]
    }

    /// La cartella delle cose che si possono sempre richiedere (~/Library/Caches/<nome dell'app>): il sistema la può
    /// svuotare e non finisce nei backup. Nelle prove (`PROVA_CARTELLA`) sta dentro la cartella di prova.
    nonisolated static func cache() -> URL {
        #if DEBUG
        if ProcessInfo.processInfo.environment["PROVA_CARTELLA"] != nil { return cartella().appending(path: "Cache") }
        #endif
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let cartella = base.appending(path: Marchio.cartella)
        try? FileManager.default.createDirectory(at: cartella, withIntermediateDirectories: true)
        return cartella
    }

    /// ~/Library/Application Support/<nome dell'app>.
    nonisolated static func cartella() -> URL {
        #if DEBUG
        // per le prove: una cartella a parte, così non si toccano le memorie vere di chi usa l'app
        if let prova = ProcessInfo.processInfo.environment["PROVA_CARTELLA"] {
            let cartella = URL(fileURLWithPath: prova)
            try? FileManager.default.createDirectory(at: cartella, withIntermediateDirectories: true)
            return cartella
        }
        #endif
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let cartella = base.appending(path: Marchio.cartella)
        try? FileManager.default.createDirectory(at: cartella, withIntermediateDirectories: true)
        return cartella
    }

    /// Il testo di un brano come lo disegna la vista: righe con le parole a tempo. Vuoto se non c'è a tempo.
    /// `durata` è quella dell'audio che suona davvero, quando si sa: il testo va scelto per quella versione del brano,
    /// non per quella del catalogo (un'edizione più corta o più lunga ha i tempi spostati).
    func righe(per brano: Track, durata: Double? = nil) async -> (righe: [RigaATempo], semplice: String?, paroleVere: Bool) {
        var domanda = LyricsQuery(brano)
        if let durata, durata > 0 { domanda.duration = durata }
        let risposta = await testi.lyrics(for: domanda)
        switch risposta.result {
        case .synced(let testo):
            let righe = testo.lines.enumerated().map { posto, riga in
                RigaATempo(id: posto, inizio: riga.start, fine: riga.end,
                           parole: riga.words.map { ParolaATempo(testo: $0.text, inizio: $0.start, fine: $0.end) })
            }
            return (righe, nil, testo.wordTimingIsReal)
        case .plain(let semplice):
            return ([], semplice, false)
        case .instrumental, .none:
            return ([], nil, false)
        }
    }
}
