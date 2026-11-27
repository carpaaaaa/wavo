import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PlayerCloud
import PlayerModels

/// Chi siamo nelle prove: un nome qualunque, per vedere che arriva nelle intestazioni.
let testIdentity = ClientIdentity(name: "ProvaLettore", version: "1.2")
let testBase = URL(string: "https://server.test")!

enum FixtureError: Error { case missing(String) }

/// Una risposta vera del server (presa da un server locale e accorciata) salvata in `Fixtures`.
func fixture(_ name: String) throws -> Data {
    guard let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures") else {
        throw FixtureError.missing(name)
    }
    return try Data(contentsOf: url)
}

func decodeFixture<T: Decodable>(_ name: String, as type: T.Type = T.self) throws -> T {
    try JSONDecoder().decode(type, from: fixture(name))
}

/// Una cartella vuota solo per questa prova.
func temporaryDirectory() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("PlayerCloudTests-\(UUID().uuidString)", isDirectory: true)
}

/// Aspetta che una condizione diventi vera, guardando spesso. Le prove con attori e orologi finti non sanno in che
/// ordine girano i lavori: sanno solo che cosa deve succedere.
func until(_ what: String = "condizione", timeout: TimeInterval = 5, _ condition: @Sendable () async -> Bool,
           sourceLocation: SourceLocation = #_sourceLocation) async {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await condition() { return }
        try? await Task.sleep(nanoseconds: 2_000_000)
    }
    Issue.record("non è mai successo: \(what)", sourceLocation: sourceLocation)
}

/// Un momento vero di pausa, per le prove che controllano che qualcosa NON succeda.
func settle(_ seconds: TimeInterval = 0.05) async {
    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
}

func track(_ n: Int, durationMs: Int? = 180_000) -> Track {
    Track(key: "isrc:TEST\(String(format: "%08d", n))", title: "Brano \(n)", artists: [ArtistRef(name: "Artista di prova")],
          album: AlbumRef(title: "Album di prova"), durationMs: durationMs)
}

/// Il corpo JSON di una richiesta, come valore generico.
func body(_ request: URLRequest) throws -> JSONValue {
    try JSONDecoder().decode(JSONValue.self, from: request.httpBody ?? Data("null".utf8))
}

// MARK: - Rete finta

/// Una rete finta: a ogni metodo e percorso le sue risposte, in ordine (l'ultima si ripete). Tiene quello che le
/// viene chiesto.
final class FakeTransport: HTTPTransport, @unchecked Sendable {
    struct Reply: Sendable {
        var status = 200
        var body = Data("{}".utf8)
        var headers: [String: String] = ["Content-Type": "application/json; charset=utf-8"]
        var error: URLError.Code?
    }

    private let lock = NSLock()
    private var routes: [String: [Reply]] = [:]
    /// Le rotte la cui unica risposta rimasta è già stata data (e si sta ripetendo).
    private var repeating: Set<String> = []
    private var log: [URLRequest] = []
    private var stamps: [Date] = []
    private let clock: ManualClock?

    /// - Parameter clock: se dato, di ogni richiesta resta anche l'ora (finta) in cui è partita.
    init(clock: ManualClock? = nil) {
        self.clock = clock
    }

    /// L'ora di ogni richiesta, se c'è un orologio.
    var times: [Date] {
        lock.lock()
        defer { lock.unlock() }
        return stamps
    }

    private func add(_ method: String, _ path: String, _ reply: Reply) {
        lock.lock()
        let key = "\(method) \(path)"
        // Una risposta aggiunta dopo che l'ultima si stava già ripetendo prende il suo posto.
        if repeating.remove(key) != nil { routes[key] = [] }
        routes[key, default: []].append(reply)
        lock.unlock()
    }

    func on(_ method: String, _ path: String, status: Int = 200, json: String = "{}", headers: [String: String] = [:]) {
        var reply = Reply(status: status, body: Data(json.utf8))
        reply.headers.merge(headers) { _, new in new }
        add(method, path, reply)
    }

    func on(_ method: String, _ path: String, status: Int = 200, fixture name: String) throws {
        add(method, path, Reply(status: status, body: try fixture(name)))
    }

    func on(_ method: String, _ path: String, status: Int = 200, data: Data, contentType: String) {
        add(method, path, Reply(status: status, body: data, headers: ["Content-Type": contentType]))
    }

    /// Come se la rete non ci fosse.
    func fail(_ method: String, _ path: String, _ code: URLError.Code = .notConnectedToInternet) {
        add(method, path, Reply(error: code))
    }

