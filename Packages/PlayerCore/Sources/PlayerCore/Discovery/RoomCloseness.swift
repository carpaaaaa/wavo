import Foundation
import PlayerModels

/// Quanto la musica di una stanza pubblica è vicina ai miei gusti, e le stanze in quell'ordine («Rooms for you» nella
/// Home e la pagina Rooms, dal 30 novembre 2026).
///
/// Il server dice solo cosa suona ogni stanza (gli artisti del brano in corso e dei successivi, contati, e gli album da
/// cui vengono): il confronto si fa qui, con la mia sintesi dei gusti fatta sul Mac (`TasteProfile.summary`), la stessa
/// che si confronta con gli amici. La stanza diventa una sintesi come la mia (artisti pesati per quanti brani hanno,
/// generi dagli album che il Mac conosce) e il numero, da 0 a 100, si fa come in `TasteCompatibility`: coseno sugli
/// artisti e sui generi, 65 a 35, radice 0,6.
///
/// Una differenza voluta da `TasteCompatibility.compare`: lì, se una delle due sintesi non ha generi, contano solo gli
/// artisti. Qui il peso resta sempre 65 a 35 e i generi che una stanza non ha (album che il Mac non ha ancora cercato)
/// valgono zero: se no una stanza coi generi sconosciuti passerebbe davanti a una coi generi noti ma vicini solo in
/// parte, e l'ordine cambierebbe da una lettura all'altra man mano che i generi arrivano.
///
/// Ordine: prima le stanze più vicine; a pari vicinanza (anche a zero, o senza gusti miei) resta l'ordine di partenza,
/// quello del server: più persone dentro prima, poi le più nuove. Una stanza sola si consiglia comunque.
public enum RoomCloseness {
    /// La sintesi di una stanza: gli artisti con quanti brani hanno, i generi col loro peso (di solito quanti album).
    public static func summary(artists: [(name: String, tracks: Int)], genres: [(name: String, weight: Double)] = []) -> TasteSummary {
        TasteSummary.normalized(artists: artists.filter { $0.tracks > 0 }.map { TasteSummary.Entry(name: $0.name, weight: Double($0.tracks)) },
                                genres: genres.map { TasteSummary.Entry(name: $0.name, weight: $0.weight) })
    }

    /// Da 0 (niente in comune, o niente da confrontare) a 100.
    public static func score(mine: TasteSummary?, room: TasteSummary) -> Int {
        guard let mine, !mine.isEmpty, !room.isEmpty else { return 0 }
        let artisti = cosine(vector(mine.topArtists, firstName: true), vector(room.topArtists, firstName: true))
        let generi = cosine(vector(mine.topGenres, firstName: false), vector(room.topGenres, firstName: false))
        let grezzo = TasteCompatibility.artistShare * artisti + (1 - TasteCompatibility.artistShare) * generi
        return Int((100 * pow(min(1, max(0, grezzo)), TasteCompatibility.curve)).rounded())
    }

    /// Le cose (le stanze) dalla più vicina; a pari punteggio l'ordine di partenza.
    public static func ranked<Item>(_ items: [Item], mine: TasteSummary?, room: (Item) -> TasteSummary) -> [Item] {
        items.enumerated()
            .map { (posto: $0.offset, item: $0.element, punti: score(mine: mine, room: room($0.element))) }
            .sorted { $0.punti != $1.punti ? $0.punti > $1.punti : $0.posto < $1.posto }
            .map(\.item)
    }

    // MARK: Dentro, come in TasteCompatibility

    private static func vector(_ entries: [TasteSummary.Entry], firstName: Bool) -> [String: Double] {
        var out: [String: Double] = [:]
        for entry in entries where entry.weight > 0 && entry.weight.isFinite {
            let k = Normalize.fold(firstName ? Normalize.firstArtist(entry.name) : entry.name)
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
}
