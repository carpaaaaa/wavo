import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PlayerCore
import PlayerModels

/// Le prove sulla rete vera: girano solo con `LIVE=1 swift test --filter Live`, una richiesta o poco più per
/// servizio, una dopo l'altra. Servono a vedere che le risposte vere hanno ancora la forma che ci si aspetta; quello
/// che stampano è da leggere, non solo da vedere verde.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["LIVE"] == "1"), .serialized)
struct LiveSmokeTests {
    private let http = URLSessionHTTPClient()
    /// Un nome qualunque: quello vero lo dà l'app.
    private let identity = ClientIdentity(name: "PlayerCoreSmokeTest", version: "0.1")

    private func note(_ text: String) {
        print("[live] \(text)")
    }

    @Test func deezer() async throws {
        let catalog = DeezerCatalog(http: http, identity: identity)
        let results = try await catalog.search("daft punk get lucky", limit: 3)
        let first = try #require(results.tracks.first)
        note("deezer search: \(results.tracks.count) brani, \(results.albums.count) album, \(results.artists.count) artisti")
        note("deezer primo brano: \(first.title) | \(first.artistLine) | key \(first.key) | isrc \(first.isrc ?? "manca") | \(first.durationMs ?? 0) ms | anteprima \(first.preview != nil) | copertina \(first.artwork?.lastPathComponent ?? "manca")")
        #expect(first.durationMs ?? 0 > 0)
        #expect(first.refs["deezer"] != nil)
        #expect(first.artwork != nil)
        if let preview = first.preview { note("deezer anteprima scaduta: \(PreviewSource.isExpired(preview, at: Date())), con scadenza nell'indirizzo: \(preview.absoluteString.contains("exp="))") }

        let byCode = try await catalog.track(isrc: "USQX91300108")
        note("deezer isrc USQX91300108: \(byCode?.title ?? "niente") | \(byCode?.artistLine ?? "") | album \(byCode?.album?.title ?? "")")
        #expect(byCode?.key == "isrc:USQX91300108")

        let albumID = try #require(byCode?.album?.id)
        let album = try await catalog.album(id: albumID)
        note("deezer album \(albumID): \(album.title), \(album.year ?? 0), \(album.tracks?.count ?? 0) brani su \(album.trackCount ?? 0), tipo \(album.kind ?? "?")")
        #expect(album.tracks?.isEmpty == false)

        let charts = try await catalog.charts()
        note("deezer classifiche: \(charts.tracks.count) brani, \(charts.albums.count) album, \(charts.artists.count) artisti")
        #expect(!charts.tracks.isEmpty)

        let missing = try await catalog.track(isrc: "ZZZZZ0000000")
        note("deezer isrc inesistente: \(missing == nil ? "niente, come atteso" : "ha risposto qualcosa")")
        #expect(missing == nil)
    }

    @Test func itunes() async throws {
        let catalog = ITunesCatalog(http: http, identity: identity)
        let songs = try await catalog.searchTracks("daft punk get lucky", limit: 3)
        let first = try #require(songs.first)
        note("itunes search: \(songs.count) brani; primo: \(first.title) | \(first.artistLine) | key \(first.key) | \(first.durationMs ?? 0) ms | anteprima \(first.preview?.pathExtension ?? "manca") | copertina \(first.artwork?.lastPathComponent ?? "manca")")
        #expect(first.key.hasPrefix("it:"))
        #expect(first.artwork?.absoluteString.contains("600x600bb") == true)
        #expect(first.preview != nil)

        let albumID = try #require(first.album?.id)
        let album = try await catalog.album(id: albumID)
        note("itunes album \(albumID): \(album.title), \(album.year ?? 0), \(album.tracks?.count ?? 0) brani")
        #expect(album.tracks?.isEmpty == false)
    }

