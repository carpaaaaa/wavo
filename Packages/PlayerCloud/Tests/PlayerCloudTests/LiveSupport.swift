import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PlayerCloud
import PlayerModels

// Quello che serve alle prove contro il server vero (LIVE_SERVER=1): account di prova, la rete che registra le
// risposte, le attese con un tetto e immagini minuscole.

enum Live {
    /// Le prove dal vivo girano solo se lo si chiede: `swift test` da solo resta senza rete.
    static let enabled = ProcessInfo.processInfo.environment["LIVE_SERVER"] == "1"
    /// Di base il server locale acceso da `Scripts/server-locale.sh start`.
    static let base = URL(string: ProcessInfo.processInfo.environment["LIVE_SERVER_URL"] ?? "http://127.0.0.1:8787")!
    static let identity = ClientIdentity(name: "ProvaDalVivo", version: "0.1")
    static let password = "password-di-prova-1"

    static func note(_ text: String) {
        print("[live] \(text)")
    }

    /// Un client vero. `clock`: se c'è, ogni richiesta porta la sua ora in X-Test-Now (il server la usa solo con
    /// TEST_CLOCK=1), così il tempo di ascolto si conta senza aspettarlo.
    static func client(store: any SessionStore = InMemorySessionStore(), clock: ManualClock? = nil) -> APIClient {
        APIClient(baseURL: base, identity: identity, transport: LiveTransport(clock: clock), store: store)
    }

    static func sleep(_ seconds: TimeInterval) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    /// Aspetta che la condizione diventi vera, guardando spesso; lancia se non succede entro `timeout`. Nessuna
    /// attesa delle prove dal vivo è senza tetto: una prova bloccata fermerebbe tutto `swift test`.
    static func eventually(_ what: String, timeout: TimeInterval = 10, _ condition: @Sendable () async throws -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if try await condition() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        if try await condition() { return }
        throw LiveError.timeout(what)
    }

    /// Un lavoro con un tetto di tempo. `onTimeout` deve sbloccarlo (per una stanza: uscire), perché un gruppo di
    /// lavori aspetta sempre che tutti i suoi figli finiscano.
    static func within<T: Sendable>(_ seconds: TimeInterval, _ what: String, onTimeout: @escaping @Sendable () async -> Void = {},
                                    _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T?.self) { group in
            group.addTask { try await work() }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                return nil
            }
            guard let first = try await group.next(), let value = first else {
                await onTimeout()
                group.cancelAll()
                throw LiveError.timeout(what)
            }
            group.cancelAll()
            return value
        }
    }

    /// L'errore del client che il lavoro lancia, o nullo se non lancia (o lancia altro).
    static func apiError(_ work: @Sendable () async throws -> Void) async -> APIError? {
        do {
            try await work()
            return nil
        } catch let error as APIError {
            return error
        } catch {
            Issue.record("errore inatteso: \(error)")
            return nil
        }
    }
}

enum LiveError: Error, CustomStringConvertible {
    /// Il server non è in modalità di sviluppo: senza `dev_code` le prove non possono leggere la posta.
    case noDevCode
    case timeout(String)

    var description: String {
        switch self {
        case .noDevCode: return "il server non restituisce dev_code: va acceso con DEV_RETURN_CODES=1 (Scripts/server-locale.sh)"
        case .timeout(let what): return "tempo scaduto: \(what)"
        }
    }
}

// MARK: - Rete che registra

/// Tutto quello che le prove dal vivo hanno visto passare: ogni risposta HTTP e ogni messaggio delle stanze. Con
/// LIVE_RECORD_DIR finisce anche su file, una riga JSON a voce, per confrontare le risposte vere con Fixtures.
final class LiveRecorder: @unchecked Sendable {
    static let shared = LiveRecorder()

    private let lock = NSLock()
    private var done: [String: Int] = [:]
    private let file: FileHandle?

    private init() {
        guard let directory = ProcessInfo.processInfo.environment["LIVE_RECORD_DIR"], !directory.isEmpty else {
            file = nil
            return
        }
        let folder = URL(fileURLWithPath: directory, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("live-\(ProcessInfo.processInfo.processIdentifier).jsonl")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        file = try? FileHandle(forWritingTo: url)
    }

    /// Quante risposte sono arrivate per `METODO /percorso`.
    func completed(_ method: String, _ path: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return done["\(method) \(path)"] ?? 0
    }

    func http(_ request: URLRequest, _ response: HTTPURLResponse, _ data: Data) {
        let path = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.percentEncodedPath } ?? ""
        let method = request.httpMethod ?? "GET"
        lock.lock()
        done["\(method) \(path)", default: 0] += 1
        lock.unlock()
        let isJSON = (response.value(forHTTPHeaderField: "Content-Type") ?? "").contains("json")
        var entry: [String: JSONValue] = [
            "kind": .string("http"), "method": .string(method), "path": .string(path),
            "query": .string(request.url?.query ?? ""), "status": .number(Double(response.statusCode)),
        ]
        if let body = request.httpBody, let json = try? JSONDecoder().decode(JSONValue.self, from: body) { entry["request"] = json }
        if isJSON, let json = try? JSONDecoder().decode(JSONValue.self, from: data) {
            entry["response"] = json
        } else {
            entry["response_bytes"] = .number(Double(data.count))
        }
        write(entry)
    }

