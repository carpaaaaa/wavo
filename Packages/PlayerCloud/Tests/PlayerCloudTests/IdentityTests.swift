import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PlayerCloud
import PlayerModels

/// L'identità del profilo: le decorazioni della foto con le loro regole, i link letti dall'indirizzo e le anteprime.
@Suite struct IdentityTests {
    private let http = FakeTransport()

    private func badge(_ id: BadgeID, tier: Int? = nil, season: String? = nil) -> Badge {
        Badge(id: id, awardedAt: ServerTime(milliseconds: 1_795_769_579_284), season: season, rank: season == nil ? nil : 1, tier: tier)
    }

    // MARK: Decorazioni

    @Test func anelloVecchioSenzaDecorazioneSiLeggeEResta() throws {
        let old = try JSONDecoder().decode(AvatarRing.self, from: Data(##"{"color":"#FF8800","style":"solid"}"##.utf8))
        #expect(old == AvatarRing(color: "#FF8800", style: .solid))
        #expect(old.decoration == nil)
        // Senza decorazione il campo non parte: il server di prima non lo conosce.
        #expect(String(decoding: try Coding.encoder().encode(old), as: UTF8.self).contains("decoration") == false)
    }

    @Test func anelloConDecorazioneVaEVieneDalServer() throws {
        let ring = AvatarRing(color: "#3300FF", style: .none, decoration: .beads)
        let sent = try JSONDecoder().decode(JSONValue.self, from: Coding.encoder().encode(ring))
        #expect(sent == .object(["color": .string("#3300FF"), "style": .string("none"), "decoration": .string("beads")]))
        let back = try JSONDecoder().decode(AvatarRing.self, from: Coding.encoder().encode(ring))
        #expect(back == ring)
        // Una decorazione di un server più nuovo resta com'è scritta, e per questo client è chiusa.
        let future = try JSONDecoder().decode(AvatarRing.self, from: Data(##"{"color":"#FFFFFF","style":"solid","decoration":"comet"}"##.utf8))
        #expect(future.decoration == AvatarDecoration(rawValue: "comet"))
        #expect(future.decoration?.isKnown == false)
        #expect(future.decoration?.isUnlocked(by: [badge(.founder)]) == false)
    }

    @Test func modificaDelProfiloMandaLaDecorazione() async throws {
        try http.on("PATCH", "/v1/me", fixture: "me")
        let client = makeClient(http, token: testToken)
        _ = try await client.updateProfile(ProfilePatch(avatarRing: .set(AvatarRing(color: "#FF8800", style: .solid, decoration: .stitch))))
        let ring = try body(try #require(http.last))["avatar_ring"]
        #expect(ring == .object(["color": .string("#FF8800"), "style": .string("solid"), "decoration": .string("stitch")]))
    }

    @Test func leRegoleDiSbloccoCombaciano() {
        #expect(AvatarDecoration.catalogue.map(\.rawValue) == ["stitch", "beads", "dial", "grooves", "seal", "rays", "spectrum", "laurel", "crown", "gems", "orbit"])
        #expect(AvatarDecoration.catalogue.allSatisfy { $0.isKnown })
        for libera in [AvatarDecoration.stitch, .beads, .dial, .grooves] {
            #expect(libera.isFree)
            #expect(libera.isUnlocked(by: []))
        }
        #expect(AvatarDecoration.seal.isUnlocked(by: []) == false)
        #expect(AvatarDecoration.seal.isUnlocked(by: [badge(.earlySupporter)]))
        #expect(AvatarDecoration.seal.isUnlocked(by: [badge(.contributor)]))
        #expect(AvatarDecoration.seal.isUnlocked(by: [badge(.mover)]) == false)
        #expect(AvatarDecoration.rays.isUnlocked(by: [badge(.streak30)]))
        #expect(AvatarDecoration.spectrum.isUnlocked(by: [badge(.minutes10k)]))
        #expect(AvatarDecoration.laurel.isUnlocked(by: [badge(.seasonTop10, season: "2026-09")]))
        #expect(AvatarDecoration.crown.isUnlocked(by: [badge(.seasonPodium, season: "2026-09")]) == false)
        #expect(AvatarDecoration.crown.isUnlocked(by: [badge(.seasonChampion, season: "2026-10")]))
        #expect(AvatarDecoration.gems.isUnlocked(by: [badge(.supporter)]))
        #expect(AvatarDecoration.gems.isUnlocked(by: [badge(.member, tier: 1)]))
        // orbit: member dal livello 2; un member senza livello vale 1
        #expect(AvatarDecoration.orbit.isUnlocked(by: [badge(.member, tier: 1)]) == false)
        #expect(AvatarDecoration.orbit.isUnlocked(by: [badge(.member)]) == false)
        #expect(AvatarDecoration.orbit.isUnlocked(by: [badge(.member, tier: 2)]))
        #expect(AvatarDecoration.orbit.isUnlocked(by: [badge(.member, tier: 3)]))
        #expect(AvatarDecoration.orbit.isUnlocked(by: [badge(.supporter)]) == false)
    }

    /// Le regole stanno anche sul server (`server/src/decorations.js`): se la copia del repo c'è, le due liste devono
    /// dire la stessa cosa. Se qualcuno cambia una sola delle due, questa prova cade.
    @Test func leRegoleSonoQuelleDelServer() throws {
        var url = URL(fileURLWithPath: #filePath)
        // il file, PlayerCloudTests, Tests, PlayerCloud, Packages: la radice del repo
        for _ in 0..<5 { url.deleteLastPathComponent() }
        let file = url.appendingPathComponent("server/src/decorations.js")
        guard let source = try? String(contentsOf: file, encoding: .utf8) else { return }
        let rows = source.split(separator: "\n").filter { $0.contains("{ id: '") && $0.contains("needs:") }
        #expect(rows.count == AvatarDecoration.catalogue.count)
        for (row, decoration) in zip(rows, AvatarDecoration.catalogue) {
            let id = row.split(separator: "'")[1]
            #expect(String(id) == decoration.rawValue)
            let needs = row.contains("needs: null") ? [] : row.split(separator: "[")[1].split(separator: "]")[0].split(separator: ",")
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " '")) }
            let ours = decoration.needs.map { $0.badge.rawValue + ($0.minimumTier.map { ":\($0)" } ?? "") }
            #expect(needs == ours, "\(decoration.rawValue)")
        }
    }

    // MARK: Anteprime

    @Test func anteprimaDiUnLink() async throws {
        http.on("GET", "/v1/users/ada/link-preview", json: """
        {"preview":{"provider":"youtube","type":"video","url":"https://www.youtube.com/watch?v=dQw4w9WgXcQ",
         "title":"Never Gonna Give You Up","author":"Rick Astley","thumbnail":"https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg","nuovo":1}}
        """)
        let client = makeClient(http, token: testToken)
        let preview = try #require(try await client.linkPreview(handle: "@Ada", url: "https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=1"))
        #expect(preview.provider == .youtube)
        #expect(preview.type == "video")
        #expect(preview.title == "Never Gonna Give You Up")
        #expect(preview.author == "Rick Astley")
        #expect(preview.thumbnail == URL(string: "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg"))
        let request = try #require(http.last)
        #expect(request.httpMethod == "GET")
        #expect(FakeTransport.path(of: request) == "/v1/users/ada/link-preview")
        // L'indirizzo del link sta in un parametro solo, codificato: il suo `&` non diventa un altro parametro.
        #expect(FakeTransport.query(of: request) == ["url": "https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=1"])
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(testToken)")
    }

    @Test func senzaAnteprimaESenzaMiniatura() async throws {
        http.on("GET", "/v1/users/ada/link-preview", json: #"{"preview":null}"#)
        let client = makeClient(http, token: testToken)
        #expect(try await client.linkPreview(handle: "ada", url: "https://instagram.com/ada") == nil)

        let partial = try JSONDecoder().decode(LinkPreview.self, from: Data(#"{"provider":"spotify","type":"track","url":"https://open.spotify.com/track/x","title":"Un brano","author":null,"thumbnail":"non un indirizzo"}"#.utf8))
        #expect(partial.title == "Un brano")
        #expect(partial.author == nil)
        #expect(partial.provider == .spotify)
        let unknown = try JSONDecoder().decode(LinkPreview.self, from: Data(#"{"provider":"bandcamp","type":"album","title":"Un disco"}"#.utf8))
        #expect(unknown.provider.rawValue == "bandcamp")
    }

    @Test func erroriDellaRottaDiAnteprima() async throws {
        let client = makeClient(http, token: testToken)
        http.on("GET", "/v1/users/ada/link-preview", status: 404, json: #"{"error":"not_found","message":"This link is not on that profile."}"#)
        await #expect(throws: APIError.self) { _ = try await client.linkPreview(handle: "ada", url: "https://example.com") }
        http.on("GET", "/v1/users/bob/link-preview", status: 429, json: #"{"error":"rate_limited","message":"Too many requests: try again shortly."}"#, headers: ["Retry-After": "30"])
        do { _ = try await client.linkPreview(handle: "bob", url: "https://example.com") } catch let error as APIError {
            if case .rateLimited(let wait, _) = error { #expect(wait == 30) } else { Issue.record("atteso rateLimited, arrivato \(error)") }
        }
    }

    // MARK: Link letti dall'indirizzo

    private func display(_ text: String) -> LinkDisplay { LinkInfo.describe(URL(string: text)!) }

    @Test func laPiattaformaSiVedeDallIndirizzo() {
        let table: [(String, LinkPlatform)] = [
            ("https://instagram.com/carpa", .instagram), ("https://www.instagram.com/carpa/", .instagram), ("https://tiktok.com/@carpa", .tiktok),
            ("https://youtu.be/dQw4w9WgXcQ", .youtube), ("https://music.youtube.com/watch?v=dQw4w9WgXcQ", .youtube), ("https://x.com/carpa", .x),
            ("https://twitter.com/carpa", .x), ("https://twitch.tv/carpa", .twitch), ("https://discord.gg/abc", .discord), ("https://discord.com/invite/abc", .discord),
            ("https://github.com/carpa", .github), ("https://soundcloud.com/carpa", .soundcloud), ("https://open.spotify.com/artist/x", .spotify),
            ("https://carpa.dev/blog", .website), ("https://example.com", .website),
            // Somigliare non basta: né un nome più lungo, né l'host dentro un altro.
            ("https://notinstagram.com/carpa", .website), ("https://instagram.com.evil.example/carpa", .website), ("https://example.com/instagram.com/carpa", .website),
            ("https://youtube.com.evil.example/watch?v=dQw4w9WgXcQ", .website), ("https://fakex.com/carpa", .website),
        ]
        for (text, platform) in table { #expect(LinkInfo.platform(of: URL(string: text)!) == platform, "\(text)") }
        #expect(LinkPlatform.github.linkKind == .github)
        #expect(LinkPlatform.website.linkKind == .website)
    }

    @Test func ilTestoSullaPillola() {
        let table: [(String, String, String?)] = [
            ("https://instagram.com/carpa", "@carpa", "@carpa"), ("https://www.instagram.com/p/Cx1/", "Instagram", nil), ("https://instagram.com/reel/abc", "Instagram", nil),
            ("https://tiktok.com/@carpa.music", "@carpa.music", "@carpa.music"), ("https://tiktok.com/discover", "TikTok", nil),
            ("https://x.com/carpa", "@carpa", "@carpa"), ("https://x.com/i/status/1", "X", nil), ("https://twitter.com/home", "X", nil),
            ("https://twitch.tv/carpa", "@carpa", "@carpa"), ("https://twitch.tv/directory", "Twitch", nil),
            ("https://github.com/carpaaaaa", "@carpaaaaa", "@carpaaaaa"), ("https://github.com/carpaaaaa/wavo", "carpaaaaa/wavo", "carpaaaaa/wavo"), ("https://github.com/settings/profile", "GitHub", nil),
            ("https://discord.gg/abcdef", "Discord server", nil), ("https://discord.com/invite/abc", "Discord server", nil),
            ("https://www.youtube.com/@RickAstleyYT", "@RickAstleyYT", "@RickAstleyYT"), ("https://www.youtube.com/watch?v=dQw4w9WgXcQ", "YouTube video", nil),
            ("https://youtu.be/dQw4w9WgXcQ", "YouTube video", nil), ("https://www.youtube.com/playlist?list=PLrAXtmErZgOeiKm4sgNOknGvNjby9efdf", "YouTube playlist", nil),
            ("https://www.youtube.com/channel/UCuAXFkgsw1L7xaCfnd5JJOw", "YouTube channel", nil),
            ("https://open.spotify.com/track/4cOdK2wGLETKBW3PvgPWqT", "Spotify track", nil), ("https://open.spotify.com/intl-it/album/1DFixLWuPkv3KT3TnV35m3", "Spotify album", nil),
            ("https://open.spotify.com/show/4rOoJ6Egrf8K2IrywzwOMk", "Spotify podcast", nil),
            ("https://soundcloud.com/forss", "@forss", "@forss"), ("https://soundcloud.com/forss/flickermood", "Flickermood", nil), ("https://soundcloud.com/forss/sets/soulhack", "Soulhack", nil),
            ("https://www.example.com/blog/post", "example.com", nil), ("https://carpa.dev", "carpa.dev", nil),
        ]
        for (text, expected, handle) in table {
            let shown = display(text)
            #expect(shown.text == expected, "\(text)")
            #expect(shown.handle == handle, "\(text)")
        }
        #expect(display("https://www.example.com/x").host == "example.com")
    }

    @Test func quandoCeUnAnteprimaRicca() {
        for text in ["https://www.youtube.com/watch?v=dQw4w9WgXcQ", "https://youtu.be/dQw4w9WgXcQ", "https://www.youtube.com/shorts/dQw4w9WgXcQ",
                     "https://www.youtube.com/playlist?list=PLrAXtmErZgOeiKm4sgNOknGvNjby9efdf", "https://open.spotify.com/track/4cOdK2wGLETKBW3PvgPWqT",
                     "https://open.spotify.com/intl-it/album/1DFixLWuPkv3KT3TnV35m3", "https://soundcloud.com/forss/flickermood", "https://soundcloud.com/forss/sets/soulhack",
                     "https://soundcloud.com/forss"] {
            #expect(LinkInfo.canPreview(URL(string: text)!), "\(text)")
        }
        for text in ["https://www.youtube.com/@RickAstleyYT", "https://www.youtube.com/watch?v=corto", "https://open.spotify.com/user/someone",
                     "https://open.spotify.com/track/corto", "https://instagram.com/carpa", "https://example.com/https://youtu.be/dQw4w9WgXcQ",
                     "https://soundcloud.com/forss/albums/x", "https://github.com/carpaaaaa"] {
            #expect(LinkInfo.canPreview(URL(string: text)!) == false, "\(text)")
        }
    }
}
