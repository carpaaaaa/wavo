import Foundation
// Il ricevitore esiste solo dove c'è Network di Apple.
#if canImport(Network)
import Testing
@testable import PlayerCloud

/// Il ricevitore del ritorno dal browser su 127.0.0.1.
@Suite struct LoopbackReceiverTests {
    private func get(_ port: UInt16, _ path: String) async throws -> (Int, String) {
        let (data, response) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)\(path)")!)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, String(decoding: data, as: UTF8.self))
    }

    @Test func riceveIlBigliettoEMostraLaPaginetta() async throws {
        let receiver = try LoopbackReceiver(appName: "Prova")
        let port = try await receiver.start()
        #expect(port > 0)
        async let outcome = receiver.wait(timeout: 10)
        // la favicon che il browser chiede da sola non chiude niente
        #expect(try await get(port, "/favicon.ico").0 == 404)
        let (status, html) = try await get(port, "/callback?ticket=atk_abcdefghijklmnopqrstuvwxyz234567")
        #expect(status == 200)
        #expect(html.contains("Go back to Prova"))
        #expect(try await outcome == LoopbackReceiver.Outcome(ticket: "atk_abcdefghijklmnopqrstuvwxyz234567", error: nil))
    }

    @Test func riceveIlMotivoSeNonEAndata() async throws {
        let receiver = try LoopbackReceiver(appName: "Prova")
        let port = try await receiver.start()
        async let outcome = receiver.wait(timeout: 10)
        #expect(try await get(port, "/callback?error=google_denied").0 == 200)
        #expect(try await outcome == LoopbackReceiver.Outcome(ticket: nil, error: "google_denied"))
    }

    @Test func leRichiesteStraneNonContano() {
        #expect(LoopbackReceiver.outcome(fromRequest: "GET /callback?ticket=atk_corto HTTP/1.1\r\n\r\n") == nil)
        #expect(LoopbackReceiver.outcome(fromRequest: "POST /callback?ticket=atk_abcdefghijklmnopqrstuvwxyz234567 HTTP/1.1\r\n\r\n") == nil)
        #expect(LoopbackReceiver.outcome(fromRequest: "GET /altro?ticket=atk_abcdefghijklmnopqrstuvwxyz234567 HTTP/1.1\r\n\r\n") == nil)
        #expect(LoopbackReceiver.outcome(fromRequest: "GET /callback?error=<script> HTTP/1.1\r\n\r\n") == nil)
    }

    @Test func scadeEsiPuoAnnullare() async throws {
        let receiver = try LoopbackReceiver(appName: "Prova")
        _ = try await receiver.start()
        await #expect(throws: LoopbackReceiver.Failure.timedOut) { try await receiver.wait(timeout: 0.2) }

        let other = try LoopbackReceiver(appName: "Prova")
        _ = try await other.start()
        let task = Task { try await other.wait(timeout: 30) }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        await #expect(throws: LoopbackReceiver.Failure.cancelled) { try await task.value }
    }

    @Test func laPortaVaNellIndirizzoDiPartenza() {
        let client = makeClient(FakeTransport())
        let google = client.startGoogleSignIn(returnPort: 53111)
        #expect(URLComponents(url: google.url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "return_port" }?.value == "53111")
        let discord = client.startDiscordSignIn(returnPort: 53112)
        #expect(URLComponents(url: discord.url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "return_port" }?.value == "53112")
        #expect(client.startGoogleSignIn().url.query?.contains("return_port") == false)
    }
}
#endif
