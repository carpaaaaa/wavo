import Foundation
import PlayerModels

/// La sintesi dei gusti di una persona, quella che si pubblica (se lo vuole) e quella con cui si confrontano due persone.
///
/// Una funzione sola per tutti e due i lati: chi pubblica e chi confronta usano lo stesso taglio (20 artisti, 8 generi)
/// e lo stesso peso (`Taste`), così A e B vedono la stessa percentuale l'uno dell'altra.
public enum TasteProfile {
    /// Quanti ascolti recenti contano per i generi (come per la Home).
    public static let genrePlays = 300

    /// La sintesi dai gusti locali: ascolti che invecchiano, cuori, artisti seguiti, album salvati, e i generi dei dischi
    /// (`albumGenres`: identificativo dell'album → generi, già ricordati sul Mac). Pesi riscalati perché il primo valga 1.
    public static func summary(plays: [Taste.Play], hearts: [Track] = [], followed: [Artist] = [], albums: [Album] = [],
                               albumGenres: [String: [Genre]] = [:], now: Date = Date()) -> TasteSummary {
        let artists = Taste.topArtists(plays: plays, hearts: hearts, followed: followed, albums: albums, now: now,
                                       limit: TasteSummary.maxArtists)
            .map { TasteSummary.Entry(name: $0.artist.name, weight: $0.weight) }

        var items: [(weight: Double, genres: [Genre])] = []
        for play in plays.sorted(by: { $0.at > $1.at }).prefix(genrePlays) {
            guard let id = play.track.album?.id, let genres = albumGenres[id] else { continue }
            let days = max(0, now.timeIntervalSince(play.at)) / 86_400
            items.append((pow(0.5, days / Taste.halfLifeDays), genres))
        }
        for track in hearts {
            if let id = track.album?.id, let genres = albumGenres[id] { items.append((2, genres)) }
        }
        for album in albums {
            if let genres = albumGenres[album.id] { items.append((1.5, genres)) }
        }
        let genres = Taste.weightedGenres(items, limit: TasteSummary.maxGenres)
            .map { TasteSummary.Entry(name: $0.genre.name, weight: $0.weight) }
        return TasteSummary.normalized(artists: artists, genres: genres)
    }
}

/// Quanto due persone ascoltano le stesse cose, dalle loro due sintesi.
///
/// Un coseno sui pesi (come il coseno fra due vettori): 0 quando non hanno niente in comune, 1 quando sono uguali.
/// Gli artisti contano più dei generi (65 a 35); se una delle due sintesi non ha l'uno o l'altro, conta solo la parte
/// che hanno tutte e due. Il numero grezzo, con pochi artisti in comune, è basso anche per amici veri: per questo la
/// percentuale mostrata è la sua radice 0,6 (0,2 diventa 38 %, 0,5 diventa 66 %). Senza niente da confrontare non si
/// inventa un numero: il risultato è nullo.
public enum TasteCompatibility {
    public struct Result: Hashable, Sendable {
        /// Da 0 a 100.
        public var percent: Int
        /// Gli artisti che hanno in comune, il più importante per tutti e due per primo (con il nome di chi confronta).
        public var commonArtists: [String]
        public var commonGenres: [String]
        /// Una frase breve, in inglese, che dice com'è andata.
        public var sentence: String
    }

    public static let artistShare = 0.65
    public static let curve = 0.6

    public static func compare(_ mine: TasteSummary, _ theirs: TasteSummary) -> Result? {
        let artistsA = vector(mine.topArtists, firstName: true), artistsB = vector(theirs.topArtists, firstName: true)
        let genresA = vector(mine.topGenres, firstName: false), genresB = vector(theirs.topGenres, firstName: false)
        let hasArtists = !artistsA.isEmpty && !artistsB.isEmpty
        let hasGenres = !genresA.isEmpty && !genresB.isEmpty
        guard hasArtists || hasGenres else { return nil }

        let artistScore = cosine(artistsA, artistsB), genreScore = cosine(genresA, genresB)
        let raw: Double
        if hasArtists && hasGenres { raw = artistShare * artistScore + (1 - artistShare) * genreScore }
        else { raw = hasArtists ? artistScore : genreScore }
        let percent = Int((100 * pow(min(1, max(0, raw)), curve)).rounded())

        let artists = common(mine.topArtists, vectorA: artistsA, vectorB: artistsB, firstName: true)
        let genres = common(mine.topGenres, vectorA: genresA, vectorB: genresB, firstName: false)
        return Result(percent: percent, commonArtists: artists, commonGenres: genres,
                      sentence: sentence(percent: percent, artists: artists, genres: genres))
    }

    /// Una canzone che entrambi conoscono: la prima, fra quelle che la persona mostra sul profilo, che chi guarda ha
    /// già ascoltato o a cui ha messo il cuore (`mine`: chiavi di `SongIdentity`).
    public static func commonSong(theirs: [Track], mine: Set<String>) -> Track? {
        theirs.first { mine.contains(SongIdentity.key($0)) }
    }

    // MARK: Dentro

    private static func key(_ name: String, firstName: Bool) -> String {
        Normalize.fold(firstName ? Normalize.firstArtist(name) : name)
    }

    private static func vector(_ entries: [TasteSummary.Entry], firstName: Bool) -> [String: Double] {
        var out: [String: Double] = [:]
        for entry in entries where entry.weight > 0 && entry.weight.isFinite {
            let k = key(entry.name, firstName: firstName)
            if !k.isEmpty { out[k, default: 0] += entry.weight }
        }
        return out
    }

    private static func cosine(_ a: [String: Double], _ b: [String: Double]) -> Double {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        var dot = 0.0
        for (k, w) in a { if let v = b[k] { dot += w * v } }
        let na = a.values.reduce(0) { $0 + $1 * $1 }.squareRoot(), nb = b.values.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return na > 0 && nb > 0 ? dot / (na * nb) : 0
    }

    /// I nomi in comune, con le lettere come le scrive chi confronta; il più importante per tutti e due per primo.
    private static func common(_ mine: [TasteSummary.Entry], vectorA: [String: Double], vectorB: [String: Double], firstName: Bool) -> [String] {
        var seen: Set<String> = []
        var rows: [(name: String, shared: Double)] = []
        for entry in mine {
            let k = key(entry.name, firstName: firstName)
            guard let a = vectorA[k], let b = vectorB[k], seen.insert(k).inserted else { continue }
            rows.append((entry.name, min(a, b)))
        }
        return rows.sorted { $0.shared != $1.shared ? $0.shared > $1.shared : $0.name < $1.name }.map(\.name)
    }

    /// «Daft Punk», «Daft Punk and Justice», «Daft Punk, Justice and Moderat».
    static func list(_ names: [String]) -> String {
        switch names.count {
        case 0: return ""
        case 1: return names[0]
        default: return names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
        }
    }

    static func sentence(percent: Int, artists: [String], genres: [String]) -> String {
        let opening = switch percent {
        case 80...: "Almost the same taste."
        case 60...: "A lot in common."
        case 40...: "Plenty of overlap."
        case 20...: "Some overlap."
        default: "Different tastes."
        }
        if !artists.isEmpty { return "\(opening) You both listen to \(list(Array(artists.prefix(3))))." }
        if !genres.isEmpty { return "\(opening) Different artists, but you both like \(list(Array(genres.prefix(2))))." }
        return "\(opening) A good way to find something new."
    }
}
