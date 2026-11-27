import Foundation
import PlayerModels
import PlayerCore

// I gusti e la scoperta: i pesi degli artisti e la radio che va avanti dopo un brano, su un catalogo finto.

private func artistaJ(_ a: ArtistRef) -> J { ["name": .s(a.name), "id": j(a.id)] }

private func branoJ(_ t: Track) -> J {
    ["key": .s(t.key), "title": .s(t.title), "artists": .a(t.artists.map(artistaJ)), "album": t.album.map { ["title": .s($0.title), "id": j($0.id)] } ?? .null]
}

// MARK: Gusti

func gusti() -> J {
    let adesso = Date(timeIntervalSince1970: 1_800_000_000)
    func fa(_ giorni: Double) -> Date { adesso.addingTimeInterval(-giorni * 86_400) }
    func b(_ titolo: String, _ artista: String, id: String? = nil, album: String? = nil) -> Track {
        Track(key: "h:" + titolo, title: titolo, artists: [ArtistRef(name: artista, id: id)], album: album.map { AlbumRef(title: $0, id: $0) })
    }
    typealias Caso = (String, [(Track, Double)], [Track], [Artist], [Album], Int)
    let casi: [Caso] = [
        ("plays age with a 21 day half life", [(b("a1", "Alfa"), 0), (b("a2", "Alfa"), 21), (b("b1", "Beta"), 0), (b("c1", "Gamma"), 42), (b("d1", "Delta"), -3)], [], [], [], 8),
        ("hearts 2, followed 3, saved albums 1.5", [(b("a1", "Alfa"), 0)], [b("h1", "Beta")], [Artist(id: "dz:7", name: "Gamma")],
         [Album(id: "al1", title: "Disco", artists: [ArtistRef(name: "Delta")])], 8),
        ("names fold together, the reference with an id wins, ties sorted by name",
         [(b("x", "Beyoncé"), 0), (b("y", "BEYONCE", id: "dz:145"), 0), (b("z", "Zeta & Eta"), 0), (b("w", "zeta"), 0), (b("v", "Aria"), 0), (b("u", "Brio"), 0)], [], [], [], 8),
        ("limit", [(b("1", "Uno"), 0), (b("2", "Due"), 1), (b("3", "Tre"), 2), (b("4", "Quattro"), 3)], [], [], [], 2),
        ("empty names are skipped", [(b("1", ""), 0), (b("2", "!!!"), 0)], [], [], [], 8),
    ]
    let artisti: [J] = casi.map { nome, ascolti, cuori, seguiti, album, limite in
        let plays = ascolti.map { Taste.Play(track: $0.0, at: fa($0.1)) }
        let top = Taste.topArtists(plays: plays, hearts: cuori, followed: seguiti, albums: album, now: adesso, limit: limite)
        return ["name": .s(nome), "now": .d(adesso.timeIntervalSince1970),
                "plays": .a(ascolti.map { ["artist": artistaJ($0.0.artists[0]), "at": .d(fa($0.1).timeIntervalSince1970)] }),
                "hearts": .a(cuori.map { artistaJ($0.artists[0]) }), "followed": .a(seguiti.map { ["name": .s($0.name), "id": .s($0.id)] }),
                "albums": .a(album.map { artistaJ($0.artists[0]) }), "limit": .i(limite),
                "top": .a(top.map { ["artist": artistaJ($0.artist), "weight": .d($0.weight)] })]
    }
    let pop = Genre(id: 132, name: "Pop"), rock = Genre(id: 152, name: "Rock"), rap = Genre(id: 116, name: "Rap/Hip Hop"), tutti = Genre(id: 0, name: "All")
    let voci: [[(Double, [Genre])]] = [[(1, [pop]), (0.5, [rock, pop]), (2, [rap]), (1, [tutti])], [(1, [rock]), (1, [pop])], []]
    let generi: [J] = voci.map { v in
        ["items": .a(v.map { ["weight": .d($0.0), "genres": .a($0.1.map { ["id": .i($0.id), "name": .s($0.name)] })] }),
         "top": .a(Taste.topGenres(v.map { (weight: $0.0, genres: $0.1) }, limit: 4).map { ["id": .i($0.id), "name": .s($0.name)] })]
    }
    return ["header": intestazione("PlayerCore.Taste.topArtists (play = 0.5^(days/21), heart 2, followed 3, saved album 1.5; key = fold(firstArtist(name)); sort by weight desc then name asc) and topGenres (genre id 0 ignored; ties by id).",
                                   tolleranza: "weights 1e-12 relative; order exact"),
            "halfLifeDays": .d(Taste.halfLifeDays), "topArtists": .a(artisti), "topGenres": .a(generi)]
}

