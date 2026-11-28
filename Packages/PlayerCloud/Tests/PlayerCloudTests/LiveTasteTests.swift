import Foundation
import Testing
@testable import PlayerCloud
import PlayerModels

// I gusti condivisi contro il server vero, dentro la stessa suite in fila delle altre prove dal vivo (stesse persone,
// stesso interruttore LIVE_SERVER=1).
extension LiveServerTests {
    @Test func gustiCondivisiSoloConGliAmici() async throws {
        let ada = try await world.person("ada")
        let ben = try await world.person("ben")
        let cara = try await world.person("cara")
        try await world.befriend(ada, ben)

        // spenta di base; pubblicare senza accenderla è un errore del server col suo codice
        #expect(try await ada.client.me().user.privacy.shareTaste == false)
        let summary = TasteSummary(topArtists: [.init(name: "Daft Punk", weight: 1), .init(name: "Justice", weight: 0.6)],
                                   topGenres: [.init(name: "Electro", weight: 1)])
        let refused = await Live.apiError { _ = try await ada.client.publishTaste(summary) }
        #expect(refused?.code == "taste_not_shared")

        // accesa insieme alla sintesi: il server la riordina, la arrotonda e mette l'ora
        let on = try await ada.client.setSharingTaste(true, publishing: summary)
        #expect(on.user.privacy.shareTaste)
        #expect(on.user.taste?.topArtists.map(\.name) == ["Daft Punk", "Justice"])
        #expect(on.user.taste?.updatedAt != nil)

        // un amico la vede nel profilo e nell'elenco; chi non è amico no
        #expect(try await ben.client.user(handle: ada.handle).taste?.topGenres.first?.name == "Electro")
        let friends = try await ben.client.allFriendsTaste()
        #expect(friends.first { $0.userID == ada.id }?.taste.topArtists.count == 2)
        #expect(try await cara.client.user(handle: ada.handle).taste == nil)
        #expect(try await cara.client.allFriendsTaste().isEmpty)

        // spenta: sparisce per tutti
        let off = try await ada.client.setSharingTaste(false)
        #expect(!off.user.privacy.shareTaste)
        #expect(off.user.taste == nil)
        #expect(try await ben.client.user(handle: ada.handle).taste == nil)
        #expect(try await ben.client.allFriendsTaste().isEmpty)

        // una sintesi fuori misura è rifiutata (21 artisti)
        _ = try await ada.client.setSharingTaste(true)
        let tooMany = TasteSummary(topArtists: (0..<21).map { .init(name: "Artista \($0)", weight: 0.5) })
        let invalid = await Live.apiError { _ = try await ada.client.publishTaste(tooMany) }
        #expect(invalid?.code == "invalid_taste")
        _ = try await ada.client.setSharingTaste(false)
    }
}
