import Foundation
import PlayerModels
import PlayerCore

// Quale testo si sceglie fra le versioni di lrclib, e come la durata vera dell'audio cambia la scelta.

// MARK: Canzoni inventate

private let versi = ["luce bianca sopra i tetti", "la città si spegne piano", "resta ancora un minuto qui",
                     "corro dietro alle tue scarpe", "nel silenzio della sera", "dimmi dove vanno i treni"]

/// Una canzone di `n` righe, una ogni 3,2 s da 5 s; il ritornello torna ogni sei righe.
private func canzone(_ n: Int = 36) -> [(Double, String)] {
    (0..<n).map { i in (5 + 3.2 * Double(i), i % 6 == 0 ? "Luce bianca sopra i tetti" : versi[i % versi.count] + " \(i)") }
}

/// Un piccolo scarto fisso per riga, diverso per ogni `seme`: due sincronizzazioni fatte a mano non coincidono mai.
private func scarto(_ i: Int, _ seme: Int, _ quanto: Double) -> Double {
    let x = sin(Double(i * 7919 + seme * 104_729)) * 43758.5453
    return (x - x.rounded(.down) - 0.5) * 2 * quanto
}

private func altra(_ seme: Int, quanto: Double = 0.2, spostata: Double = 0) -> [(Double, String)] {
    canzone().enumerated().map { i, r in (r.0 + scarto(i, seme, quanto) + spostata, r.1) }
}

/// Alcune righe spostate di 2-3 secondi: la versione rotta.
private func rotta() -> [(Double, String)] {
    var s = canzone()
    for (i, d) in [(3, -2.5), (9, 2.0), (15, -2.4), (21, 2.6), (27, -2.2), (33, 3.0)] { s[i].0 += d }
    return s.sorted { $0.0 < $1.0 }
}

private func lrc(_ righe: [(Double, String)]) -> String {
    righe.map { t, s in String(format: "[%02d:%05.2f] %@", Int(t) / 60, t - Double(Int(t) / 60 * 60), s) }.joined(separator: "\n")
}

private func fileParole(_ righe: [(Double, String)]) -> String {
    var out = "version: '1.0'\nlines:\n"
    for (t, text) in righe {
        out += "- text: \(text)\n  start_ms: \(Int(t * 1000))\n  end_ms: \(Int(t * 1000) + 1500)\n  words:\n"
        for (k, w) in text.split(separator: " ").enumerated() { out += "  - text: '\(w) '\n    start_ms: \(Int(t * 1000) + k * 250)\n" }
    }
    return out + "plain: |\n  x\n"
}

private func voce(_ id: Int, _ righe: [(Double, String)]?, durata: Double? = 125, titolo: String = "Luce bianca", artista: String = "Le Onde",
                  parole: [(Double, String)]? = nil, semplice: String? = nil, strumentale: Bool? = nil) -> LRCLIBRecord {
    LRCLIBRecord(id: id, trackName: titolo, artistName: artista, duration: durata, instrumental: strumentale, plainLyrics: semplice,
                 syncedLyrics: righe.map(lrc), lyricsfile: parole.map(fileParole))
}

func voceJ(_ r: LRCLIBRecord) -> J {
    var o: [String: J] = [:]
    if let v = r.id { o["id"] = .i(v) }
    if let v = r.trackName { o["trackName"] = .s(v) }
    if let v = r.artistName { o["artistName"] = .s(v) }
    if let v = r.albumName { o["albumName"] = .s(v) }
    if let v = r.duration { o["duration"] = .d(v) }
    if let v = r.instrumental { o["instrumental"] = .b(v) }
    if let v = r.plainLyrics { o["plainLyrics"] = .s(v) }
    if let v = r.syncedLyrics { o["syncedLyrics"] = .s(v) }
    if let v = r.lyricsfile { o["lyricsfile"] = .s(v) }
    return .o(o)
}