// MARK: Catalogo finto

private final class Richieste: @unchecked Sendable {
    private let lock = NSLock()
    private var voci: [String] = []
    func segna(_ s: String) { lock.lock(); voci.append(s); lock.unlock() }
    func tutte() -> [String] { lock.lock(); defer { lock.unlock() }; return voci }
}

/// Un catalogo che risponde da tabelle fisse e annota ogni domanda. Gli artisti vicini sono al massimo uno per artista,
/// le classifiche al massimo un brano: così la scoperta non mescola mai niente (mescolare uno o zero elementi non
/// chiede numeri a caso) e il risultato non dipende dal generatore casuale.
private struct CatalogoFinto: CatalogProvider {
    var id: String { "deezer" }
    var idPrefix: String { "dz" }
    let radio: [String: [Track]]
    let top: [String: [Track]]
    let vicini: [String: [Artist]]
    let classifica: [Track]
    let artisti: [Artist]
    let guasto: Bool
    let richieste: Richieste

    func search(_ query: String, limit: Int) async throws -> SearchResults {
        richieste.segna("search \(query)")
        if guasto { throw CatalogError.badResponse }
        return SearchResults(artists: artisti.filter { Normalize.fold($0.name).contains(Normalize.fold(query)) || Normalize.fold(query).contains(Normalize.fold($0.name)) })
    }
    func album(id: String) async throws -> Album { throw CatalogError.notFound }
    func artist(id: String) async throws -> Artist { throw CatalogError.notFound }
    func artistAlbums(id: String) async throws -> [Album] { [] }
    func artistTopTracks(id: String, limit: Int) async throws -> [Track] {
        richieste.segna("artistTopTracks \(id) \(limit)")
        if guasto { throw CatalogError.badResponse }
        return Array((top[id] ?? []).prefix(limit))
    }
    func artistRadio(id: String, limit: Int) async throws -> [Track] {
        richieste.segna("artistRadio \(id) \(limit)")
        if guasto { throw CatalogError.badResponse }
        return Array((radio[id] ?? []).prefix(limit))
    }
    func relatedArtists(id: String) async throws -> [Artist] {
        richieste.segna("relatedArtists \(id)")
        if guasto { throw CatalogError.badResponse }
        return vicini[id] ?? []
    }
    func charts() async throws -> Charts {
        richieste.segna("charts")
        if guasto { throw CatalogError.badResponse }
        return Charts(tracks: classifica)
    }
}

private func t(_ chiave: String, _ titolo: String, _ artista: String, _ id: String? = nil) -> Track {
    Track(key: chiave, title: titolo, artists: [ArtistRef(name: artista, id: id)])
}

// MARK: Scoperta

