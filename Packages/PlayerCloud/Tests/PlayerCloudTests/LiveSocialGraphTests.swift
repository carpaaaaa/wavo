import Foundation
import Testing
@testable import PlayerCloud
import PlayerModels

// Chi segue chi, le reazioni e il registro delle playlist contro il server vero, dentro la stessa suite in fila delle
// altre prove dal vivo (stesso interruttore LIVE_SERVER=1; LIVE_SERVER_URL per un server su un'altra porta).
extension LiveServerTests {
    @Test func seguireReagireERegistro() async throws {
        let ivo = try await world.person("ivo")
        let lea = try await world.person("lea")
        let max = try await world.person("max")

        // Seguire: i numeri, cosa siamo, le due liste e la notifica che si somma.
        try await ivo.client.follow(handle: lea.handle)
        try await max.client.follow(handle: lea.handle)
        try await ivo.client.follow(handle: lea.handle)
        let seen = try await ivo.client.user(handle: lea.handle)
        #expect(seen.followers == 2)
        #expect(seen.follow == FollowState(following: true, followsYou: false, canFollow: true))
        #expect(seen.relation == .none, "seguire non è amicizia")
        let followers = try await lea.client.followers(handle: lea.handle)
        #expect(followers.items.map(\.handle) == [max.handle, ivo.handle])
        #expect(try await ivo.client.followers(handle: lea.handle).items.first?.following == false)
        #expect(try await ivo.client.following(handle: ivo.handle).items.map(\.handle) == [lea.handle])
        #expect(try await lea.client.me().counts.followers == 2)
        let pulse = try await lea.client.pulse()
        #expect(pulse.supportsSocial)
        let follow = try #require(pulse.notifications.items.first { $0.kind == .follow })
        #expect(follow.payload == .follow(count: 2))
        #expect(follow.from?.handle == max.handle)
        try await max.client.unfollow(handle: lea.handle)
        #expect(try await lea.client.pulse().notifications.items.first { $0.kind == .follow }?.payload == .follow(count: 1))

        // Chi chiude i follower: i nuovi non entrano, chi c'è resta.
        _ = try await lea.client.updateProfile(ProfilePatch(privacy: PrivacyPatch(followPolicy: .nobody)))
        let refused = await Live.apiError { try await max.client.follow(handle: lea.handle) }
        #expect(refused?.code == "follows_closed")
        _ = try await lea.client.updateProfile(ProfilePatch(privacy: PrivacyPatch(followPolicy: .everyone)))

        // Reazioni: lea ascolta, ivo (suo amico) reagisce; max, che non lo è, riceve un 404 e basta.
        try await world.befriend(ivo, lea)
        let track = song(77)
        try await lea.client.putPresence(track: track, positionMs: 1000, playing: true)
        let entry = try #require(try await ivo.client.friendsActivity().first { $0.user.id == lea.id })
        #expect(entry.myReaction == nil)
        #expect(entry.canReact)
        #expect(try await ivo.client.react(handle: lea.handle, trackKey: track.key, with: .fire) == .fire)
        #expect(try await ivo.client.friendsActivity().first { $0.user.id == lea.id }?.myReaction == .fire)
        let denied = await Live.apiError { try await max.client.react(handle: lea.handle, trackKey: track.key, with: .fire) }
        guard case .notFound = denied else {
            Issue.record("doveva essere un notFound, è \(Self.caseName(denied))")
            return
        }
        #expect(try await lea.client.pulse().reactions == ReceivedReactions(trackKey: track.key, counts: [.fire: 1], total: 1))
        try await ivo.client.react(handle: lea.handle, trackKey: track.key, with: .love)
        let reaction = try #require(try await lea.client.notifications().items.first { $0.kind == .songReaction })
        #expect(reaction.payload == .songReaction(trackKey: track.key, title: track.title, artist: "Artista di prova", count: 1, reactions: [.love: 1]))
        try await ivo.client.removeReaction(handle: lea.handle, trackKey: track.key)
        #expect(try await lea.client.pulse().reactions?.counts == [:])
        #expect(try await lea.client.notifications().items.first { $0.kind == .songReaction } == nil)

        // Il registro di una playlist a più mani: solo proprietario e collaboratori.
        let playlist = try await lea.client.createPlaylist(name: "Insieme", visibility: .public, collaborative: true)
        try await lea.client.addPlaylistCollaborator(id: playlist.id, userID: ivo.id)
        _ = try await ivo.client.addPlaylistItems(id: playlist.id, tracks: [song(78), song(79)])
        let log = try await lea.client.playlistActivity(id: playlist.id)
        #expect(log.items.map(\.kind) == [.add, .join])
        #expect(log.items.first?.count == 2)
        #expect(log.items.first?.user?.handle == ivo.handle)
        #expect(log.items.last?.target?.handle == ivo.handle)
        #expect(try await ivo.client.playlistActivity(id: playlist.id).items.count == 2)
        let forbidden = await Live.apiError { _ = try await max.client.playlistActivity(id: playlist.id) }
        guard case .forbidden = forbidden else {
            Issue.record("doveva essere un forbidden, è \(Self.caseName(forbidden))")
            return
        }
        try await lea.client.deletePlaylist(id: playlist.id)

        // Smettere: i numeri tornano a zero.
        try await ivo.client.unfollow(handle: lea.handle)
        #expect(try await lea.client.me().counts.followers == 0)
        try await lea.client.clearPresence()
    }
}
