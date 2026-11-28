import Foundation
import PlayerModels

/// Le corrispondenze già trovate, da un'importazione all'altra: un brano già confrontato col catalogo non si cerca
/// più. Si ricordano solo quelle sicure (sopra la soglia alta): gli incerti e i mancanti si riprovano ogni volta,
/// perché il catalogo cresce.
public protocol MatchMemory: Sendable {
    func recall(_ key: String) async -> RememberedMatch?
    func remember(_ key: String, _ match: RememberedMatch) async
}

public struct RememberedMatch: Codable, Sendable, Hashable {
    public var track: Track
    public var score: Double

    public init(track: Track, score: Double) {
        self.track = track; self.score = score
    }
}

extension ImportedTrack {
    /// La chiave con cui si ricorda la corrispondenza: l'identificativo del servizio di partenza quando c'è (lo stesso
    /// brano di Spotify è sempre lui), se no il codice ISRC, se no titolo, primo artista e durata. Nulla senza artista:
    /// un titolo da solo non basta a dire che è lo stesso brano.
    public var memoryKey: String? {
        if let service = sourceService?.trimmed.nilIfEmpty, let id = sourceID?.trimmed.nilIfEmpty { return "\(service):\(id)" }
        if let code = ImportText.isrc(isrc) { return "isrc:\(code)" }
        let artist = Normalize.fold(firstArtist)
        let title = Normalize.fold(Normalize.cleanTitle(title))
        guard !artist.isEmpty, !title.isEmpty else { return nil }
        // la durata a passi di 3 secondi: una versione diversa (live, remix lungo) non prende la corrispondenza dell'altra
        let seconds = durationMs.map { String($0 / 3000) } ?? "-"
        return "t:\(title)|\(artist)|\(seconds)"
    }
}

/// Una memoria che vive quanto il processo: per i test e per chi non vuole scrivere su disco.
public actor InMemoryMatchMemory: MatchMemory {
    private var entries: [String: RememberedMatch] = [:]

    public init() {}

    public var count: Int { entries.count }

    public func recall(_ key: String) -> RememberedMatch? { entries[key] }

    public func remember(_ key: String, _ match: RememberedMatch) { entries[key] = match }
}
