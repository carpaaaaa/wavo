import Testing
import Foundation
import PlayerModels
@testable import PlayerWeb

enum Fixture {
    static func data(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }
}

/// Un trasporto finto: ridà quello che gli si è dato e conta quante volte è stato chiamato.
actor FakeTransport: WebSearchTransport {
    var answers: [Data]
    var failure: WebSearchError?
    private(set) var calls: [(query: String, params: String?)] = []

    init(_ answers: [Data] = [], failure: WebSearchError? = nil) { self.answers = answers; self.failure = failure }

    func searchJSON(query: String, params: String?) async throws -> Data {
        calls.append((query, params))
        if let failure { throw failure }
        guard !answers.isEmpty else { return Data("{}".utf8) }
        return answers.count > 1 ? answers.removeFirst() : answers[0]
    }

    func setFailure(_ value: WebSearchError?) { failure = value }
    var callCount: Int { calls.count }
}

func temporaryDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("playerweb-tests-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Un orologio che si muove solo quando glielo si dice.
final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: TimeInterval
    private var naps: [TimeInterval] = []

    init(_ start: TimeInterval = 1_000) { value = start }

    var now: TimeInterval { lock.lock(); defer { lock.unlock() }; return value }
    var slept: [TimeInterval] { lock.lock(); defer { lock.unlock() }; return naps }
    func advance(_ seconds: TimeInterval) { lock.lock(); value += seconds; lock.unlock() }
    func sleep(_ seconds: TimeInterval) { lock.lock(); naps.append(seconds); value += seconds; lock.unlock() }
}
