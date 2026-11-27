import Foundation
import PlayerModels
@testable import PlayerImport
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// I file di prova, copiati accanto ai test.
enum Fixture {
    static func url(_ path: String) -> URL {
        (Bundle.module.resourceURL ?? URL(fileURLWithPath: ".")).appendingPathComponent("Fixtures").appendingPathComponent(path)
    }

    static func data(_ path: String) throws -> Data {
        try Data(contentsOf: url(path))
    }

    static func text(_ path: String) throws -> String {
        String(decoding: try data(path), as: UTF8.self)
    }

    static func file(_ path: String) throws -> ImportFile {
        ImportFile(name: url(path).lastPathComponent, data: try data(path))
    }
}

let testIdentity = ClientIdentity(name: "TestPlayer", version: "0.1", homepage: URL(string: "https://example.invalid"))

/// Una rete finta: a ogni indirizzo le sue risposte, in ordine; l'ultima resta buona per le richieste dopo.
/// Un indirizzo non previsto risponde 404, così un test non esce mai davvero in rete.
final class FakeHTTP: HTTPClient, @unchecked Sendable {
    struct Reply {
        var status = 200
        var headers: [String: String] = [:]
        var body = Data()
        var finalURL: URL?

        static func json(_ text: String, status: Int = 200, headers: [String: String] = [:]) -> Reply {
            Reply(status: status, headers: headers, body: Data(text.utf8))
        }
    }

    private let lock = NSLock()
    private var queues: [String: [Reply]] = [:]
    private var log: [URLRequest] = []

    func on(_ url: String, _ replies: Reply...) {
        lock.withLock { queues[url, default: []] += replies }
    }

    func on(_ url: String, fixture: String) throws {
        let body = try Fixture.data(fixture)
        on(url, Reply(body: body))
    }

    var requests: [URLRequest] { lock.withLock { log } }
    var urls: [String] { requests.compactMap { $0.url?.absoluteString } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url ?? URL(fileURLWithPath: "/")
        let reply: Reply? = lock.withLock {
            log.append(request)
            guard var queue = queues[url.absoluteString], let first = queue.first else { return nil }
            if queue.count > 1 {
                queue.removeFirst()
                queues[url.absoluteString] = queue
            }
            return first
        }
        let status = reply?.status ?? 404
        guard let response = HTTPURLResponse(url: reply?.finalURL ?? url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: reply?.headers ?? [:]) else {
            throw ImportError.transport("could not build a response")
        }
        return (reply?.body ?? Data(), response)
    }
}

/// Un orologio che non aspetta: dormire fa solo avanzare il tempo, e si ricorda quanto.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time: TimeInterval = 1000
    private var naps: [TimeInterval] = []

    var sleeps: [TimeInterval] { lock.withLock { naps } }
    var now: TimeInterval { lock.withLock { time } }

    var clock: ImportClock {
        ImportClock(now: { self.now }, sleep: { seconds in
            self.lock.withLock {
                self.naps.append(seconds)
                self.time += seconds
            }
        })
    }
}

/// Un permesso finto che conta quante volte gli si chiede di rinnovarsi.
actor FakeTokens: SpotifyTokenSource {
    private(set) var refreshes = 0
    private var current = "token-1"

    func accessToken(forceRefresh: Bool) async throws -> String {
        if forceRefresh {
            refreshes += 1
            current = "token-\(refreshes + 1)"
        }
        return current
    }
}

extension Track {
    /// Un brano di catalogo per i test.
    static func make(_ title: String, _ artist: String, ms: Int? = nil, isrc: String? = nil, album: String? = nil, id: String) -> Track {
        Track(key: isrc.map(TrackKey.isrc) ?? TrackKey.provider("dz", id), title: title, artists: [ArtistRef(name: artist)],
              album: album.map { AlbumRef(title: $0) }, durationMs: ms, isrc: isrc, refs: ["deezer": id])
    }
}