    @Test func lrclib() async throws {
        let provider = LRCLIBProvider(http: http, identity: identity)
        let query = LyricsQuery(title: "Get Lucky", artist: "Daft Punk", album: "Random Access Memories", duration: 369)
        let answer = await provider.lookup(query)
        guard case .found(let found) = answer else { Issue.record("lrclib non ha risposto: \(answer)"); return }
        let lyrics = try #require(found.lyrics)
        note("lrclib: voce \(found.provenance.version ?? "?"), durata della voce \(found.provenance.recordDuration ?? 0) s, \(lyrics.lines.count) righe, parole vere \(lyrics.wordTimingIsReal), strofe \(lyrics.stanzaStarts.count), testo senza tempi \(found.plain != nil)")
        note("lrclib prima riga a \(lyrics.lines.first?.start ?? -1) s con \(lyrics.lines.first?.words.count ?? 0) parole")
        #expect(lyrics.lines.count > 10)
        if let guess = DurationOffset.guess(audioDuration: query.duration, lyricsDuration: found.provenance.recordDuration) {
            note("lrclib: l'audio chiesto dura \(guess.difference) s più della voce: correzione proposta \(guess.offsetMs) ms")
        }

        // un brano che non esiste: 404, quindi «non c'è», non «non ha risposto»
        let nothing = await provider.lookup(LyricsQuery(title: "Nessun brano con questo titolo zzqx", artist: "Nessuno zzqx", duration: 100))
        note("lrclib brano inesistente: \(nothing)")
        #expect(nothing == .notFound)
    }

    @Test func ttml() async throws {
        let provider = TTMLLyricsProvider(http: http, identity: identity)
        let query = LyricsQuery(title: "Get Lucky", artist: "Daft Punk", album: "Random Access Memories", duration: 369)
        let url = try #require(provider.url(for: query))
        let (data, response) = try await http.get(url, identity: identity)
        note("ttml: stato \(response.statusCode), limite \(response.value(forHTTPHeaderField: "x-ratelimit-limit") ?? "?"), restano \(response.value(forHTTPHeaderField: "x-ratelimit-remaining") ?? "?"), corpo: \(String(decoding: data.prefix(160), as: UTF8.self))")
        if response.statusCode == 200, let text = (try? JSONDecoder().decode([String: String].self, from: data))?["ttml"] {
            let document = TTML.document(text, trackDuration: query.duration)
            note("ttml letto: \(document?.lyrics.lines.count ?? 0) righe, parole vere \(document?.lyrics.wordTimingIsReal ?? false), voci \(Set(document?.lyrics.lines.compactMap(\.voice) ?? [])), cori \(document?.lyrics.lines.filter { $0.background != nil }.count ?? 0), durata \(document?.duration ?? 0)")
            #expect(document != nil)
        } else {
            // senza chiave il servizio rifiuta i brani che non ha già in memoria: per noi è «niente da qui»
            #expect([401, 403, 404, 429].contains(response.statusCode))
        }
    }

    @Test func audius() async throws {
        let source = AudiusSource(http: http, identity: identity)
        let tracks = try await source.search("lofi", limit: 5)
        let first = try #require(tracks.first)
        note("audius search: \(tracks.count) brani; primo: \(first.title) | \(first.artistLine) | key \(first.key) | \(first.durationMs ?? 0) ms | copertina \(first.artwork != nil)")
        #expect(first.key.hasPrefix("au:"))
        let playable = try #require(try await source.resolve(first))
        note("audius audio: \(playable.url.absoluteString)")
        // l'audio non si scarica: si guarda solo che l'indirizzo risponda (un byte)
        var request = URLRequest(url: playable.url)
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        request.setValue(identity.userAgent, forHTTPHeaderField: "User-Agent")
        let (_, response) = try await http.send(request)
        note("audius audio: stato \(response.statusCode), tipo \(response.value(forHTTPHeaderField: "Content-Type") ?? "?"), da \(response.url?.host ?? "?")")
        #expect([200, 206].contains(response.statusCode))
    }

    @Test func archive() async throws {
        let source = InternetArchiveSource(http: http, identity: identity, settings: .init(maxItems: 2))
        let tracks = try await source.search("kevin macleod netlabel", limit: 4)
        note("archive search: \(tracks.count) brani")
        for track in tracks.prefix(3) {
            note("archive: \(track.title) | \(track.artistLine) | \(track.durationMs ?? 0) ms | \(track.key)")
        }
        let first = try #require(tracks.first)
        #expect(first.key.hasPrefix("ia:"))
        let playable = try #require(try await source.resolve(first))
        note("archive audio: \(playable.url.absoluteString) (\(playable.mime ?? "?"))")
        #expect(playable.url.absoluteString.hasPrefix("https://archive.org/download/"))
    }
}
