import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Quello che il server ha risposto a una richiesta rifiutata: il codice stabile (`error`), lo stato HTTP e il testo.
/// Ci si regola sul codice, mai sul testo: è in inglese e può cambiare.
public struct APIFailure: Sendable, Hashable {
    public let code: String
    public let status: Int
    public let message: String
    /// Secondi da aspettare, dall'intestazione `Retry-After` (solo sui 429 che la portano).
    public let retryAfter: TimeInterval?
    /// I campi in più che alcuni errori portano (l'email da verificare, il codice della stanza già aperta).
    public let details: [String: JSONValue]

    public init(code: String, status: Int, message: String, retryAfter: TimeInterval? = nil, details: [String: JSONValue] = [:]) {
        self.code = code; self.status = status; self.message = message; self.retryAfter = retryAfter; self.details = details
    }
}

/// Gli errori del client. I casi con un nome sono quelli a cui l'interfaccia deve reagire in un modo suo; tutto il
/// resto arriva come `.server`, sempre col codice del server dentro.
public enum APIError: Error, Sendable, Equatable {
    /// Password giusta ma email mai confermata: è già partito un codice, l'interfaccia lo chiede e chiama `verify`.
    case emailNotVerified(email: String, APIFailure)
    /// Codice sbagliato o scaduto (`invalid_code`): va chiesto di nuovo.
    case invalidCode(APIFailure)
    /// Email, handle o password sbagliati (`invalid_credentials`).
    case invalidCredentials(APIFailure)
    case handleInvalid(APIFailure)
    case handleReserved(APIFailure)
    case handleTaken(APIFailure)
    /// Esiste già un account con questa email (`email_taken`).
    case emailTaken(APIFailure)
    /// Troppe richieste o troppi tentativi (ogni 429). `retryAfter` c'è quando il server lo dice.
    case rateLimited(retryAfter: TimeInterval?, APIFailure)
    /// La sessione non vale più (`unauthorized`): il client l'ha già tolta e ha avvisato chi osserva.
    case unauthorized(APIFailure)
    /// Biglietto dell'accesso dal browser o della stanza mancante, usato o scaduto (`invalid_ticket`): si ricomincia.
    case invalidTicket(APIFailure)
    case forbidden(APIFailure)
    case notFound(APIFailure)
    /// La funzione non è accesa su questo server (`not_configured`): per esempio l'accesso con Discord.
    case notConfigured(APIFailure)
    /// Corpo troppo grande (`too_large`, `snapshot_too_large`).
    case payloadTooLarge(APIFailure)
    /// Qualunque altro rifiuto del server.
    case server(APIFailure)
    /// La rete non c'è, o la richiesta non è arrivata in fondo.
    case networkDown(URLError.Code)
    /// Una risposta che non si riesce a leggere (non è JSON, o non ha la forma attesa).
    case invalidResponse(status: Int, reason: String)
    /// Serve una sessione e non c'è: nessuna richiesta è partita.
    case notSignedIn

    /// Il rifiuto del server, per i casi che ne hanno uno.
    public var failure: APIFailure? {
        switch self {
        case .emailNotVerified(_, let f), .rateLimited(_, let f): return f
        case .invalidCode(let f), .invalidCredentials(let f), .handleInvalid(let f), .handleReserved(let f), .handleTaken(let f),
             .emailTaken(let f), .unauthorized(let f), .invalidTicket(let f), .forbidden(let f), .notFound(let f),
             .notConfigured(let f), .payloadTooLarge(let f), .server(let f):
            return f
        case .networkDown, .invalidResponse, .notSignedIn: return nil
        }
    }

    /// Il codice stabile del server (`handle_taken`, `playlist_full`…), se l'errore viene dal server.
    public var code: String? { failure?.code }

    /// Lo stato HTTP, se c'è stata una risposta.
    public var status: Int? {
        if case .invalidResponse(let status, _) = self { return status }
        return failure?.status
    }

    /// Il testo del server (inglese, può cambiare) o una riga che dice cosa è successo qui.
    public var message: String {
        switch self {
        case .networkDown(let code): return "Network unavailable (\(code.rawValue))."
        case .invalidResponse(let status, let reason): return "Unreadable response (\(status)): \(reason)"
        case .notSignedIn: return "Not signed in."
        default: return failure?.message ?? ""
        }
    }

    /// Vero per gli errori che passano da soli: rete giù, server in difficoltà, troppe richieste.
    public var isTransient: Bool {
        switch self {
        // il limite ai cambi di nome dura giorni: riprovare non serve
        case .rateLimited(_, let f) where f.code == "handle_change_limit": return false
        case .networkDown, .rateLimited: return true
        case .invalidResponse(let status, _): return status >= 500
        default: return (failure?.status ?? 0) >= 500
        }
    }
}

extension APIError: LocalizedError {
    public var errorDescription: String? { message }
}

extension APIError {
    /// Dal corpo e dallo stato di una risposta rifiutata all'errore col suo caso.
    static func from(data: Data, response: HTTPURLResponse) -> APIError {
        let status = response.statusCode
        let retryAfter = response.value(forHTTPHeaderField: "Retry-After").flatMap { TimeInterval($0.trimmingCharacters(in: .whitespaces)) }
        guard let body = try? Coding.decoder().decode([String: JSONValue].self, from: data), let code = body["error"]?.stringValue else {
            // Il limite davanti al Worker (la regola della zona) risponde 429 con una pagina sua, non col JSON del
            // server: è sempre «troppe richieste», e va trattato così (si aspetta e si riprova).
            if status == 429 {
                return .rateLimited(retryAfter: retryAfter, APIFailure(code: "rate_limited", status: 429, message: "", retryAfter: retryAfter))
            }
            let text = String(decoding: data.prefix(200), as: UTF8.self)
            return .invalidResponse(status: status, reason: text.isEmpty ? "empty body" : text)
        }
        var details = body
        details["error"] = nil
        details["message"] = nil
        let failure = APIFailure(code: code, status: status, message: body["message"]?.stringValue ?? "", retryAfter: retryAfter, details: details)

        switch code {
        case "email_not_verified": return .emailNotVerified(email: details["email"]?.stringValue ?? "", failure)
        case "invalid_code": return .invalidCode(failure)
        case "invalid_credentials": return .invalidCredentials(failure)
        case "invalid_handle": return .handleInvalid(failure)
        case "handle_reserved": return .handleReserved(failure)
        case "handle_taken": return .handleTaken(failure)
        case "email_taken": return .emailTaken(failure)
        case "unauthorized": return .unauthorized(failure)
        case "invalid_ticket": return .invalidTicket(failure)
        case "not_configured": return .notConfigured(failure)
        case "too_large", "snapshot_too_large": return .payloadTooLarge(failure)
        default: break
        }
        switch status {
        case 429: return .rateLimited(retryAfter: retryAfter, failure)
        case 413: return .payloadTooLarge(failure)
        case 404: return .notFound(failure)
        case 403: return .forbidden(failure)
        default: return .server(failure)
        }
    }

    /// Un errore della rete (o del lavoro annullato) nella forma che il resto del pacchetto si aspetta.
    static func from(transport error: Error) -> Error {
        if error is CancellationError { return error }
        if let api = error as? APIError { return api }
        if let url = error as? URLError {
            return url.code == .cancelled ? CancellationError() : APIError.networkDown(url.code)
        }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            return ns.code == NSURLErrorCancelled ? CancellationError() : APIError.networkDown(URLError.Code(rawValue: ns.code))
        }
        return APIError.networkDown(.unknown)
    }
}
