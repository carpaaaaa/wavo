import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import PlayerCore
import PlayerModels

/// Chi siamo nelle prove: un nome qualunque, per vedere che arriva nelle intestazioni.
let testIdentity = ClientIdentity(name: "ProvaLettore", version: "1.0", homepage: URL(string: "https://example.org/lettore"))

enum FixtureError: Error { case missing(String) }

/// Una risposta vera salvata (accorciata) in `Fixtures`.
func fixture(_ name: String) throws -> Data {
    let parts = name.split(separator: ".", maxSplits: 1).map(String.init)
    guard let url = Bundle.module.url(forResource: parts[0], withExtension: parts.count > 1 ? parts[1] : nil, subdirectory: "Fixtures") else {
        throw FixtureError.missing(name)
    }
    return try Data(contentsOf: url)
}

/// Una cartella vuota solo per questa prova.
func temporaryDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("PlayerCoreTests-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Una rete finta: a ogni pezzo di indirizzo le sue risposte, in ordine (l'ultima si ripete). Vince il pezzo più lungo
/// che l'indirizzo contiene. Tiene il conto di quello che le viene chiesto.
final class MockHTTP: HTTPClient, @unchecked Sendable {
    struct Reply {
        var status = 200
        var body = Data()
        var headers: [String: String] = [:]
        var error: URLError?
        var delay: TimeInterval = 0
    }

    private let lock = NSLock()
    private var routes: [(fragment: String, replies: [Reply])] = []
    private var log: [URLRequest] = []

    func on(_ fragment: String, status: Int = 200, body: String = "{}", headers: [String: String] = [:], delay: TimeInterval = 0) {
        add(fragment, Reply(status: status, body: Data(body.utf8), headers: headers, delay: delay))
    }

    func on(_ fragment: String, status: Int = 200, data: Data, headers: [String: String] = [:]) {
        add(fragment, Reply(status: status, body: data, headers: headers))
    }

    func on(_ fragment: String, fixture name: String) throws {
        add(fragment, Reply(body: try fixture(name)))
    }

    /// Come se la rete non ci fosse.
    func fail(_ fragment: String) {
        add(fragment, Reply(error: URLError(.notConnectedToInternet)))
    }

    private func add(_ fragment: String, _ reply: Reply) {
        lock.lock()
        defer { lock.unlock() }
        if let i = routes.firstIndex(where: { $0.fragment == fragment }) { routes[i].replies.append(reply) }
        else { routes.append((fragment, [reply])) }
    }

    var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return log
    }

    /// Quante richieste hanno toccato un indirizzo che contiene `fragment`.
    func count(_ fragment: String) -> Int {
        requests.filter { $0.url?.absoluteString.contains(fragment) == true }.count
    }

    private func next(for request: URLRequest) -> Reply {
        lock.lock()
        defer { lock.unlock() }
        log.append(request)
        let address = request.url?.absoluteString ?? ""
        let matching = routes.indices.filter { address.contains(routes[$0].fragment) }
        guard let i = matching.max(by: { routes[$0].fragment.count < routes[$1].fragment.count }) else {
            return Reply(status: 404, body: Data("{}".utf8))
        }
        return routes[i].replies.count > 1 ? routes[i].replies.removeFirst() : routes[i].replies[0]
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let reply = next(for: request)
        if reply.delay > 0 { try await Task.sleep(nanoseconds: UInt64(reply.delay * 1_000_000_000)) }
        if let error = reply.error { throw error }
        guard let url = request.url, let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers) else {
            throw HTTPError.notHTTP
        }
        return (reply.body, response)
    }
}

/// Un orologio che va avanti solo quando qualcuno «dorme»: le prove sui limiti e sulle attese non aspettano davvero.
final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time: TimeInterval
    private var naps: [TimeInterval] = []
    private let frozen: Bool

    /// - Parameter frozen: vero per un orologio che resta fermo anche quando qualcuno dorme (si contano solo le attese).
    init(_ start: TimeInterval = 1000, frozen: Bool = false) {
        time = start
        self.frozen = frozen
    }

    var now: TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return time
    }

    var slept: [TimeInterval] {
        lock.lock()
        defer { lock.unlock() }
        return naps
    }

    func advance(_ seconds: TimeInterval) {
        lock.lock()
        time += seconds
        lock.unlock()
    }

    var reader: @Sendable () -> TimeInterval { { self.now } }

    var date: @Sendable () -> Date { { Date(timeIntervalSince1970: self.now) } }

    private func nap(_ seconds: TimeInterval) {
        lock.lock()
        naps.append(seconds)
        if !frozen { time += seconds }
        lock.unlock()
    }

    var sleeper: Sleeper {
        { seconds in self.nap(seconds) }
    }
}

