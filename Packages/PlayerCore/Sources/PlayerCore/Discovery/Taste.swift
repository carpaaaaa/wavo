import Foundation
import PlayerModels

/// I gusti di chi ascolta, letti da quello che ha già fatto: cosa ha suonato, a cosa ha messo il cuore, chi segue.
/// Niente di questo lascia il Mac: sono conti fatti qui, su dati che stanno qui o nella sua libreria.
public enum Taste {
    /// Un ascolto passato: il brano e quando.
    public struct Play: Sendable, Equatable {
        public var track: Track
        public var at: Date

        public init(track: Track, at: Date) {
            self.track = track; self.at = at
        }
    }

    /// Un artista col peso che ha nei gusti.
    public struct Weighted: Sendable, Equatable {
        public var artist: ArtistRef
        public var weight: Double
    }

    /// Dopo quanti giorni un ascolto conta la metà.
    public static let halfLifeDays = 21.0

    /// Gli artisti che contano di più, il primo il più importante. Un ascolto pesa uno e invecchia; un cuore due;
    /// un artista seguito tre; un album salvato uno e mezzo.
    public static func topArtists(plays: [Play], hearts: [Track] = [], followed: [Artist] = [], albums: [Album] = [],
                                  now: Date = Date(), limit: Int = 8) -> [Weighted] {
        var table: [String: Weighted] = [:]
        func add(_ ref: ArtistRef, _ weight: Double) {
            let key = Normalize.fold(Normalize.firstArtist(ref.name))
            guard !key.isEmpty, weight > 0 else { return }
            if var old = table[key] {
                old.weight += weight
                // si tiene il riferimento che ha l'identificativo
                if old.artist.id == nil, ref.id != nil { old.artist = ref }
                table[key] = old
            } else {
                table[key] = Weighted(artist: ref, weight: weight)
            }
        }
        for play in plays {
            guard let ref = play.track.artists.first else { continue }
            let days = max(0, now.timeIntervalSince(play.at)) / 86_400
            add(ref, pow(0.5, days / halfLifeDays))
        }
        for track in hearts { if let ref = track.artists.first { add(ref, 2) } }
        for artist in followed { add(ArtistRef(name: artist.name, id: artist.id), 3) }
        for album in albums { if let ref = album.artists.first { add(ref, 1.5) } }
        return table.values
            .sorted { $0.weight != $1.weight ? $0.weight > $1.weight : $0.artist.name < $1.artist.name }
            .prefix(limit)
            .map { $0 }
    }

    /// Quanto un artista pesa nei gusti: il peso di quell'artista fra quelli che contano (`topArtists`), 0 se non c'è.
    /// Basta il nome come lo scrive chi lo manda («A & B» vale «A»), senza maiuscole né accenti.
    public static func affinity(artist line: String, taste: [Weighted]) -> Double {
        let key = Normalize.fold(Normalize.firstArtist(line))
        guard !key.isEmpty else { return 0 }
        return taste.first { Normalize.fold(Normalize.firstArtist($0.artist.name)) == key }?.weight ?? 0
    }

    /// Mette in ordine sui gusti delle cose che suonano qualcosa: prima quelle il cui brano è di un artista che la
    /// persona ascolta, il più pesante per primo; a pari peso resta l'ordine di partenza. Chi non suona niente, o suona un
    /// artista che non conta, va dopo. Le stanze pubbliche dal 30 novembre 2026 usano `RoomCloseness`, che guarda anche
    /// i brani in coda e i generi.
    public static func rankedByTaste<Item>(_ items: [Item], artist: (Item) -> String?, taste: [Weighted]) -> [Item] {
        var pesati: [(posto: Int, item: Item, peso: Double)] = []
        for (posto, item) in items.enumerated() {
            let peso: Double = artist(item).map { affinity(artist: $0, taste: taste) } ?? 0
            pesati.append((posto, item, peso))
        }
        pesati.sort { $0.peso != $1.peso ? $0.peso > $1.peso : $0.posto < $1.posto }
        return pesati.map(\.item)
    }

    /// I generi che contano di più: ogni voce porta il peso del brano da cui viene e i generi del suo album.
    public static func topGenres(_ items: [(weight: Double, genres: [Genre])], limit: Int = 4) -> [Genre] {
        weightedGenres(items, limit: limit).map(\.genre)
    }

    /// Come `topGenres`, ma col peso che ogni genere ha raccolto: serve a pubblicare e confrontare i gusti.
    public static func weightedGenres(_ items: [(weight: Double, genres: [Genre])], limit: Int = 4) -> [(genre: Genre, weight: Double)] {
        var table: [Int: (genre: Genre, weight: Double)] = [:]
        for item in items {
            for genre in item.genres where genre.id > 0 {
                table[genre.id, default: (genre, 0)].weight += item.weight
            }
        }
        return table.values
            .sorted { $0.weight != $1.weight ? $0.weight > $1.weight : $0.genre.id < $1.genre.id }
            .prefix(limit)
            .map { (genre: $0.genre, weight: $0.weight) }
    }
}
