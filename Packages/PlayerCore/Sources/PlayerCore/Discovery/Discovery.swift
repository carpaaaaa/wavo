import Foundation
import PlayerModels

/// Chi trova musica nuova: la radio di un brano (dopo questo, quest'altro), i brani «perché ascolti X», gli artisti
/// vicini, la scelta fatta sui gusti.
///
/// Parla solo col catalogo (richieste pubbliche, dal Mac) e non ricorda niente di chi ascolta: cosa evitare e cosa
/// piace glielo dice chi lo chiama. Tiene a mente per un'ora le risposte del catalogo, così una domanda ripetuta non
/// costa una richiesta nuova, e per ogni domanda spende al massimo qualche richiesta.
///
/// La regola che conta: **non rimette mai un brano che è in `avoiding`**. Il confronto è per canzone (`SongIdentity`),
/// non per codice: la stessa canzone in un'altra edizione conta come già suonata.
public actor Discovery {
    private let catalog: any CatalogProvider
    private let ttl: TimeInterval
    private var generator: SplitMix64

    private struct Stamped<Value> { var at: Date; var value: Value }
    private var relatedCache: [String: Stamped<[Artist]>] = [:]
    private var topCache: [String: Stamped<[Track]>] = [:]
    private var radioCache: [String: Stamped<[Track]>] = [:]
    private var chartCache: Stamped<[Track]>?
    /// Nome piegato → identificativo dell'artista nel catalogo (vuoto: cercato e non trovato).
    private var idCache: [String: String] = [:]

    /// Quante richieste al catalogo spende una domanda, al massimo.
    private final class Budget {
        var left: Int
        init(_ left: Int) { self.left = left }
        func take() -> Bool {
            guard left > 0 else { return false }
            left -= 1
            return true
        }
    }

    /// - Parameter seed: per le prove, perché l'ordine casuale sia sempre lo stesso.
    public init(catalog: any CatalogProvider, ttl: TimeInterval = 3600, seed: UInt64? = nil) {
        self.catalog = catalog
        self.ttl = ttl
        generator = SplitMix64(seed: seed ?? UInt64.random(in: .min ... .max))
    }

    // MARK: Radio

    /// Altri brani con cui andare avanti dopo `seed`: della stessa aria, di artisti vicini, qualcuno dai gusti di chi
    /// ascolta. Mai uno in `avoiding` (chiavi di `SongIdentity`), mai lo stesso artista due volte di fila, e gli artisti
    /// in `recentArtists` (chiavi di `SongIdentity.artistKey`) solo se non c'è altro.
    /// Torna meno di `count` brani, o nessuno, solo se il catalogo non risponde o è finito tutto.
    public func more(after seed: Track, taste: [ArtistRef] = [], recentArtists: Set<String> = [],
                     avoiding: Set<String>, count: Int) async -> [Track] {
        guard count > 0 else { return [] }
        let budget = Budget(18)
        var avoid = avoiding
        avoid.insert(SongIdentity.key(seed))

        var main: [Track] = []
        var seedID: String?
        if let ref = seed.artists.first { seedID = await usableID(ref, budget) }
        if let seedID {
            main += await radio(seedID, budget)
            // qualche artista vicino, per non dipendere solo dalla radio
            let near = await related(seedID, budget).shuffled(using: &generator)
            for artist in near.prefix(4) { main += await top(artist.id, budget).prefix(4) }
        }

        // un po' dei gusti di chi ascolta, perché la radio non si allontani troppo da quello che gli piace
        var extra: [Track] = []
        let seedArtist = SongIdentity.artistKey(seed)
        for ref in taste.shuffled(using: &generator).prefix(2) where Normalize.fold(Normalize.firstArtist(ref.name)) != seedArtist {
            if let id = await usableID(ref, budget) { extra += await radio(id, budget).prefix(20) }
        }

        var pool = Self.weave(main, extra, every: 4)
        var picked = Self.select(pool, avoiding: avoid, recent: recentArtists, count: count)

        // non basta: si allarga agli artisti dei vicini
        if picked.count < count, let seedID {
            for artist in (await related(seedID, budget)).shuffled(using: &generator).prefix(3) {
                for next in (await related(artist.id, budget)).shuffled(using: &generator).prefix(3) {
                    pool += await top(next.id, budget).prefix(5)
                }
            }
            picked = Self.select(pool, avoiding: avoid, recent: recentArtists, count: count)
        }
        // ancora poco: le classifiche del momento
        if picked.count < count {
            pool += await chartTracks(budget)
            picked = Self.select(pool, avoiding: avoid, recent: recentArtists, count: count)
        }
        return Self.spread(picked)
    }

    // MARK: Per la Home

    /// «Perché ascolti X»: brani di artisti vicini a lui, uno o due per artista, mai di X stesso.
    public func becauseYouListen(to ref: ArtistRef, avoiding: Set<String> = [], count: Int = 12) async -> [Track] {
        let budget = Budget(10)
        guard let id = await usableID(ref, budget) else { return [] }
        // niente brani dell'artista stesso: sono già «suoi»
        let own = SongIdentity.artistKey(Track(key: "", title: "", artists: [ref]))
        var pool: [Track] = []
        for artist in (await related(id, budget)).prefix(8) {
            guard Normalize.fold(Normalize.firstArtist(artist.name)) != own else { continue }
            pool += await top(artist.id, budget).prefix(3)
        }
        return Self.spread(Self.select(pool, avoiding: avoiding, recent: [], count: count))
    }

    /// Una scelta sui gusti: la radio dei primi artisti, mescolata un artista alla volta.
    public func mix(taste: [ArtistRef], avoiding: Set<String> = [], count: Int = 16) async -> [Track] {
        let budget = Budget(8)
        var lists: [[Track]] = []
        for ref in taste.prefix(4) {
            if let id = await usableID(ref, budget) { lists.append(Array(await radio(id, budget).prefix(12))) }
        }
        return Self.spread(Self.select(Self.roundRobin(lists), avoiding: avoiding, recent: [], count: count))
    }

    /// Artisti vicini a quelli dati, che chi ascolta non ha già (`excluding`: identificativi e nomi piegati).
    public func similarArtists(to refs: [ArtistRef], excluding: Set<String> = [], count: Int = 12) async -> [Artist] {
        let budget = Budget(8)
        var lists: [[Artist]] = []
        for ref in refs.prefix(4) {
            if let id = await usableID(ref, budget) { lists.append(await related(id, budget)) }
        }
        var seen = excluding
        var out: [Artist] = []
        var round = 0
        while out.count < count, lists.contains(where: { round < $0.count }) {
            for list in lists where round < list.count && out.count < count {
                let artist = list[round]
                let name = Normalize.fold(artist.name)
                guard !seen.contains(artist.id), !seen.contains(name) else { continue }
                seen.insert(artist.id); seen.insert(name)
                out.append(artist)
            }
            round += 1
        }
        return out
    }

    /// I generi di un album, per sapere di che genere è quello che si ascolta.
    public func genres(ofAlbum id: String) async -> [Genre] {
        (try? await catalog.genres(ofAlbum: id)) ?? []
    }

    // MARK: Catalogo, con memoria

    private func related(_ id: String, _ budget: Budget) async -> [Artist] {
        if let hit = relatedCache[id], Date().timeIntervalSince(hit.at) < ttl { return hit.value }
        guard budget.take(), let value = try? await catalog.relatedArtists(id: id) else { return [] }
        relatedCache[id] = Stamped(at: Date(), value: value)
        return value
    }

    /// I brani più ascoltati di un artista (dieci).
    private func top(_ id: String, _ budget: Budget) async -> [Track] {
        if let hit = topCache[id], Date().timeIntervalSince(hit.at) < ttl { return hit.value }
        guard budget.take(), let value = try? await catalog.artistTopTracks(id: id, limit: 10) else { return [] }
        topCache[id] = Stamped(at: Date(), value: value)
        return value
    }

    /// La radio di un artista (quaranta brani).
    private func radio(_ id: String, _ budget: Budget) async -> [Track] {
        if let hit = radioCache[id], Date().timeIntervalSince(hit.at) < ttl { return hit.value }
        guard budget.take(), let value = try? await catalog.artistRadio(id: id, limit: 40) else { return [] }
        radioCache[id] = Stamped(at: Date(), value: value)
        return value
    }

    private func chartTracks(_ budget: Budget) async -> [Track] {
        if let hit = chartCache, Date().timeIntervalSince(hit.at) < ttl { return hit.value.shuffled(using: &generator) }
        guard budget.take(), let value = try? await catalog.charts().tracks else { return [] }
        chartCache = Stamped(at: Date(), value: value)
        return value.shuffled(using: &generator)
    }

    /// L'identificativo che il catalogo capisce per un artista: quello che porta, se è del suo catalogo, se no si
    /// cerca per nome. Solo un nome uguale vale: meglio nessun artista che un omonimo.
    private func usableID(_ ref: ArtistRef, _ budget: Budget) async -> String? {
        if let id = ref.id, id.hasPrefix(catalog.idPrefix + ":") { return id }
        let name = Normalize.firstArtist(ref.name)
        let key = Normalize.fold(name)
        guard !key.isEmpty else { return nil }
        if let hit = idCache[key] { return hit.isEmpty ? nil : hit }
        guard budget.take(), let found = try? await catalog.search(name, limit: 5) else { return nil }
        let match = found.artists.first { Normalize.fold($0.name) == key }
        idCache[key] = match?.id ?? ""
        return match?.id
    }

    // MARK: Scelta (senza rete: si prova da sola)

    /// Dal mucchio sceglie fino a `count` brani nuovi, nell'ordine in cui vengono, con più giri sempre più larghi:
    /// prima un brano per artista e niente artisti recenti, poi due, poi anche i recenti, infine tre. Un brano la cui
    /// canzone è in `avoiding` (o già scelta) non passa mai, in nessun giro.
    static func select(_ pool: [Track], avoiding: Set<String>, recent: Set<String>, count: Int) -> [Track] {
        var seen = avoiding
        var out: [Track] = []
        var perArtist: [String: Int] = [:]
        let passes: [(cap: Int, honorRecent: Bool)] = [(1, true), (2, true), (2, false), (3, false)]
        for pass in passes {
            for track in pool where out.count < count {
                let identity = SongIdentity.key(track)
                guard !seen.contains(identity) else { continue }
                let artist = SongIdentity.artistKey(track)
                if pass.honorRecent, recent.contains(artist) { continue }
                guard perArtist[artist, default: 0] < pass.cap else { continue }
                seen.insert(identity)
                perArtist[artist, default: 0] += 1
                out.append(track)
            }
        }
        return out
    }

    /// Riordina perché lo stesso artista non stia mai due volte di fila, quando si può evitare.
    static func spread(_ tracks: [Track]) -> [Track] {
        var out = tracks
        guard out.count > 2 else { return out }
        for i in 1..<out.count where SongIdentity.artistKey(out[i]) == SongIdentity.artistKey(out[i - 1]) {
            let before = SongIdentity.artistKey(out[i - 1])
            if let j = (i + 1..<out.count).first(where: { SongIdentity.artistKey(out[$0]) != before }) { out.swapAt(i, j) }
        }
        return out
    }

    /// Una voce di `extra` ogni `every` di `main`.
    static func weave(_ main: [Track], _ extra: [Track], every: Int) -> [Track] {
        guard !extra.isEmpty else { return main }
        var out: [Track] = []
        var more = extra[...]
        for (position, track) in main.enumerated() {
            out.append(track)
            if (position + 1) % every == 0, let next = more.popFirst() { out.append(next) }
        }
        out.append(contentsOf: more)
        return out
    }

    /// Una voce da ogni elenco, a turno.
    static func roundRobin(_ lists: [[Track]]) -> [Track] {
        var out: [Track] = []
        var round = 0
        while lists.contains(where: { round < $0.count }) {
            for list in lists where round < list.count { out.append(list[round]) }
            round += 1
        }
        return out
    }
}

/// Un generatore casuale che, dato lo stesso numero di partenza, rifà sempre la stessa serie: per le prove.
struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