/// Un contatore da condividere fra lavori che girano insieme.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var notes: [String] = []

    @discardableResult
    func hit(_ note: String = "") -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        if !note.isEmpty { notes.append(note) }
        return count
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    var log: [String] {
        lock.lock()
        defer { lock.unlock() }
        return notes
    }
}

/// Un generatore di numeri a caso che dà sempre la stessa serie: le prove sul casuale si ripetono uguali.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

/// Canzoni inventate per le prove: nessun testo di canzoni vere.
enum Invented {
    static let verses = ["luce bianca sopra i tetti", "la città si spegne piano", "resta ancora un minuto qui",
                         "corro dietro alle tue scarpe", "nel silenzio della sera", "dimmi dove vanno i treni"]

    /// Una canzone di `count` righe, una ogni 3,2 s da 5 s; il ritornello torna ogni sei righe.
    static func song(_ count: Int = 36) -> [(Double, String)] {
        (0..<count).map { i -> (Double, String) in
            let time: Double = 5 + 3.2 * Double(i)
            let text: String = i % 6 == 0 ? "Luce bianca sopra i tetti" : verses[i % verses.count] + " \(i)"
            return (time, text)
        }
    }

    /// Un rumore fisso, diverso per ogni `seed`: due sincronizzazioni fatte a mano non coincidono mai al centesimo.
    static func jitter(_ i: Int, _ seed: Int, _ amount: Double) -> Double {
        let x = sin(Double(i * 7919 + seed * 104_729)) * 43758.5453
        return (x - x.rounded(.down) - 0.5) * 2 * amount
    }

    static func lrc(_ lines: [(Double, String)]) -> String {
        lines.map { t, s in String(format: "[%02d:%05.2f] %@", Int(t) / 60, t - Double(Int(t) / 60 * 60), s) }.joined(separator: "\n")
    }

    static func record(_ id: Int, _ lines: [(Double, String)], duration: Double = 125) -> LRCLIBRecord {
        LRCLIBRecord(id: id, trackName: "Luce bianca", artistName: "Le Onde", duration: duration, syncedLyrics: lrc(lines))
    }

    /// Una sincronizzazione fatta da qualcun altro: stessi versi, tempi giusti a meno di `amount`.
    static func other(_ seed: Int, amount: Double = 0.2, shift: Double = 0) -> [(Double, String)] {
        song().enumerated().map { i, l in (l.0 + jitter(i, seed, amount) + shift, l.1) }
    }

    /// La versione rotta: alcune righe spostate di 2-3,5 s.
    static func broken() -> [(Double, String)] {
        var s = song()
        for (i, d) in [(3, -2.5), (9, 2.0), (15, -2.4), (21, 2.6), (27, -2.2), (33, 3.0)] { s[i].0 += d }
        return s.sorted { $0.0 < $1.0 }
    }

    /// Il file delle parole di una canzone: ogni parola un quarto di secondo dopo quella prima.
    static func wordFile(_ lines: [(Double, String)]) -> String {
        var out = "version: '1.0'\nlines:\n"
        for (t, text) in lines {
            out += "- text: \(text)\n  start_ms: \(Int(t * 1000))\n  end_ms: \(Int(t * 1000) + 1500)\n  words:\n"
            for (k, w) in text.split(separator: " ").enumerated() { out += "  - text: '\(w) '\n    start_ms: \(Int(t * 1000) + k * 250)\n" }
        }
        return out + "plain: |\n  x\n"
    }

    static func json(_ records: [LRCLIBRecord]) -> String {
        String(decoding: (try? JSONEncoder().encode(records)) ?? Data("[]".utf8), as: UTF8.self)
    }

    static func json(_ record: LRCLIBRecord) -> String {
        String(decoding: (try? JSONEncoder().encode(record)) ?? Data("{}".utf8), as: UTF8.self)
    }

    static func track(_ title: String = "Luce bianca", artist: String = "Le Onde", album: String? = "Tetti", seconds: Int? = 125,
                      isrc: String? = nil, key: String? = nil, refs: [String: String] = [:], preview: URL? = nil) -> Track {
        let durationMs = seconds.map { $0 * 1000 }
        return Track(key: key ?? TrackKey.best(isrc: isrc, provider: nil, title: title, artist: artist, durationMs: durationMs),
                     title: title, artists: [ArtistRef(name: artist)], album: album.map { AlbumRef(title: $0) }, durationMs: durationMs,
                     isrc: isrc, refs: refs, preview: preview)
    }
}