private func risultato(_ r: LyricsResult) -> J {
    switch r {
    case .synced(let t): return ["kind": "synced", "lyrics": testo(t)]
    case .plain(let s): return ["kind": "plain", "text": .s(s)]
    case .instrumental: return ["kind": "instrumental"]
    case .none: return ["kind": "none"]
    }
}

// MARK: La rete finta

/// Risponde da un elenco fisso: `/api/get` sempre con la stessa risposta, `/api/search` secondo il nome dell'artista.
/// Uno stato negativo vuol dire «la rete non c'è».
private struct ReteFinta: HTTPClient {
    struct Risposta: Sendable { var stato: Int; var corpo: Data }
    let esatta: Risposta
    let ricerche: [String: Risposta]

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        let parti = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let artista = parti?.queryItems?.first { $0.name == "artist_name" }?.value ?? ""
        let r = parti?.path == "/api/get" ? esatta : (ricerche[artista] ?? Risposta(stato: 200, corpo: Data("[]".utf8)))
        if r.stato < 0 { throw URLError(.notConnectedToInternet) }
        return (r.corpo, HTTPURLResponse(url: url, statusCode: r.stato, httpVersion: nil, headerFields: nil)!)
    }
}

private enum Corpo {
    case nessuno, una(LRCLIBRecord), elenco([LRCLIBRecord])
    var dati: Data {
        switch self {
        case .nessuno: return Data()
        case .una(let r): return (try? JSONEncoder().encode(r)) ?? Data()
        case .elenco(let l): return (try? JSONEncoder().encode(l)) ?? Data()
        }
    }
    var json: J {
        switch self {
        case .nessuno: return .null
        case .una(let r): return voceJ(r)
        case .elenco(let l): return .a(l.map(voceJ))
        }
    }
}

// MARK: File

