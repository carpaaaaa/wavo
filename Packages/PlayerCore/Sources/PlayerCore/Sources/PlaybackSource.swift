import Foundation
import PlayerModels

/// Da dove arriva l'audio. Ogni sorgente è un pezzo che si attacca e si stacca: il resto del lettore non sa quali ci
/// sono, chiede a `SourceResolver` e suona quello che torna.
///
/// Per aggiungerne una da fuori di questo pacchetto (i file sul disco, per esempio, che vivono nel pacchetto
/// dell'audio) basta un tipo che rispetta questo protocollo, registrato con `SourceResolver.register(_:)`.
/// Servono solo `id`, `displayName` e `resolve`: il resto ha un comportamento di serie.
public protocol PlaybackSource: Sendable {
    /// Il nome corto e fisso della sorgente: finisce in `Playable.sourceID` e nelle impostazioni.
    var id: String { get }
    /// Il nome da mostrare.
    var displayName: String { get }
    /// Vero se dà solo anteprime: il risolutore la tiene per ultima, e chi mostra dice che è un'anteprima.
    var isPreviewOnly: Bool { get }

    /// L'audio di quel brano, o `nil` se la sorgente non ce l'ha. Un candidato si accetta solo quando è la stessa
    /// registrazione (`TrackMatcher` dice `.same`): meglio niente che un'altra versione.
    func resolve(_ track: Track) async throws -> Playable?

    /// Il catalogo proprio della sorgente; vuoto per quelle che sanno solo trovare un brano dato.
    func search(_ query: String, limit: Int) async throws -> [Track]

    /// Quello che basta alla sorgente per ritrovare un audio già trovato senza cercarlo di nuovo (il suo
    /// identificativo, non l'indirizzo: gli indirizzi scadono o portano credenziali). `nil` se non c'è.
    func reference(for playable: Playable) -> String?

    /// L'audio dato un riferimento salvato; `nil` se non vale più.
    func playable(reference: String, track: Track) async throws -> Playable?

    /// Vero se il brano è suo e di nessun altro (i brani caricati su Wavo, per esempio): il risolutore lo chiede solo
    /// a lei, qualunque sia l'ordine scelto, invece di farlo cercare per titolo alle altre.
    func claims(_ track: Track) -> Bool
}

extension PlaybackSource {
    public var isPreviewOnly: Bool { false }
    public func search(_ query: String, limit: Int) async throws -> [Track] { [] }
    public func reference(for playable: Playable) -> String? { nil }
    public func playable(reference: String, track: Track) async throws -> Playable? { nil }
    public func claims(_ track: Track) -> Bool { false }
}

enum SourceMatch {
    /// Fra i candidati, quello che è la stessa registrazione del brano chiesto; il più somigliante se sono più d'uno.
    static func pick<T>(for track: Track, among items: [T], as candidate: (T) -> TrackMatcher.Candidate) -> T? {
        let wanted = TrackMatcher.Candidate(track)
        var best: (item: T, score: Double)?
        for item in items {
            let other = candidate(item)
            guard TrackMatcher.verdict(wanted, other) == .same else { continue }
            let score = TrackMatcher.score(wanted, other)
            if score > (best?.score ?? 0) { best = (item, score) }
        }
        return best?.item
    }

    /// Le parole con cui cercare un brano in un catalogo: titolo senza code e primo artista, come li scriverebbe una persona.
    static func query(for track: Track) -> String {
        let title = Normalize.cleanTitle(track.title)
        let artist = Normalize.firstArtist(track.primaryArtist)
        return artist.isEmpty ? title : "\(title) \(artist)"
    }

    /// L'estensione di un nome di file, senza il punto.
    static func fileExtension(_ name: String) -> String {
        let last = name.split(separator: "/").last.map(String.init) ?? name
        guard let dot = last.lastIndex(of: "."), dot != last.startIndex else { return "" }
        return String(last[last.index(after: dot)...])
    }

    /// Il nome di un file senza cartelle né estensione.
    static func baseName(_ name: String) -> String {
        let last = name.split(separator: "/").last.map(String.init) ?? name
        guard let dot = last.lastIndex(of: "."), dot != last.startIndex else { return last }
        return String(last[..<dot])
    }

    /// Il tipo dell'audio dall'estensione del file.
    static func mime(forExtension ext: String) -> String? {
        switch ext.lowercased() {
        case "mp3": "audio/mpeg"
        case "m4a", "mp4", "aac", "m4b": "audio/mp4"
        case "flac": "audio/flac"
        case "ogg", "oga": "audio/ogg"
        case "opus": "audio/opus"
        case "wav": "audio/wav"
        case "aif", "aiff": "audio/aiff"
        default: nil
        }
    }
}
