import Foundation
import Testing
@testable import PlayerCloud
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Una rete finta che risponde in fila: la prima risposta alla prima richiesta, e così via (l'ultima si ripete).
final class FilaTransport: HTTPTransport, @unchecked Sendable {
    struct Risposta { var status: Int; var body: String; var headers: [String: String] = [:] }
    private let lock = NSLock()
    private var fila: [Risposta]
    private(set) var richieste: [URLRequest] = []

    init(_ fila: [Risposta]) { self.fila = fila }

    var conteggio: Int { lock.withLock { richieste.count } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let risposta: Risposta = lock.withLock {
            richieste.append(request)
            return fila.count > 1 ? fila.removeFirst() : fila[0]
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: risposta.status, httpVersion: "HTTP/1.1",
                                       headerFields: risposta.headers.merging(["Content-Type": "application/json"]) { a, _ in a })!
        return (Data(risposta.body.utf8), response)
    }
}

/// Attese brevissime: le prove non devono aspettare gli 11 secondi veri.
private let rapida = RetryPolicy(attempts: 3, defaultWait: 0.01, maxWait: 30, serverBackoff: 0.01)
private let paginaLimite = "<html><title>Access denied | wavo.charstudio.app used Cloudflare to restrict access</title></html>"
private let playlistVuota = #"{"playlist":{"id":"11111111-1111-4111-8111-111111111111","name":"x"}}"#

private func client(_ http: FilaTransport, retry: RetryPolicy = rapida) -> APIClient {
    APIClient(baseURL: testBase, identity: testIdentity, transport: http, store: InMemorySessionStore(token: testToken), retry: retry)
}

struct RetryTests {
    @Test func ilLimiteDavantiAlServerÈTroppeRichieste() throws {
        // la pagina del limite della zona non è il JSON del server, ma resta un 429: troppe richieste, da riprovare
        let http = FilaTransport([.init(status: 429, body: paginaLimite)])
        let request = URLRequest(url: testBase)
        let response = HTTPURLResponse(url: request.url!, statusCode: 429, httpVersion: nil, headerFields: [:])!
        let errore = APIError.from(data: Data(paginaLimite.utf8), response: response)
        guard case .rateLimited(nil, let f) = errore else { Issue.record("rateLimited"); return }
        #expect(f.code == "rate_limited")
        #expect(errore.isTransient)
        _ = http
    }

    @Test func dopoIlLimiteSiRiprovaAncheUnaPost() async throws {
        let http = FilaTransport([.init(status: 429, body: paginaLimite), .init(status: 429, body: paginaLimite),
                                  .init(status: 201, body: #"{"items":[]}"#)])
        let c = client(http)
        let aggiunti = try await c.addPlaylistItems(id: "11111111-1111-4111-8111-111111111111", tracks: [])
        #expect(aggiunti.isEmpty)
        #expect(http.conteggio == 3)
    }

    @Test func leAtteseLungheNonSiAspettano() async throws {
        let http = FilaTransport([.init(status: 429, body: #"{"error":"too_many_attempts","message":"Too many attempts."}"#,
                                        headers: ["Retry-After": "900"])])
        await #expect(throws: APIError.self) { _ = try await client(http).me() }
        #expect(http.conteggio == 1)
    }

    @Test func unServerInDifficoltàSiRiprovaSoloSeSiPuòRipetere() async throws {
        let rotto = FilaTransport.Risposta(status: 500, body: #"{"error":"server_error","message":"Internal server error: try again later."}"#)
        // una POST no: potrebbe aver già fatto metà del lavoro
        let post = FilaTransport([rotto, .init(status: 201, body: playlistVuota)])
        await #expect(throws: APIError.self) { _ = try await client(post).createPlaylist(name: "x") }
        #expect(post.conteggio == 1)
        // una GET sì
        let get = FilaTransport([rotto, .init(status: 200, body: #"{"playlists":[],"next_cursor":null}"#)])
        _ = try await client(get).playlists()
        #expect(get.conteggio == 2)
    }

    @Test func diBaseNonSiRiprova() async throws {
        let http = FilaTransport([.init(status: 429, body: paginaLimite), .init(status: 200, body: #"{"playlists":[],"next_cursor":null}"#)])
        do {
            _ = try await client(http, retry: .none).playlists()
            Issue.record("doveva fallire")
        } catch APIError.rateLimited(_, let f) {
            #expect(f.code == "rate_limited")
        }
        #expect(http.conteggio == 1)
    }

    @Test func dopoTroppiTentativiArrivaLErrore() async throws {
        let http = FilaTransport([.init(status: 429, body: paginaLimite)])
        await #expect(throws: APIError.self) { _ = try await client(http).playlists() }
        #expect(http.conteggio == 4)
    }
}

struct BudgetTests {
    @Test func oltreIlPassoSiAspettaIlTurno() async throws {
        let http = FilaTransport([.init(status: 200, body: #"{"playlists":[],"next_cursor":null}"#)])
        let passo = RetryPolicy(attempts: 0, defaultWait: 0, maxWait: 0, serverBackoff: 0, budget: 2, budgetWindow: 0.3)
        let c = APIClient(baseURL: testBase, identity: testIdentity, transport: http, store: InMemorySessionStore(token: testToken), retry: passo)
        let inizio = Date()
        _ = try await c.playlists()
        _ = try await c.playlists()
        #expect(Date().timeIntervalSince(inizio) < 0.2)
        _ = try await c.playlists()
        // la terza parte quando la prima esce dalla finestra
        #expect(Date().timeIntervalSince(inizio) >= 0.28)
        #expect(http.conteggio == 3)
    }
}