func sceltaDelTesto() async -> J {
    // i nomi come li confronta lrclib (diversi da quelli di Normalize: niente larghezza, niente lettere d'arte)
    let nomi: [J] = stringhe.map { ["input": .s($0), "clean": .s(LRCLIB.clean($0)), "key": .s(LRCLIB.key($0)), "firstArtist": .s(LRCLIB.firstArtist($0))] }

    let chiavi: [(String, String, Double?)] = [("Luce bianca", "Le Onde", 212.5), ("Luce bianca", "Le Onde", 212.4999), ("Luce bianca", "Le Onde", nil),
                                               ("Luce bianca (Live)", "Le Onde", 213.5), ("Luce bianca", "Le Onde", -0.5), ("Café", "Beyoncé", 0.5)]
    let cacheKey: [J] = chiavi.map { ["title": .s($0.0), "artist": .s($0.1), "duration": j($0.2), "key": .s(LRCLIB.cacheKey(title: $0.0, artist: $0.1, duration: $0.2))] }
    let brano = Track(key: "dz:1", title: "Luce bianca", artists: [ArtistRef(name: "Le Onde"), ArtistRef(name: "I Sassi")],
                      album: AlbumRef(title: "Tetti"), durationMs: 212_500)
    let query = LyricsQuery(brano)

    let indirizzi: [(String, String, String?, Double?)] = [("Luce bianca", "Le Onde", "Tetti", 212.5), ("A + B", "Café & Co", "", nil),
                                                           ("Luce bianca (feat. X)", "Le Onde feat. X", nil, 0), ("Luce bianca", "Le Onde", nil, 211.49)]
    let urls: [J] = indirizzi.map { t, a, al, d in
        ["title": .s(t), "artist": .s(a), "album": j(al), "duration": j(d), "get": j(LRCLIB.getURL(title: t, artist: a, album: al, duration: d)?.absoluteString),
         "search": j(LRCLIB.searchURLs(title: t, artist: a).map(\.absoluteString))]
    }

    let semplici: [(String?, Int)] = [("uno\ndue\n\ntre\nquattro\n\n\ncinque", 5), ("uno\ndue\n\ntre", 4), ("uno\ndue", 2), (nil, 3), ("  \nuno\n \ndue", 2)]
    let stanze: [J] = semplici.map { ["plain": j($0.0), "lineCount": .i($0.1), "stanzaStarts": j(LRCLIB.stanzaStarts(plain: $0.0, lineCount: $0.1))] }

    // quali voci di una ricerca sono davvero il brano, e quale è la migliore per una durata
    let ricerca: [LRCLIBRecord] = [
        voce(1, canzone(8), durata: 200), voce(2, canzone(8), durata: 230, titolo: "Luce Bianca (Live)"),
        voce(3, canzone(8), durata: 215, artista: "Le Onde & I Sassi"), voce(4, canzone(8), durata: 214, artista: "Onde"),
        voce(5, nil, durata: 213, semplice: "solo testo"), voce(6, canzone(8), durata: 214, titolo: "Notte nera"),
        voce(7, canzone(8), durata: nil), voce(8, canzone(8), durata: 211, titolo: "Luce bianca - Remastered 2011"),
        voce(9, canzone(8), durata: 214, artista: ""),
    ]
    let domande: [(String, String, Double?)] = [("Luce bianca", "Le Onde", 214), ("Luce bianca", "Le Onde", 200), ("Luce bianca", "Le Onde", nil),
                                                ("Luce bianca", "Le Onde feat. X", 214), ("Luce bianca", "Le Onde", 226.5)]
    let filtri: [J] = domande.map { t, a, d in
        ["title": .s(t), "artist": .s(a), "duration": j(d),
         "candidates": j(LRCLIB.candidates(ricerca, title: t, artist: a, duration: d).compactMap(\.id)),
         "best": j(LRCLIB.best(ricerca, title: t, artist: a, duration: d)?.id)]
    }

    // la scelta della versione: file delle parole, versioni rotte, edizioni diverse
    let sana = voce(1, canzone())
    let scelte: [(String, LRCLIBRecord?, [LRCLIBRecord], Double?)] = [
        ("word file within 2 s of the playback duration is used", voce(1, canzone(), parole: canzone()), [voce(2, altra(5)), voce(3, altra(7))], 125),
        ("word file 3 s away from the playback duration is not used", voce(1, canzone(), durata: 128, parole: canzone()), [voce(2, altra(5))], 125),
        ("worded record among the others: the closest duration is tried first",
         sana, [voce(3, altra(5), durata: 124, parole: altra(5)), voce(4, altra(7), durata: 125.5, parole: altra(7))], 125),
        ("broken primary replaced by a healthy family, moved to where the primary was",
         voce(1, rotta()), [voce(2, altra(5)), voce(3, altra(7)), voce(4, altra(11, spostata: 0.27)), voce(5, altra(13, spostata: 0.27))], 125),
        ("broken word file rejected, line version kept", voce(1, canzone(), parole: rotta()), [voce(2, altra(5)), voce(3, altra(7))], 125),
        ("another edition (shifted more than 2 s) does not vote", voce(1, rotta()), [voce(2, altra(5, spostata: 4)), voce(3, altra(7, spostata: 4))], 125),
        ("only one family: primary kept", voce(1, rotta()), [voce(2, rotta())], 125),
        ("instrumental primary", voce(1, nil, strumentale: true), [voce(2, altra(5))], 125),
        ("no primary", nil, [voce(2, altra(5)), voce(3, altra(7))], 125),
        ("primary without synced lyrics", voce(1, nil, semplice: "testo"), [voce(2, altra(5))], 125),
        ("no playback duration", voce(1, canzone(), durata: 140, parole: canzone()), [voce(2, altra(5))], nil),
    ]
    let choose: [J] = scelte.map { nome, primaria, altre, durata in
        let scelta = LRCVersions.choose(primary: primaria, others: altre, duration: durata)
        return ["name": .s(nome), "primary": primaria.map(voceJ) ?? .null, "others": .a(altre.map(voceJ)), "duration": j(durata),
                "chosenId": j(scelta?.id), "chosenSyncedLyrics": j(scelta?.syncedLyrics),
                "pickOnly": j(LRCVersions.pick(primary: primaria, among: altre)?.id)]
    }

    let spostamenti: [(String, Double)] = [("[00:01.00] uno\n[00:02.50] <00:02.50>due <00:03.10>tre", 0.125), ("[00:01.00] uno", -2),
                                           ("[01:59.99] fine", 0.01), ("[00:00.10] inizio\n[ar:Nome]", -0.125), ("[00:10.005] tre cifre", 0)]
    let shifted: [J] = spostamenti.map { ["lrc": .s($0.0), "delta": .d($0.1), "shifted": .s(LRCVersions.shifted($0.0, by: $0.1))] }

    let daVoce: [(String, LRCLIBRecord?, Double?)] = [
        ("synced, stanzas from plain lyrics", LRCLIBRecord(id: 1, duration: 30, plainLyrics: "uno due\ntre quattro\n\ncinque sei",
                                                           syncedLyrics: "[00:01.00] uno due\n[00:04.00] tre quattro\n[00:12.00] cinque sei"), nil),
        ("record duration used when the playback duration is unknown", LRCLIBRecord(id: 2, duration: 20, syncedLyrics: "[00:18.00] ultima riga"), nil),
        ("playback duration wins", LRCLIBRecord(id: 2, duration: 20, syncedLyrics: "[00:18.00] ultima riga"), 30),
        ("instrumental", LRCLIBRecord(id: 3, instrumental: true, syncedLyrics: "[00:01.00] x"), nil),
        ("plain only is none here", LRCLIBRecord(id: 4, plainLyrics: "solo testo"), nil), ("no record", nil, nil),
        ("tags only", LRCLIBRecord(id: 5, syncedLyrics: "[ar:Nome]\n[00:05.00]"), nil),
    ]
    let result: [J] = daVoce.map { nome, r, d in
        ["name": .s(nome), "record": r.map(voceJ) ?? .null, "trackDuration": j(d), "result": risultato(LRCLIB.result(from: r, trackDuration: d))]
    }

    // da capo a fondo: la fonte lrclib con risposte finte, come le chiede il lettore con la durata dell'audio vero
    let edizioni = [voce(21, canzone(10), durata: 200, artista: "Le Onde & I Sassi"),
                    voce(22, altra(5).prefix(10).map { ($0.0 + 1.5, $0.1) }, durata: 215, artista: "Le Onde & I Sassi"),
                    voce(23, altra(7).prefix(10).map { ($0.0 + 3, $0.1) }, durata: 230, artista: "Le Onde")]
    let conParole = voce(40, canzone(10), durata: 214, artista: "Le Onde & I Sassi", parole: canzone(10))
    typealias Scenario = (String, Double?, (Int, Corpo), [String: (Int, Corpo)])
    let scenari: [Scenario] = [
        ("exact missing; three editions in the searches; duration 214 picks the 215 s one", 214, (404, .nessuno),
         ["Le Onde & I Sassi": (200, .elenco([edizioni[0], edizioni[1]])), "Le Onde": (200, .elenco([edizioni[1], edizioni[2]]))]),
        ("same answers, duration 229 picks the 230 s one", 229, (404, .nessuno),
         ["Le Onde & I Sassi": (200, .elenco([edizioni[0], edizioni[1]])), "Le Onde": (200, .elenco([edizioni[1], edizioni[2]]))]),
        ("same answers, duration 200 picks the 200 s one", 200, (404, .nessuno),
         ["Le Onde & I Sassi": (200, .elenco([edizioni[0], edizioni[1]])), "Le Onde": (200, .elenco([edizioni[1], edizioni[2]]))]),
        ("same answers, duration 260: nothing within 4 s", 260, (404, .nessuno),
         ["Le Onde & I Sassi": (200, .elenco([edizioni[0], edizioni[1]])), "Le Onde": (200, .elenco([edizioni[1], edizioni[2]]))]),
        ("exact answer kept", 215, (200, .una(edizioni[1])), ["Le Onde & I Sassi": (200, .elenco([edizioni[1]]))]),
        ("exact answer with a word file", 214, (200, .una(conParole)), [:]),
        ("plain lyrics only", 214, (200, .una(LRCLIBRecord(id: 50, trackName: "Luce bianca", artistName: "Le Onde & I Sassi", duration: 214, plainLyrics: "uno\ndue"))), [:]),
        ("instrumental", 214, (200, .una(LRCLIBRecord(id: 60, trackName: "Luce bianca", artistName: "Le Onde & I Sassi", duration: 214, instrumental: true))), [:]),
        ("network down and service errors", 214, (-1, .nessuno), ["Le Onde & I Sassi": (500, .nessuno), "Le Onde": (-1, .nessuno)]),
        ("nothing anywhere", 214, (404, .nessuno), [:]),
        ("exact fails, a search answers", 215, (500, .nessuno), ["Le Onde": (200, .elenco([edizioni[1]]))]),
    ]
    var fonte: [J] = []
    for (nome, durata, esatta, cercate) in scenari {
        let rete = ReteFinta(esatta: .init(stato: esatta.0, corpo: esatta.1.dati),
                             ricerche: cercate.mapValues { ReteFinta.Risposta(stato: $0.0, corpo: $0.1.dati) })
        let provider = LRCLIBProvider(http: rete, identity: ClientIdentity(name: "genera", version: "1"))
        let domanda = LyricsQuery(title: "Luce bianca", artist: "Le Onde & I Sassi", album: "Tetti", duration: durata)
        let esito: J
        switch await provider.lookup(domanda) {
        case .found(let p):
            esito = ["kind": "found", "version": j(p.provenance.version), "provider": .s(p.provenance.provider),
                     "wordTimingIsReal": .b(p.provenance.wordTimingIsReal), "recordDuration": j(p.provenance.recordDuration),
                     "plain": j(p.plain), "instrumental": .b(p.instrumental), "lyrics": p.lyrics.map(testo) ?? .null]
        case .notFound: esito = ["kind": "notFound"]
        case .unavailable: esito = ["kind": "unavailable"]
        }
        let canned: J = ["get": ["status": .i(esatta.0), "body": esatta.1.json],
                         "searchByArtist": .o(cercate.mapValues { ["status": .i($0.0), "body": $0.1.json] })]
        fonte.append(["name": .s(nome), "query": ["title": .s(domanda.title), "artist": .s(domanda.artist), "album": j(domanda.album), "duration": j(durata)],
                      "requests": ["get": j(LRCLIB.getURL(title: domanda.title, artist: domanda.artist, album: domanda.album, duration: durata)?.absoluteString),
                                   "search": j(LRCLIB.searchURLs(title: domanda.title, artist: domanda.artist).map(\.absoluteString))],
                      "responses": canned, "result": esito])
    }

    return ["header": intestazione("Choosing lyrics: LRCLIB names, cache key, URLs, stanza starts, candidates/best by duration, LRCVersions.choose/pick/shifted, LRCLIB.result, and LRCLIBProvider.lookup end to end with canned responses (status -1 = network error; responses are keyed by path and by the artist_name parameter). A status other than 200/404 on /api/get, or every search failing, makes an empty answer `unavailable`.",
                                   tolleranza: "ids, strings and kinds exact; times 1e-9 absolute"),
            "names": .a(nomi), "cacheKey": .a(cacheKey),
            "trackQuery": ["title": .s(query.title), "artist": .s(query.artist), "album": j(query.album), "duration": j(query.duration), "cacheKey": .s(query.cacheKey)],
            "urls": .a(urls), "stanzaStarts": .a(stanze), "searchRecords": .a(ricerca.map(voceJ)), "filter": .a(filtri),
            "choose": .a(choose), "shifted": .a(shifted), "result": .a(result), "provider": .a(fonte)]
}

