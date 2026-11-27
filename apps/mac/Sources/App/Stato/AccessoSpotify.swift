import AppKit
import Foundation
import Network
import PlayerImport

/// L'accesso a Spotify per l'importazione, con l'app che la persona ha registrato lei (il suo client ID): PKCE, senza
/// segreti nell'app. Si apre la pagina di consenso nel browser predefinito e il ritorno arriva su
/// `http://127.0.0.1:<porta>/callback`: Spotify accetta una porta qualsiasi sull'indirizzo di loopback, registrato
/// senza porta (`http://127.0.0.1/callback`). Solo lettura; il permesso resta in memoria finché l'app è aperta.
enum AccessoSpotify {
    /// Dove si registra l'app su Spotify, e l'indirizzo di ritorno da scrivere lì.
    static let pannello = URL(string: "https://developer.spotify.com/dashboard")!
    static let ritornoDaRegistrare = "http://127.0.0.1/callback"

    static func collega(clientID: String, identita: PlayerImport.ClientIdentity) async throws -> SpotifyWebAPI {
        let id = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard id.count == 32, id.allSatisfy(\.isHexDigit) else {
            throw Avviso("That doesn't look like a Spotify client ID. It's the 32 characters under Basic information in your app.")
        }
        let ricevitore = try RitornoLocale()
        let porta = try await ricevitore.avvia()
        let auth = SpotifyAuth(clientID: id, redirectURI: "http://127.0.0.1:\(porta)/callback")
        guard let richiesta = auth.makeRequest() else { throw Avviso("The Spotify sign-in page couldn't be opened.") }
        NSWorkspace.shared.open(richiesta.url)
        let ritorno: URL
        do {
            ritorno = try await ricevitore.aspetta(secondi: 300)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw Avviso("Spotify didn't answer. Try connecting again.")
        }
        let http = URLSessionHTTPClient()
        do {
            let codice = try auth.code(fromCallback: ritorno, expectedState: richiesta.state)
            let permesso = try await auth.exchange(code: codice, verifier: richiesta.verifier, http: http, identity: identita)
            let sessione = SpotifySession(auth: auth, token: permesso, http: http, identity: identita)
            return SpotifyWebAPI(http: http, identity: identita, tokens: sessione)
        } catch ImportError.oauth(let motivo) {
            if motivo.contains("INVALID_CLIENT") || motivo.contains("invalid_client") || motivo.contains("redirect") {
                throw Avviso("Spotify refused the app. Check the client ID and that \(ritornoDaRegistrare) is among its redirect URIs.")
            }
            throw Avviso(motivo == "access was not granted" ? "Access wasn't granted on Spotify." : "Spotify sign-in failed: \(motivo).")
        }
    }
}

/// Un ascolto di una volta sola su 127.0.0.1: prende il primo `GET` sul percorso del ritorno (con `code` o `error`)
/// e lo restituisce intero.
final class RitornoLocale: @unchecked Sendable {
    private let ascolto: NWListener
    private let coda = DispatchQueue(label: "wavo.spotify.ritorno")
    private let lucchetto = NSLock()
    private var pronto: CheckedContinuation<UInt16, Error>?
    private var attesa: CheckedContinuation<URL, Error>?
    private var esito: Result<URL, Error>?
    private let percorso: String
    private let titoloPagina: String

    init(percorso: String = "/callback", servizio: String = "Spotify") throws {
        self.percorso = percorso
        titoloPagina = servizio
        let parametri = NWParameters.tcp
        parametri.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        ascolto = try NWListener(using: parametri)
    }

    deinit { ascolto.cancel() }

    func avvia() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { (continuazione: CheckedContinuation<UInt16, Error>) in
            lucchetto.withLock { pronto = continuazione }
            ascolto.stateUpdateHandler = { [weak self] stato in
                guard let self else { return }
                switch stato {
                case .ready:
                    let porta = self.ascolto.port?.rawValue ?? 0
                    self.lucchetto.withLock { () -> CheckedContinuation<UInt16, Error>? in defer { self.pronto = nil }; return self.pronto }?
                        .resume(returning: porta)
                case .failed(let errore):
                    self.lucchetto.withLock { () -> CheckedContinuation<UInt16, Error>? in defer { self.pronto = nil }; return self.pronto }?
                        .resume(throwing: errore)
                    self.chiudi(.failure(errore))
                default: break
                }
            }
            ascolto.newConnectionHandler = { [weak self] connessione in self?.accetta(connessione) }
            ascolto.start(queue: coda)
        }
    }

    func aspetta(secondi: TimeInterval) async throws -> URL {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuazione: CheckedContinuation<URL, Error>) in
                let gia: Result<URL, Error>? = lucchetto.withLock {
                    if let esito { return esito }
                    attesa = continuazione
                    return nil
                }
                if let gia { continuazione.resume(with: gia); return }
                coda.asyncAfter(deadline: .now() + secondi) { [weak self] in self?.chiudi(.failure(URLError(.timedOut))) }
            }
        } onCancel: { [weak self] in
            self?.chiudi(.failure(CancellationError()))
        }
    }

    private func accetta(_ connessione: NWConnection) {
        connessione.start(queue: coda)
        connessione.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] dati, _, _, _ in
            guard let self else { connessione.cancel(); return }
            let richiesta = dati.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let indirizzo = Self.indirizzo(richiesta, percorso: self.percorso)
            let corpo = indirizzo == nil ? "Not found" : Self.pagina(self.titoloPagina)
            let byte = Data(corpo.utf8)
            let testa = "HTTP/1.1 \(indirizzo == nil ? "404 Not Found" : "200 OK")\r\nContent-Type: text/html; charset=utf-8\r\n"
                + "Content-Length: \(byte.count)\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n"
            connessione.send(content: Data(testa.utf8) + byte, completion: .contentProcessed { _ in connessione.cancel() })
            if let indirizzo { self.chiudi(.success(indirizzo)) }
        }
    }

    /// `GET /callback?code=… HTTP/1.1` diventa l'indirizzo intero; tutto il resto (la favicon) è nullo.
    static func indirizzo(_ richiesta: String, percorso: String = "/callback") -> URL? {
        let prima = richiesta.split(separator: "\r\n", maxSplits: 1).first.map(String.init) ?? ""
        let parti = prima.split(separator: " ")
        guard parti.count >= 2, parti[0] == "GET", let url = URL(string: "http://127.0.0.1" + parti[1]),
              (url.path.isEmpty ? "/" : url.path) == percorso else { return nil }
        let voci = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard voci.contains(where: { $0.name == "code" || $0.name == "error" }) else { return nil }
        return url
    }

    private static func pagina(_ servizio: String) -> String { """
    <!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="color-scheme" content="light dark"><title>\(servizio) connected</title>\
    <style>body{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;font-family:-apple-system,BlinkMacSystemFont,\
    'Segoe UI',Roboto,Helvetica,Arial,sans-serif}main{max-width:360px;padding:32px 24px;text-align:center}h1{font-size:22px;margin:0 0 8px}\
    p{font-size:15px;margin:0;opacity:.75}</style></head><body><main><h1>You can go back</h1><p>Return to the app to choose what to import. \
    You can close this tab.</p></main></body></html>
    """ }

    private func chiudi(_ risultato: Result<URL, Error>) {
        let continuazione = lucchetto.withLock { () -> CheckedContinuation<URL, Error>? in
            guard esito == nil else { return nil }
            esito = risultato
            defer { attesa = nil }
            return attesa
        }
        continuazione?.resume(with: risultato)
        coda.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.ascolto.cancel() }
    }
}