    func frame(_ who: String, _ text: String) {
        write(["kind": .string("socket"), "who": .string(who), "frame": (try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))) ?? .string(text)])
    }

    private func write(_ entry: [String: JSONValue]) {
        guard let file, var line = try? Coding.encoder().encode(JSONValue.object(entry)) else { return }
        line.append(0x0A)
        lock.lock()
        file.write(line)
        lock.unlock()
    }
}

/// La rete vera, che registra ogni risposta e, se c'è un orologio delle prove, mette la sua ora in X-Test-Now.
struct LiveTransport: HTTPTransport {
    let base = URLSessionTransport()
    let clock: ManualClock?

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var request = request
        if let clock { request.setValue(String(ServerTime(clock.now()).milliseconds), forHTTPHeaderField: "X-Test-Now") }
        let (data, response) = try await base.send(request)
        LiveRecorder.shared.http(request, response, data)
        return (data, response)
    }
}

/// I WebSocket veri, che registrano i messaggi ricevuti col nome di chi li riceve. `opened`: se c'è, ci finiscono i
/// socket aperti, così una prova può farne cadere uno come farebbe la rete.
struct LiveSocketTransport: SocketTransport {
    let who: String
    var opened: LiveBox<LiveSocket>? = nil
    let base = URLSessionSocketTransport()

    func connect(to url: URL, userAgent: String) async throws -> any SocketConnection {
        let socket = LiveSocket(inner: try await base.connect(to: url, userAgent: userAgent), who: who)
        opened?.append(socket)
        return socket
    }
}

struct LiveSocket: SocketConnection {
    let inner: any SocketConnection
    let who: String

    func send(_ text: String) async throws { try await inner.send(text) }

    func receive() async throws -> String {
        let text = try await inner.receive()
        LiveRecorder.shared.frame(who, text)
        return text
    }

    func close(code: Int, reason: String?) async { await inner.close(code: code, reason: reason) }
}

/// Un orologio vero ma sbagliato di `skew` secondi, come quello di un dispositivo regolato male.
struct SkewedClock: CloudClock {
    let skew: TimeInterval

    func now() -> Date { Date().addingTimeInterval(skew) }

    func sleep(for seconds: TimeInterval) async throws {
        guard seconds > 0 else { return }
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
}

/// Un elenco che si riempie da un altro lavoro (gli eventi di una stanza, le notifiche del poller).
final class LiveBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Value] = []

    func append(_ value: Value) {
        lock.lock()
        stored.append(value)
        lock.unlock()
    }

    var values: [Value] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}

// MARK: - Persone di prova

/// Una persona di prova: il suo client, già dentro.
struct LivePerson: Sendable {
    let name: String
    let handle: String
    let email: String
    let client: APIClient
    let store: InMemorySessionStore
    let user: PrivateUser
    /// La risposta vera della registrazione.
    let signup: PendingSignup

    var id: String { user.id }
}