// MARK: Più fonti in fila

private actor Registro {
    var voci: [String] = []
    func segna(_ s: String) { voci.append(s) }
}

private struct FonteFinta: LyricsProvider {
    let id: String
    let risposta: LyricsLookup
    let registro: Registro
    func lookup(_ query: LyricsQuery) async -> LyricsLookup {
        await registro.segna(id)
        return risposta
    }
}

func serviziTesti() async -> J {
    let righe = [TimedLine(start: 1, end: 2, words: [TimedWord(text: "uno", start: 1, duration: 1)])]
    func trovato(_ fonte: String, vere: Bool?, semplice: String? = nil, strumentale: Bool = false) -> LyricsLookup {
        .found(ProvidedLyrics(lyrics: vere.map { Lyrics(lines: righe, wordTimingIsReal: $0) }, plain: semplice, instrumental: strumentale,
                              provenance: LyricsProvenance(provider: fonte, wordTimingIsReal: vere ?? false)))
    }
    func descrivi(_ l: LyricsLookup) -> J {
        switch l {
        case .found(let p):
            return ["kind": "found", "lines": .b(p.lyrics != nil), "wordTimingIsReal": j(p.lyrics?.wordTimingIsReal), "plain": j(p.plain), "instrumental": .b(p.instrumental)]
        case .notFound: return ["kind": "notFound"]
        case .unavailable: return ["kind": "unavailable"]
        }
    }
    let scenari: [(String, LyricsLookup, LyricsLookup)] = [
        ("first has real word timing: the second is not asked", trovato("lrclib", vere: true), trovato("ttml", vere: true)),
        ("estimated first, real second: second wins", trovato("lrclib", vere: false), trovato("ttml", vere: true)),
        ("both line timed: the first wins", trovato("lrclib", vere: false), trovato("ttml", vere: false)),
        ("plain first, nothing second", trovato("lrclib", vere: nil, semplice: "testo"), .notFound),
        ("plain first, lines second: lines win", trovato("lrclib", vere: nil, semplice: "testo"), trovato("ttml", vere: false)),
        ("instrumental first, nothing second", trovato("lrclib", vere: nil, strumentale: true), .notFound),
        ("nothing, one unavailable", .notFound, .unavailable),
    ]
    var casi: [J] = []
    for (nome, primo, secondo) in scenari {
        let registro = Registro()
        let servizio = LyricsService(providers: [FonteFinta(id: "lrclib", risposta: primo, registro: registro),
                                                 FonteFinta(id: "ttml", risposta: secondo, registro: registro)])
        let risposta = await servizio.lyrics(for: LyricsQuery(title: "Luce bianca", artist: "Le Onde", duration: 125))
        let chiesti = await registro.voci
        let tipo: String
        switch risposta.result { case .synced: tipo = "synced"; case .plain: tipo = "plain"; case .instrumental: tipo = "instrumental"; case .none: tipo = "none" }
        casi.append(["name": .s(nome), "providers": [descrivi(primo), descrivi(secondo)], "asked": j(chiesti),
                     "answer": ["kind": .s(tipo), "provider": j(risposta.provenance?.provider), "wordTimingIsReal": j(risposta.lyrics?.wordTimingIsReal)]])
    }
    return ["header": intestazione("PlayerCore.LyricsService: providers asked in order (lrclib, then ttml), stop at the first real word timing; then the best answer by rank (real words, lines, plain, instrumental, none). Cache lifetimes: real words never expire, estimated 30 days, none 7 days, answers given while a provider was unavailable 1 day.",
                                   tolleranza: "exact"),
            "lifetimesSeconds": ["estimated": .d(LyricsCache.estimatedLifetime), "negative": .d(LyricsCache.negativeLifetime), "incomplete": .d(LyricsCache.incompleteLifetime)],
            "cases": .a(casi)]
}
