import Foundation
import Testing
@testable import PlayerCloud
import PlayerModels

// La scoperta delle playlist pubbliche contro il server vero, dentro la stessa suite in fila delle altre prove dal
// vivo (stesse persone, stesso interruttore LIVE_SERVER=1).
extension LiveServerTests {
    @Test func scopertaDellePlaylistPubbliche() async throws {
        let ada = try await world.person("ada")
        let ben = try await world.person("ben")
        let cara = try await world.person("cara")
        // una parola che vale solo per questo giro: il server può avere playlist di giri precedenti
        let word = "scoperta\(world.suffix)"

        let night = try await ben.client.createPlaylist(name: "Notte \(word)", description: "Per tornare a casa", visibility: .public)
        let quiet = try await ben.client.createPlaylist(name: "Domenica", description: "Lente, \(word.uppercased())", visibility: .public)
        let hidden = try await ben.client.createPlaylist(name: "Col link \(word)", visibility: .link)
        _ = try await ben.client.addPlaylistItems(id: night.id, tracks: [
            Track(key: "isrc:LV\(world.suffix)900", title: "Senza figura", artists: [ArtistRef(name: "Artista di prova")]),
            Track(key: "isrc:LV\(world.suffix)901", title: "Con figura", artists: [ArtistRef(name: "Artista di prova")],
                  artwork: URL(string: "https://cdn.example.com/notte.jpg")),
        ])

        // Per nome e per descrizione, senza maiuscole; quella col link no. Chi la segue la sposta in cima.
        try await cara.client.followPlaylist(id: quiet.id)
        let found = try await ada.client.searchPlaylists(word)
        #expect(found.items.map(\.id) == [quiet.id, night.id])
        #expect(!found.items.contains { $0.id == hidden.id })
        #expect(found.items.first?.followers == 1)
        #expect(found.items.first?.role == .viewer)
        #expect(found.items.last?.artwork == URL(string: "https://cdn.example.com/notte.jpg"))
        #expect(found.items.last?.itemCount == 2)
        #expect(try await cara.client.searchPlaylists(word).items.first?.role == .follower)
        #expect(try await ben.client.searchPlaylists(word).items.allSatisfy { $0.role == .owner })
        #expect(try await ada.client.searchPlaylists("s").items.isEmpty)

        // A pagine di uno: stesso ordine, poi basta.
        let all = try await Pagination.collect { cursor in try await ada.client.searchPlaylists(word, cursor: cursor, limit: 1) }
        #expect(all.map(\.id) == [quiet.id, night.id])

        // Le più seguite degli altri: per ada c'è «Domenica» (un brano serve: senza non entra), per ben no.
        _ = try await ben.client.addPlaylistItems(id: quiet.id, tracks: [Track(key: "isrc:LV\(world.suffix)902", title: "Lenta",
                                                                              artists: [ArtistRef(name: "Artista di prova")])])
        let popular = try await Pagination.collect(maxItems: 500) { cursor in try await ada.client.popularPlaylists(cursor: cursor, limit: 50) }
        #expect(popular.contains { $0.id == quiet.id })
        let popularForBen = try await Pagination.collect(maxItems: 500) { cursor in try await ben.client.popularPlaylists(cursor: cursor, limit: 50) }
        #expect(!popularForBen.contains { $0.owner.id == ben.id })

        // Chi non mostra le playlist sul profilo non si trova più (tranne da sé).
        _ = try await ben.client.updateProfile(ProfilePatch(privacy: PrivacyPatch(showPlaylists: false)))
        #expect(try await ada.client.searchPlaylists(word).items.isEmpty)
        #expect(try await ben.client.searchPlaylists(word).items.count == 2)
        _ = try await ben.client.updateProfile(ProfilePatch(privacy: PrivacyPatch(showPlaylists: true)))

        for id in [night.id, quiet.id, hidden.id] { try await ben.client.deletePlaylist(id: id) }
        #expect(try await ada.client.searchPlaylists(word).items.isEmpty)
    }
}