    var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return log
    }

    func requests(_ method: String, _ path: String) -> [URLRequest] {
        requests.filter { $0.httpMethod == method && Self.path(of: $0) == path }
    }

    func count(_ method: String, _ path: String) -> Int { requests(method, path).count }

    var last: URLRequest? { requests.last }

    /// Il percorso com'è scritto nell'indirizzo, ancora codificato.
    static func path(of request: URLRequest) -> String {
        request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.percentEncodedPath } ?? ""
    }

    static func query(of request: URLRequest) -> [String: String] {
        let items = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }) { first, _ in first }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let reply: Reply = {
            lock.lock()
            defer { lock.unlock() }
            log.append(request)
            if let clock { stamps.append(clock.now()) }
            let key = "\(request.httpMethod ?? "GET") \(Self.path(of: request))"
            guard var replies = routes[key], !replies.isEmpty else {
                return Reply(status: 404, body: Data(#"{"error":"not_found","message":"Not found."}"#.utf8))
            }
            if replies.count > 1 {
                let reply = replies.removeFirst()
                routes[key] = replies
                return reply
            }
            repeating.insert(key)
            return replies[0]
        }()
        if let code = reply.error { throw URLError(code) }
        guard let url = request.url, let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers) else {
            throw URLError(.badServerResponse)
        }
        return (reply.body, response)
    }
}

/// Un client con la rete finta e, se serve, già una sessione.
func makeClient(_ transport: FakeTransport, token: String? = nil, store: (any SessionStore)? = nil) -> APIClient {
    APIClient(baseURL: testBase, identity: testIdentity, transport: transport, store: store ?? InMemorySessionStore(token: token))
}

let testToken = "ses_abcdefghijklmnopqrstuvwxyz234567abcdefgh"

// MARK: - Orologio finto

/// Un orologio che va avanti solo quando la prova lo sposta. Chi «dorme» resta fermo finché il tempo non passa la
/// sua sveglia.
final class ManualClock: CloudClock, @unchecked Sendable {
    private struct Sleeper {
        var deadline: Date
        var continuation: CheckedContinuation<Void, Error>
    }

    private let lock = NSLock()
    private var current: Date
    private var sleepers: [UUID: Sleeper] = [:]
    private var cancelled: Set<UUID> = []
    private var naps: [TimeInterval] = []

    init(_ start: TimeInterval = 1_800_000_000) {
        current = Date(timeIntervalSince1970: start)
    }

    func now() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    func sleep(for seconds: TimeInterval) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                self.park(id, seconds, continuation)
            }
        } onCancel: {
            self.cancel(id)
        }
    }

    private func park(_ id: UUID, _ seconds: TimeInterval, _ continuation: CheckedContinuation<Void, Error>) {
        lock.lock()
        naps.append(seconds)
        if cancelled.remove(id) != nil {
            lock.unlock()
            continuation.resume(throwing: CancellationError())
        } else if seconds <= 0 {
            lock.unlock()
            continuation.resume()
        } else {
            sleepers[id] = Sleeper(deadline: current.addingTimeInterval(seconds), continuation: continuation)
            lock.unlock()
        }
    }

    private func cancel(_ id: UUID) {
        lock.lock()
        let sleeper = sleepers.removeValue(forKey: id)
        if sleeper == nil { cancelled.insert(id) }
        lock.unlock()
        sleeper?.continuation.resume(throwing: CancellationError())
    }

    /// Sposta il tempo in avanti e sveglia chi doveva svegliarsi.
    func advance(by seconds: TimeInterval) {
        lock.lock()
        current = current.addingTimeInterval(seconds)
        let due = sleepers.filter { $0.value.deadline <= current }
        for id in due.keys { sleepers[id] = nil }
        lock.unlock()
        for sleeper in due.values.sorted(by: { $0.deadline < $1.deadline }) { sleeper.continuation.resume() }
    }

    /// Quanti stanno dormendo adesso.
    var sleeperCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return sleepers.count
    }

    /// Fra quanti secondi suonano le sveglie di chi dorme, dalla più vicina.
    var alarms: [TimeInterval] {
        lock.lock()
        defer { lock.unlock() }
        return sleepers.values.map { ($0.deadline.timeIntervalSince(current) * 1000).rounded() / 1000 }.sorted()
    }

    /// Tutte le attese chieste finora, in ordine.
    var requested: [TimeInterval] {
        lock.lock()
        defer { lock.unlock() }
        return naps
    }
}

// MARK: - Socket finto

/// Un WebSocket finto: la prova ci spinge dentro i messaggi del server e legge quelli che il client manda.
final class FakeSocket: SocketConnection, @unchecked Sendable {
    private let lock = NSLock()
    private var inbox: [Result<String, Error>] = []
    private var waiter: CheckedContinuation<String, Error>?
    private var outbox: [String] = []
    private var closing: SocketClose?
    private var sendError: Error?

    /// Un messaggio dal server.
    func push(_ text: String) { deliver(.success(text)) }

