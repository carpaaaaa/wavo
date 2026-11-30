import Foundation
import PlayerModels

/// Quanto la musica di una stanza pubblica è vicina ai miei gusti, e le stanze in quell'ordine («Rooms for you» nella
/// Home e la pagina Rooms, dal 30 novembre 2026).
///
/// Il server dice solo cosa suona ogni stanza (gli artisti del brano in corso e dei successivi, contati, e gli album da
/// cui vengono): il confronto si fa qui, con la mia sintesi dei gusti fatta sul Mac (`TasteProfile.summary`), la stessa
/// che si confronta con gli amici. La stanza diventa una sintesi come la mia (artisti pesati per quanti brani hanno,
/// generi dagli album che il Mac conosce) e il numero è quello di `TasteCompatibility`, da 0 a 100.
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
        return TasteCompatibility.compare(mine, room)?.percent ?? 0
    }

    /// Le cose (le stanze) dalla più vicina; a pari punteggio l'ordine di partenza.
    public static func ranked<Item>(_ items: [Item], mine: TasteSummary?, room: (Item) -> TasteSummary) -> [Item] {
        items.enumerated()
            .map { (posto: $0.offset, item: $0.element, punti: score(mine: mine, room: room($0.element))) }
            .sorted { $0.punti != $1.punti ? $0.punti > $1.punti : $0.posto < $1.posto }
            .map(\.item)
    }
}
