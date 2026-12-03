import Foundation
import PlayerModels

/// L'anteprima di trenta secondi: quando nessuna sorgente ha il brano intero, almeno si sente com'è.
///
/// Usa l'anteprima che il brano porta già, se vale ancora (quelle di alcuni cataloghi scadono dopo un quarto d'ora:
/// l'indirizzo lo dice con `exp=`); se no rilegge il brano dal catalogo, e in ultimo lo cerca per titolo e artista.
public struct PreviewSource: PlaybackSource {
    public let id = "preview"
    public let displayName: String
    public var isPreviewOnly: Bool { true }

    private let catalog: (any CatalogProvider)?
    private let now: @Sendable () -> Date

    public init(catalog: (any CatalogProvider)? = nil, displayName: String = "Preview", now: @escaping @Sendable () -> Date = { Date() }) {
        self.catalog = catalog; self.displayName = displayName; self.now = now
    }

    public func resolve(_ track: Track) async throws -> Playable? {
        // il brano può arrivare da un amico o dal server: un'anteprima che non è https (un file del disco, per esempio)
        // non si apre. La stessa regola su Windows è `RemoteAddress`.
        if let url = track.preview, usable(url) { return playable(url) }
        guard let catalog else { return nil }
        if let fresh = try? await catalog.refresh(track), let url = fresh.preview, usable(url) { return playable(url) }
        let hits = try await catalog.searchTracks(SourceMatch.query(for: track), limit: 8).filter { $0.preview.map(Self.isRemote) ?? false }
        guard let match = SourceMatch.pick(for: track, among: hits, as: { TrackMatcher.Candidate($0) }), let url = match.preview else { return nil }
        return playable(url)
    }

    private func usable(_ url: URL) -> Bool { Self.isRemote(url) && !Self.isExpired(url, at: now()) }

    /// Vero per un indirizzo https con un nome di macchina.
    static func isRemote(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && !(url.host ?? "").isEmpty
    }

    private func playable(_ url: URL) -> Playable {
        Playable(url: url, sourceID: id, isPreview: true, durationMs: 30_000, mime: SourceMatch.mime(forExtension: url.pathExtension))
    }

    /// Vero se l'indirizzo porta una scadenza (`exp=<secondi dal 1970>`) già passata, o che passa fra meno di un minuto.
    static func isExpired(_ url: URL, at date: Date) -> Bool {
        let text = url.absoluteString
        guard let range = text.range(of: #"exp=\d{9,11}"#, options: .regularExpression),
              let expiry = Double(text[range].dropFirst(4)) else { return false }
        return expiry < date.timeIntervalSince1970 + 60
    }
}