    func push(fixtureMessage message: JSONValue) throws {
        push(String(decoding: try JSONEncoder().encode(message), as: UTF8.self))
    }

    /// Il server chiude, o la rete cade.
    func drop(_ error: Error = SocketClose(code: 1006)) { deliver(.failure(error)) }

    func failSends(with error: Error) {
        lock.lock()
        sendError = error
        lock.unlock()
    }

    private func deliver(_ result: Result<String, Error>) {
        lock.lock()
        if let waiter {
            self.waiter = nil
            lock.unlock()
            waiter.resume(with: result)
        } else {
            inbox.append(result)
            lock.unlock()
        }
    }

    /// I messaggi mandati dal client, letti come JSON.
    var sent: [JSONValue] {
        lock.lock()
        defer { lock.unlock() }
        return outbox.compactMap { try? JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) }
    }

    /// Quelli che non sono ping.
    var commands: [JSONValue] { sent.filter { $0["t"]?.stringValue != "ping" } }

    var pings: [Int] { sent.filter { $0["t"]?.stringValue == "ping" }.compactMap { $0["c"]?.intValue } }

    var closedWith: SocketClose? {
        lock.lock()
        defer { lock.unlock() }
        return closing
    }

    func send(_ text: String) async throws {
        try record(text)
    }

    private func record(_ text: String) throws {
        lock.lock()
        defer { lock.unlock() }
        if let sendError { throw sendError }
        if let closing { throw closing }
        outbox.append(text)
    }

    func receive() async throws -> String {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
            self.next(continuation)
        }
    }

    private func next(_ continuation: CheckedContinuation<String, Error>) {
        lock.lock()
        if !inbox.isEmpty {
            let result = inbox.removeFirst()
            lock.unlock()
            continuation.resume(with: result)
        } else if let closing {
            lock.unlock()
            continuation.resume(throwing: closing)
        } else {
            waiter = continuation
            lock.unlock()
        }
    }

    func close(code: Int, reason: String?) async {
        shut(SocketClose(code: code, reason: reason))
    }

    private func shut(_ close: SocketClose) {
        lock.lock()
        closing = close
        let waiter = self.waiter
        self.waiter = nil
        lock.unlock()
        waiter?.resume(throwing: close)
    }
}

/// Chi apre i socket finti: tiene quelli aperti e gli indirizzi chiesti; si può dirgli di rifiutare i prossimi.
final class FakeSocketTransport: SocketTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var opened: [FakeSocket] = []
    private var asked: [URL] = []
    private var refusals: [Error] = []

    /// I prossimi tentativi falliscono con questi errori, uno a testa.
    func refuseNext(_ errors: Error...) {
        lock.lock()
        refusals.append(contentsOf: errors)
        lock.unlock()
    }

    var sockets: [FakeSocket] {
        lock.lock()
        defer { lock.unlock() }
        return opened
    }

    var urls: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return asked
    }

    func connect(to url: URL, userAgent: String) async throws -> any SocketConnection {
        try open(url)
    }

    private func open(_ url: URL) throws -> FakeSocket {
        lock.lock()
        defer { lock.unlock() }
        asked.append(url)
        if !refusals.isEmpty { throw refusals.removeFirst() }
        let socket = FakeSocket()
        opened.append(socket)
        return socket
    }
}

// MARK: - Messaggi di una stanza

let adaID = "1d414499-4411-4ee6-b64c-d0b35f17cc07"
let benID = "29a1e1d5-7518-4bb9-a81a-5fa1adb13613"

/// Uno stato di stanza scritto come lo scrive il server.
func stateMessage(rev: Int, serverTime: Int64, host: String = adaID, queue: [(id: String, durationMs: Int?)] = [],
                  current: (item: String, positionMs: Int, at: Int64, playing: Bool)? = nil) -> String {
    let items = queue.map { item -> String in
        let duration = item.durationMs.map { #","duration_ms":\#($0)"# } ?? ""
        return #"{"id":"\#(item.id)","track":{"key":"isrc:\#(item.id)","title":"Brano \#(item.id)"\#(duration)},"added_by":"\#(adaID)","added_at":\#(serverTime)}"#
    }.joined(separator: ",")
    let now = current.map { #"{"item_id":"\#($0.item)","position_ms":\#($0.positionMs),"at":\#($0.at),"playing":\#($0.playing)}"# } ?? "null"
    return #"{"t":"state","rev":\#(rev),"server_time":\#(serverTime),"host_id":"\#(host)","settings":{"guests_can_add":true,"guests_can_control":false},"people":[{"user_id":"\#(adaID)","handle":"ada","display_name":"Ada","avatar":null,"accent":null,"joined_at":\#(serverTime - 10)}],"queue":[\#(items)],"current":\#(now)}"#
}
