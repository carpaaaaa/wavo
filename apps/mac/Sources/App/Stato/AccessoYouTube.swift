import AppKit
import Foundation
import PlayerImport

/// L'accesso a Google per importare la libreria di YouTube Music, con l'app che la persona ha registrato nel suo
/// progetto Google Cloud: client OAuth «Desktop app», YouTube Data API v3 accesa, permesso di sola lettura. La pagina
/// d'accesso è quella vera di Google, nel browser predefinito; il ritorno arriva su `http://127.0.0.1:<porta>/`, che
/// Google accetta da solo per i client desktop (non si registra niente). Il permesso dura un'ora e resta in memoria.
enum AccessoYouTube {
    static let pannello = URL(string: "https://console.cloud.google.com/apis/credentials")!

    static func collega(clientID: String, segreto: String, identita: PlayerImport.ClientIdentity) async throws -> YouTubeLibrary {
        let id = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let chiave = segreto.trimmingCharacters(in: .whitespacesAndNewlines)
        guard GoogleAuth.looksLikeClientID(id) else {
            throw Avviso("That doesn't look like a Google client ID. It ends with .apps.googleusercontent.com.")
        }
        guard !chiave.isEmpty else { throw Avviso("Paste the client secret too. Google shows it next to the client ID.") }
        let ricevitore = try RitornoLocale(percorso: "/", servizio: "YouTube Music")
        let porta = try await ricevitore.avvia()
        let auth = GoogleAuth(clientID: id, clientSecret: chiave, redirectURI: "http://127.0.0.1:\(porta)/")
        guard let richiesta = auth.makeRequest() else { throw Avviso("The Google sign-in page couldn't be opened.") }
        NSWorkspace.shared.open(richiesta.url)
        let ritorno: URL
        do {
            ritorno = try await ricevitore.aspetta(secondi: 300)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw Avviso("Google didn't answer. Try connecting again.")
        }
        let http = URLSessionHTTPClient()
        do {
            let codice = try auth.code(fromCallback: ritorno, expectedState: richiesta.state)
            let permesso = try await auth.exchange(code: codice, verifier: richiesta.verifier, http: http, identity: identita)
            return YouTubeLibrary(http: http, identity: identita, tokens: FixedToken(permesso))
        } catch ImportError.oauth(let motivo) {
            if motivo.contains("invalid_client") || motivo.contains("unauthorized_client") {
                throw Avviso("Google refused the app. Check the client ID and secret, and that the client type is Desktop app.")
            }
            throw Avviso(motivo == "access was not granted" ? "Access wasn't granted on Google." : "Google sign-in failed: \(motivo).")
        }
    }
}
