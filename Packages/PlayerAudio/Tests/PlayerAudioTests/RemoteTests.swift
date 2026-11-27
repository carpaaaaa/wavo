import AVFoundation
import Foundation
import Network
import Testing
@testable import PlayerAudio
@testable import PlayerDSP

/// Un piccolo server HTTP che gira dentro la prova, solo sull'indirizzo locale: serve un file a pezzi
/// (richieste con `Range`) e si ricorda le intestazioni che ha ricevuto. Niente esce sulla rete.
final class LoopbackServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "loopback.server")
    private let lock = NSLock()
    private var files: [String: (data: Data, type: String)] = [:]
    private var seen: [[String: String]] = []
    private var requests: [String] = []

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connection.start(queue: self.queue)
            self.receive(on: connection, buffer: Data())
        }
    }

    func start() async throws -> UInt16 {
        let state = AsyncStream<NWListener.State> { continuation in
            listener.stateUpdateHandler = { continuation.yield($0) }
        }
        listener.start(queue: queue)
        for await value in state {
            if case .ready = value { break }
            if case .failed(let error) = value { throw error }
        }
        return listener.port?.rawValue ?? 0
    }

    func stop() { listener.cancel() }

    func serve(_ path: String, data: Data, type: String) {
        lock.lock(); files[path] = (data, type); lock.unlock()
    }

    /// Le intestazioni di tutte le richieste arrivate (nomi in minuscolo).
    var receivedHeaders: [[String: String]] {
        lock.lock(); defer { lock.unlock() }
        return seen
    }

    var receivedRequests: [String] {
        lock.lock(); defer { lock.unlock() }
        return requests
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
                self.respond(to: head, on: connection)
            } else if isComplete || error != nil {
                connection.cancel()
            } else {
                self.receive(on: connection, buffer: buffer)
            }
        }
    }

    private func respond(to head: String, on connection: NWConnection) {
        let lines = head.components(separatedBy: "\r\n")
        let parts = (lines.first ?? "").split(separator: " ")
        let method = parts.first.map(String.init) ?? "GET"
        let path = parts.count > 1 ? String(parts[1]) : "/"
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        lock.lock()
        seen.append(headers)
        requests.append("\(method) \(path)")
        let file = files[path]
        lock.unlock()

        guard let file else {
            send("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", body: Data(), on: connection)
            return
        }
        let total = file.data.count
        var status = "200 OK"
        var range = 0..<total
        var extra = ""
        if let spec = headers["range"], spec.hasPrefix("bytes=") {
            let bounds = spec.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
            let first = Int(bounds.first ?? "") ?? 0
            let last = bounds.count > 1 ? (Int(bounds[1]) ?? total - 1) : total - 1
            let lower = min(max(first, 0), total)
            let upper = min(max(last + 1, lower), total)
            range = lower..<upper
            status = "206 Partial Content"
            extra = "Content-Range: bytes \(lower)-\(max(upper - 1, lower))/\(total)\r\n"
        }
        let body = method == "HEAD" ? Data() : file.data.subdata(in: range)
        let header = "HTTP/1.1 \(status)\r\nContent-Type: \(file.type)\r\nAccept-Ranges: bytes\r\n\(extra)Content-Length: \(range.count)\r\nConnection: close\r\n\r\n"
        send(header, body: body, on: connection)
    }

    private func send(_ header: String, body: Data, on connection: NWConnection) {
        var payload = Data(header.utf8)
        payload.append(body)
        connection.send(content: payload, completion: .contentProcessed { _ in connection.cancel() })
    }
}

