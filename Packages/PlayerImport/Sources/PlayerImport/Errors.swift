import Foundation

/// Quello che può andare storto leggendo un link o parlando con un servizio. I file non lanciano: avvisano.
public enum ImportError: Error, Equatable, Sendable {
    /// Non è un link che si riconosce.
    case unrecognizedLink(String)
    /// Il servizio non ha una strada pulita per leggere un link: resta il file.
    case noHonestReader(service: MusicService, suggestion: String)
    /// Il servizio si legge, ma non questo genere di link.
    case unsupportedLinkKind(service: MusicService, kind: LinkKind)
    case invalidID(String)
    case http(status: Int, url: String)
    case notFound
    /// Esiste ma non è pubblico: senza accesso non si legge, e non si aggira.
    case notPublic
    case unauthorized
    case forbidden(String)
    case rateLimited(retryAfter: TimeInterval?)
    /// L'errore che il servizio ha scritto nella sua risposta.
    case service(name: String, code: Int?, message: String)
    /// La pagina o la risposta non hanno più la forma che si conosceva.
    case shapeChanged(String)
    case oauth(String)
    case transport(String)
}

extension ImportError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .unrecognizedLink(let text): "This does not look like a playlist, album or artist link: \(text)"
        case .noHonestReader(_, let suggestion): suggestion
        case .unsupportedLinkKind(let service, let kind): "Links to a \(kind.rawValue) on \(service.displayName) cannot be read here."
        case .invalidID(let id): "The identifier is not valid: \(id)"
        case .http(let status, _): "The service answered with HTTP \(status)."
        case .notFound: "Nothing was found at this address."
        case .notPublic: "This is not public, so it cannot be read from a link. Make it public or import a file."
        case .unauthorized: "The access has expired. Connect the account again."
        case .forbidden(let why): "The service refused the request. \(why)"
        case .rateLimited: "Too many requests. Try again in a little while."
        case .service(let name, _, let message): "\(name): \(message)"
        case .shapeChanged(let what): "The source changed shape and could not be read (\(what)). Import a file instead."
        case .oauth(let message): "Sign in failed: \(message)"
        case .transport(let message): "The connection failed: \(message)"
        }
    }
}
