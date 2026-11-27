import Foundation

/// L'identificativo di un brano nel servizio da cui viene, ricavato da quello che un file porta con sé:
/// un indirizzo, una sigla `spotify:track:…` o un codice nudo in una colonna che dice di chi è.
struct SourceRef {
    var service: String
    var id: String
    var url: URL?

    static func track(from raw: String, hint: String? = nil) -> SourceRef? {
        let value = raw.trimmed
        guard !value.isEmpty else { return nil }
        if let link = LinkParser.parse(value), link.kind == .track, let service = serviceName(link.service) {
            return SourceRef(service: service, id: link.id, url: link.canonicalURL)
        }
        guard let hint, value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }) else { return nil }
        switch hint {
        case ImportService.spotify where value.count == 22:
            return SourceRef(service: hint, id: value, url: URL(string: "https://open.spotify.com/track/\(value)"))
        case ImportService.deezer where value.allSatisfy(\.isNumber):
            return SourceRef(service: hint, id: value, url: URL(string: "https://www.deezer.com/track/\(value)"))
        case ImportService.itunes where value.allSatisfy(\.isNumber):
            return SourceRef(service: hint, id: value, url: nil)
        case ImportService.youtube where value.count == 11:
            return SourceRef(service: hint, id: value, url: URL(string: "https://music.youtube.com/watch?v=\(value)"))
        default:
            return nil
        }
    }

    static func serviceName(_ service: MusicService) -> String? {
        switch service {
        case .spotify: ImportService.spotify
        case .deezer: ImportService.deezer
        case .appleMusic: ImportService.itunes
        case .youtube: ImportService.youtube
        case .tidal, .soundcloud, .amazon: nil
        }
    }

    /// Il servizio che il nome di una colonna lascia intendere («Spotify ID», «Deezer - id»…).
    static func hint(fromColumn key: String) -> String? {
        if key.contains("spotify") { return ImportService.spotify }
        if key.contains("deezer") { return ImportService.deezer }
        if key.contains("applemusic") || key.contains("itunes") { return ImportService.itunes }
        if key.contains("youtube") { return ImportService.youtube }
        return nil
    }
}
