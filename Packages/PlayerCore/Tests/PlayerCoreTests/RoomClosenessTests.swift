import Foundation
import Testing
@testable import PlayerCore
import PlayerModels

/// Le stanze pubbliche in ordine di vicinanza ai miei gusti.
@Suite struct RoomClosenessTests {
    private struct Stanza { var nome: String; var artisti: [(name: String, tracks: Int)]; var generi: [(name: String, weight: Double)] = [] }

    private let mio = TasteSummary.normalized(
        artists: [.init(name: "Daft Punk", weight: 1), .init(name: "Justice", weight: 0.6), .init(name: "Moderat", weight: 0.3)],
        genres: [.init(name: "Electro", weight: 1), .init(name: "Pop", weight: 0.3)])

    private func ordina(_ stanze: [Stanza], mio: TasteSummary?) -> [String] {
        RoomCloseness.ranked(stanze, mine: mio) { RoomCloseness.summary(artists: $0.artisti, genres: $0.generi) }.map(\.nome)
    }

    @Test func primaLaMusicaPiuVicinaPoiQuellaPiuLontana() {
        let stanze = [
            Stanza(nome: "jazz", artisti: [("Coltrane", 4)], generi: [("Jazz", 2)]),
            Stanza(nome: "un po'", artisti: [("Moderat", 1), ("Bonobo", 5)]),
            Stanza(nome: "uguale", artisti: [("Daft Punk", 5), ("Justice", 3)], generi: [("Electro", 3)]),
            Stanza(nome: "stesso genere", artisti: [("Kavinsky", 3)], generi: [("Electro", 2)]),
        ]
        // lo stesso genere pesa più di un artista in comune che nella stanza suona poco e da me pesa poco
        #expect(ordina(stanze, mio: mio) == ["uguale", "stesso genere", "un po'", "jazz"])
        let punti = stanze.map { RoomCloseness.score(mine: mio, room: RoomCloseness.summary(artists: $0.artisti, genres: $0.generi)) }
        #expect(punti[0] == 0)
        #expect(punti[2] > punti[3] && punti[3] > punti[1] && punti[1] > 0)
    }

    @Test func aPariVicinanzaResteLOrdineDelServer() {
        // nessuna in comune: l'ordine del server (più persone, poi le più nuove) resta com'è
        let lontane = [Stanza(nome: "a", artisti: [("X", 1)]), Stanza(nome: "b", artisti: [("Y", 2)]), Stanza(nome: "c", artisti: [])]
        #expect(ordina(lontane, mio: mio) == ["a", "b", "c"])
        // una vicina passa davanti, le altre restano in fila
        let conUna = lontane + [Stanza(nome: "d", artisti: [("Justice", 1)])]
        #expect(ordina(conUna, mio: mio) == ["d", "a", "b", "c"])
    }

    @Test func senzaGustiMieiResteLOrdineDelServer() {
        let stanze = [Stanza(nome: "a", artisti: [("X", 1)]), Stanza(nome: "b", artisti: [("Daft Punk", 2)])]
        #expect(ordina(stanze, mio: nil) == ["a", "b"])
        #expect(ordina(stanze, mio: TasteSummary()) == ["a", "b"])
    }

    @Test func unaStanzaSolaSiConsigliaComunque() {
        #expect(ordina([Stanza(nome: "sola", artisti: [("Nessuno che conosco", 1)])], mio: mio) == ["sola"])
        #expect(ordina([], mio: mio).isEmpty)
    }

    @Test func lArtistaScrittoInUnAltroModoContaLoStesso() {
        let room = RoomCloseness.summary(artists: [("daft punk", 2), ("DAFT PUNK", 1)])
        #expect(room.topArtists.count == 1)
        #expect(RoomCloseness.score(mine: mio, room: room) > 0)
    }
}