/// File remoti, serviti dall'indirizzo locale: la strada è la stessa di un server vero, ma niente esce dal Mac.
extension OneAtATime {
    @MainActor
    @Suite(.serialized)
    struct RemoteTests {
        @Test func unFileRemotoSiSuonaConLeSueIntestazioni() async throws {
            let rig = Rig()
            let local = rig.scratch.writeTone("tone.wav", frequency: 1000, dBFS: -20, seconds: 3)
            let server = try LoopbackServer()
            let port = try await server.start()
            defer { server.stop() }
            server.serve("/music/tone.wav", data: try Data(contentsOf: local), type: "audio/wav")
            let url = try #require(URL(string: "http://127.0.0.1:\(port)/music/tone.wav"))
            let item = EngineItem(id: "remote", url: url, headers: ["X-Prova": "segreto-42"])

            rig.engine.load(item, autoplay: true)
            #expect(await waitUntil(timeout: 10) { rig.engine.state == .playing && rig.engine.position > 1.0 })
            #expect(abs(rig.engine.duration - 3) < 0.01)
            #expect(!rig.engine.bufferedRanges.isEmpty)
            rig.engine.pause()
            await pause(0.3)

            // Il lettore ha chiesto il file a pezzi, e ogni richiesta portava l'intestazione del brano.
            let headers = server.receivedHeaders
            #expect(!headers.isEmpty)
            #expect(headers.allSatisfy { $0["x-prova"] == "segreto-42" })
            // Il tap ha lavorato anche sul file remoto: esce il tono, al bit.
            let out = try #require(rig.capture(deck: 0)).leftSamples
            #expect(out.count > 30_000)
            let expected = sine(frequency: 1000, amplitude: pow(10, -20.0 / 20), sampleRate: 44_100, frames: 30_001)
            #expect(Array(out[..<30_000]) == Array(expected[1...]))
            rig.engine.shutdown()
        }

        @Test func unFileRemotoSiMisuraScaricandolo() async throws {
            let scratch = Scratch()
            let local = scratch.writeTone("tone.wav", frequency: 1000, dBFS: -20, seconds: 4)
            let server = try LoopbackServer()
            let port = try await server.start()
            defer { server.stop() }
            server.serve("/tone.wav", data: try Data(contentsOf: local), type: "audio/wav")
            // Un indirizzo senza estensione: il formato lo dice il server.
            server.serve("/stream/12345", data: try Data(contentsOf: local), type: "audio/wav")
            let cache = scratch.url("cache")
            let analyzer = LoudnessAnalyzer(cacheDirectory: cache)

            let item = EngineItem(id: "remote-1", url: try #require(URL(string: "http://127.0.0.1:\(port)/tone.wav")), headers: ["Authorization": "Bearer abc"])
            let analysis = try await analyzer.analyze(item)
            #expect(abs(try #require(analysis.integratedLUFS) + 20) < 0.2)
            #expect(server.receivedHeaders.contains { $0["authorization"] == "Bearer abc" })

            let bare = try await analyzer.analyze(url: try #require(URL(string: "http://127.0.0.1:\(port)/stream/12345")), key: "remote-2")
            #expect(abs(try #require(bare.integratedLUFS) + 20) < 0.2)

            // Il file scaricato era solo di passaggio.
            let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: cache.appendingPathComponent("downloads").path)) ?? []
            #expect(leftovers.isEmpty)
            // La seconda volta non si scarica più niente.
            let before = server.receivedRequests.count
            _ = try await analyzer.analyze(item)
            #expect(server.receivedRequests.count == before)

            // Un indirizzo che non c'è: errore, non una misura inventata.
            await #expect(throws: (any Error).self) {
                try await analyzer.analyze(url: URL(string: "http://127.0.0.1:\(port)/missing.wav")!, key: "remote-3")
            }
            #expect(await analyzer.cached("remote-3") == nil)
        }

        @Test func unIndirizzoRemotoCheNonRispondeFallisce() async throws {
            let rig = Rig()
            let server = try LoopbackServer()
            let port = try await server.start()
            defer { server.stop() }
            let item = EngineItem(id: "missing", url: try #require(URL(string: "http://127.0.0.1:\(port)/nothing.mp3")))
            rig.engine.load(item, autoplay: true)
            #expect(await waitUntil(timeout: 10) { if case .failed = rig.engine.state { return true } else { return false } })
            rig.engine.shutdown()
        }
    }
}