func scoperta() async -> J {
    let semeBrano = t("dz:100", "Luce bianca", "Le Onde", "dz:1")
    // la radio delle Onde: lo stesso brano in un'altra edizione, artisti di fila, un brano da evitare
    let radioOnde = [
        t("dz:101", "Luce bianca (Live)", "Le Onde", "dz:1"), t("dz:102", "Notte nera", "Le Onde", "dz:1"),
        t("dz:103", "Mare d'inverno", "Le Onde", "dz:1"), t("dz:201", "Sassi al sole", "I Sassi", "dz:2"),
        t("dz:202", "Sassi al sole - Remastered 2011", "I Sassi", "dz:2"), t("dz:203", "Ponte di legno", "I Sassi", "dz:2"),
        t("dz:301", "Vento", "Aria", "dz:3"), t("dz:302", "Vento forte", "Aria feat. Brezza", "dz:3"), t("dz:401", "Fuoco", "Brace", "dz:4"),
        t("dz:402", "Cenere", "Brace", "dz:4"), t("dz:501", "Terra", "Campi", "dz:5"), t("dz:104", "Stelle", "Le Onde", "dz:1"),
        t("dz:601", "Nuvola", "Cielo", "dz:6"), t("dz:602", "Pioggia", "Cielo", "dz:6"), t("dz:701", "Sentiero", "Bosco", "dz:7"),
    ]
    let topSassi = [t("dz:204", "Ghiaia", "I Sassi", "dz:2"), t("dz:205", "Ciottoli", "I Sassi", "dz:2"), t("dz:206", "Roccia", "I Sassi", "dz:2"),
                    t("dz:207", "Pietra", "I Sassi", "dz:2"), t("dz:208", "Masso", "I Sassi", "dz:2")]
    let radioGusto = [t("dz:801", "Lampo", "Tuono", "dz:8"), t("dz:802", "Eco", "Tuono", "dz:8"), t("dz:901", "Neve", "Gelo", "dz:9")]
    let topBrace = [t("dz:403", "Scintilla", "Brace", "dz:4"), t("dz:404", "Fiamma", "Brace", "dz:4")]
    let catalogoBase: (Bool, Richieste) -> CatalogoFinto = { guasto, r in
        CatalogoFinto(radio: ["dz:1": radioOnde, "dz:8": radioGusto], top: ["dz:2": topSassi, "dz:4": topBrace],
                      vicini: ["dz:1": [Artist(id: "dz:2", name: "I Sassi")], "dz:2": [Artist(id: "dz:4", name: "Brace")]],
                      classifica: [t("dz:999", "Classifica", "Hit")],
                      artisti: [Artist(id: "dz:8", name: "Tuono"), Artist(id: "dz:10", name: "Le Ondine"), Artist(id: "dz:1", name: "Le Onde")],
                      guasto: guasto, richieste: r)
    }

    typealias Caso = (String, Track, [ArtistRef], Set<String>, Set<String>, Int, Bool)
    let casi: [Caso] = [
        ("radio of the seed artist plus four tracks of a related artist; same song never twice, never the seed song", semeBrano, [], [], [], 10, false),
        ("songs to avoid are never returned", semeBrano, [], [SongIdentity.key(radioOnde[1]), SongIdentity.key(radioOnde[6])], [], 10, false),
        ("recent artists only when nothing else is left", semeBrano, [], [], ["isassi", "aria"], 10, false),
        ("one taste artist woven in every four tracks", semeBrano, [ArtistRef(name: "Tuono")], [], [], 12, false),
        ("taste artist equal to the seed artist is skipped", semeBrano, [ArtistRef(name: "Le Onde", id: "dz:1")], [], [], 6, false),
        ("asking for more than the radio has: widen to the neighbours of the neighbours, then the charts", semeBrano, [], [], [], 30, false),
        ("seed artist without a catalogue id: found by exact name", t("x:1", "Luce bianca", "Le Onde"), [], [], [], 4, false),
        ("seed artist whose name only resembles catalogue artists: no radio, charts only", t("x:2", "Canzone", "Le Ond"), [], [], [], 4, false),
        ("count zero", semeBrano, [], [], [], 0, false),
        ("catalogue failing everywhere", semeBrano, [], [], [], 10, true),
    ]
    var radio: [J] = []
    for (nome, seme, gusto, evitare, recenti, quanti, guasto) in casi {
        let richieste = Richieste()
        let discovery = Discovery(catalog: catalogoBase(guasto, richieste))
        let fuori = await discovery.more(after: seme, taste: gusto, recentArtists: recenti, avoiding: evitare, count: quanti)
        radio.append(["name": .s(nome), "seed": branoJ(seme), "taste": .a(gusto.map(artistaJ)), "avoiding": j(evitare), "recentArtists": j(recenti),
                      "count": .i(quanti), "catalogueFails": .b(guasto), "result": .a(fuori.map(branoJ)), "requests": j(richieste.tutte())])
    }

    // le altre domande della Home, che non mescolano niente
    let richieste = Richieste()
    let catalogo = CatalogoFinto(radio: ["dz:1": radioOnde, "dz:8": radioGusto], top: ["dz:2": topSassi, "dz:4": topBrace, "dz:3": [t("dz:303", "Soffio", "Aria", "dz:3")]],
                                 vicini: ["dz:1": [Artist(id: "dz:2", name: "I Sassi"), Artist(id: "dz:1", name: "Le Onde"), Artist(id: "dz:3", name: "Aria"), Artist(id: "dz:4", name: "Brace")],
                                          "dz:8": [Artist(id: "dz:3", name: "Aria"), Artist(id: "dz:9", name: "Gelo")]],
                                 classifica: [], artisti: [Artist(id: "dz:8", name: "Tuono")], guasto: false, richieste: richieste)
    let discovery = Discovery(catalog: catalogo)
    let perche = await discovery.becauseYouListen(to: ArtistRef(name: "Le Onde", id: "dz:1"), avoiding: [SongIdentity.key(topSassi[1])], count: 12)
    let primeRichieste = richieste.tutte()
    let scelta = await discovery.mix(taste: [ArtistRef(name: "Le Onde", id: "dz:1"), ArtistRef(name: "Tuono")], avoiding: [], count: 16)
    let simili = await discovery.similarArtists(to: [ArtistRef(name: "Le Onde", id: "dz:1"), ArtistRef(name: "Tuono")], excluding: ["dz:4", "aria"], count: 12)
    let home: J = [
        "catalogue": ["related": ["dz:1": ["dz:2 I Sassi", "dz:1 Le Onde", "dz:3 Aria", "dz:4 Brace"], "dz:8": ["dz:3 Aria", "dz:9 Gelo"]],
                      "topTracks": ["dz:2": .a(topSassi.map(branoJ)), "dz:4": .a(topBrace.map(branoJ)), "dz:3": [branoJ(t("dz:303", "Soffio", "Aria", "dz:3"))]],
                      "radio": ["dz:1": .a(radioOnde.map(branoJ)), "dz:8": .a(radioGusto.map(branoJ))], "searchArtists": ["dz:8 Tuono"]],
        "becauseYouListen": ["artist": artistaJ(ArtistRef(name: "Le Onde", id: "dz:1")), "avoiding": j([SongIdentity.key(topSassi[1])]), "count": 12,
                             "result": .a(perche.map(branoJ)), "requests": j(primeRichieste)],
        "mix": ["taste": ["Le Onde (dz:1)", "Tuono (no id)"], "count": 16, "result": .a(scelta.map(branoJ))],
        "similarArtists": ["to": ["Le Onde (dz:1)", "Tuono (no id)"], "excluding": ["dz:4", "aria"], "count": 12,
                           "result": .a(simili.map { ["id": .s($0.id), "name": .s($0.name)] })],
    ]
    return ["header": intestazione("PlayerCore.Discovery on a fake catalogue (id prefix `dz`). `more(after:)` scenarios are built so that no list longer than one element is ever shuffled, so results do not depend on the random generator. `requests` is the exact sequence of catalogue calls (budget 18 per `more`, 10 per becauseYouListen, 8 per mix and similarArtists; answers are cached for an hour per actor). The fake catalogue: radio of dz:1 = `radioOfSeedArtist`, top tracks of dz:2 = `topOfRelated`, related(dz:1) = [dz:2 I Sassi], related(dz:2) = [dz:4 Brace], top(dz:4) = `topOfSecondRelated`, radio of dz:8 (Tuono) = `radioOfTasteArtist`, charts = [dz:999], search finds artists dz:8 Tuono, dz:10 Le Ondine, dz:1 Le Onde by folded substring. Failing catalogue: every call throws.",
                                   tolleranza: "exact keys and order"),
            "radioOfSeedArtist": .a(radioOnde.map(branoJ)), "topOfRelated": .a(topSassi.map(branoJ)), "topOfSecondRelated": .a(topBrace.map(branoJ)),
            "radioOfTasteArtist": .a(radioGusto.map(branoJ)), "more": .a(radio), "home": home]
}