/// Gli account di prova, creati una volta sola e condivisi fra le prove: le registrazioni sono limitate per rete, e
/// ogni prova deve poter girare da sola o in qualunque ordine.
actor LiveWorld {
    static let shared = LiveWorld()

    /// Un pezzo a caso negli handle: più giri sullo stesso server non si pestano i piedi.
    let suffix = String(Int.random(in: 100_000...999_999))
    private var people: [String: LivePerson] = [:]
    private var passwords: [String: String] = [:]
    private var friendships: Set<String> = []
    /// Vero quando qualcuno ha già del tempo di ascolto contato in questa stagione (serve alla classifica).
    var listened = false

    func handle(_ name: String) -> String { "\(name)_\(suffix)" }
    func email(_ name: String) -> String { "\(name)\(suffix)@example.com" }
    func password(_ name: String) -> String { passwords[name] ?? Live.password }
    func setPassword(_ password: String, for name: String) { passwords[name] = password }
    func markListened() { listened = true }

    /// La persona con quel nome: registrata, verificata col codice che il server di sviluppo restituisce, entrata.
    func person(_ name: String) async throws -> LivePerson {
        if let known = people[name] { return known }
        let store = InMemorySessionStore()
        let client = Live.client(store: store)
        let pending = try await client.signUp(email: email(name), password: Live.password, handle: handle(name),
                                              displayName: name.capitalized, language: .italian)
        guard let code = pending.devCode else { throw LiveError.noDevCode }
        let user = try await client.verify(email: pending.email, code: code)
        let person = LivePerson(name: name, handle: handle(name), email: pending.email, client: client, store: store, user: user, signup: pending)
        people[name] = person
        return person
    }

    private func pair(_ a: LivePerson, _ b: LivePerson) -> String { [a.id, b.id].sorted().joined(separator: "+") }

    /// Fa diventare amici due persone, se non lo sono già: uno chiede, l'altro accetta.
    func befriend(_ a: LivePerson, _ b: LivePerson) async throws {
        guard !friendships.contains(pair(a, b)) else { return }
        if case .pending(let request) = try await a.client.requestFriend(handle: b.handle) {
            _ = try await b.client.acceptFriendRequest(id: request.id)
        }
        friendships.insert(pair(a, b))
    }

    /// Per le prove che fanno il giro dell'amicizia a mano.
    func noteFriends(_ a: LivePerson, _ b: LivePerson) { friendships.insert(pair(a, b)) }
    func forgetFriends(_ a: LivePerson, _ b: LivePerson) { friendships.remove(pair(a, b)) }
}

/// Immagini vere e minuscole, fatte a mano: il server guarda i primi byte, ma qui sono file validi fino in fondo.
enum TinyImage {
    /// Un PNG di un pixel, del colore dato.
    static func png(red: UInt8 = 255, green: UInt8 = 136, blue: UInt8 = 0) -> Data {
        var data = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        // IHDR: 1x1, 8 bit per canale, RGB.
        data.append(chunk("IHDR", [0, 0, 0, 1, 0, 0, 0, 1, 8, 2, 0, 0, 0]))
        // Una riga: filtro 0 e i tre byte del pixel, in un blocco zlib non compresso.
        let row: [UInt8] = [0, red, green, blue]
        var zlib: [UInt8] = [0x78, 0x01, 0x01, UInt8(row.count), 0, ~UInt8(row.count), 0xFF]
        zlib.append(contentsOf: row)
        let check = adler32(row)
        zlib.append(contentsOf: [UInt8(check >> 24), UInt8((check >> 16) & 0xFF), UInt8((check >> 8) & 0xFF), UInt8(check & 0xFF)])
        data.append(chunk("IDAT", zlib))
        data.append(chunk("IEND", []))
        return data
    }

    /// Un GIF di un pixel con `frames` immagini: da due in su è animato.
    static func gif(frames: Int = 2) -> Data {
        var bytes: [UInt8] = Array("GIF89a".utf8)
        // Schermo 1x1 con una tavolozza globale di due colori.
        bytes += [1, 0, 1, 0, 0x80, 0, 0]
        bytes += [0, 0, 0, 255, 136, 0]
        for index in 0..<frames {
            // Controllo grafico: un decimo di secondo per immagine.
            bytes += [0x21, 0xF9, 0x04, 0x00, 10, 0, 0, 0x00]
            // Immagine 1x1 nell'angolo, senza tavolozza sua; un pixel col colore 0 o 1.
            bytes += [0x2C, 0, 0, 0, 0, 1, 0, 1, 0, 0x00]
            bytes += [0x02, 0x02, index % 2 == 0 ? 0x44 : 0x4C, 0x01, 0x00]
        }
        bytes.append(0x3B)
        return Data(bytes)
    }

    private static func chunk(_ type: String, _ body: [UInt8]) -> Data {
        var data = Data()
        let length = UInt32(body.count)
        data.append(contentsOf: [UInt8(length >> 24), UInt8((length >> 16) & 0xFF), UInt8((length >> 8) & 0xFF), UInt8(length & 0xFF)])
        let typed = Array(type.utf8) + body
        data.append(contentsOf: typed)
        let check = crc32(typed)
        data.append(contentsOf: [UInt8(check >> 24), UInt8((check >> 16) & 0xFF), UInt8((check >> 8) & 0xFF), UInt8(check & 0xFF)])
        return data
    }

    static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in bytes {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc & 1) == 1 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1 }
        }
        return ~crc
    }

    static func adler32(_ bytes: [UInt8]) -> UInt32 {
        var a: UInt32 = 1, b: UInt32 = 0
        for byte in bytes {
            a = (a + UInt32(byte)) % 65_521
            b = (b + a) % 65_521
        }
        return (b << 16) | a
    }
}
