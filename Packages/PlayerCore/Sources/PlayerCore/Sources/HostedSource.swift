import Foundation
import PlayerModels

/// I brani caricati su Wavo stesso (i brani in evidenza del server, chiave `wv:<id>`). L'indirizzo dell'audio si
/// costruisce dall'id e dal server dell'app, mai da un link scritto dentro la fotografia del brano: una playlist di
/// qualcun altro non può far scaricare all'app un indirizzo qualunque.
///
/// I brani `wv:` sono suoi (`claims`): il risolutore li chiede solo a lei, perché le altre sorgenti troverebbero al
/// massimo un'altra canzone con lo stesso titolo.
public struct HostedSource: PlaybackSource {
    public static let sourceID = "wavo"
    public static let keyPrefix = "wv:"

    public let id = HostedSource.sourceID
    public let displayName: String
    private let server: URL

    /// - Parameter server: l'indirizzo del server dell'app (quello delle impostazioni).
    public init(server: URL, displayName: String = "Wavo") {
        self.server = server
        self.displayName = displayName
    }

    /// L'id di un brano caricato su Wavo, se la chiave è una delle sue e l'id ha la forma giusta.
    public static func hostedID(of track: Track) -> String? {
        guard track.key.hasPrefix(keyPrefix) else { return nil }
        let id = String(track.key.dropFirst(keyPrefix.count))
        let allowed = Set("abcdefghijklmnopqrstuvwxyz234567")
        guard id.count == 16, id.allSatisfy({ allowed.contains($0) }) else { return nil }
        return id
    }

    public func claims(_ track: Track) -> Bool { track.key.hasPrefix(Self.keyPrefix) }

    public func resolve(_ track: Track) async throws -> Playable? {
        guard let hosted = Self.hostedID(of: track) else { return nil }
        let url = server.appending(path: "v1").appending(path: "tracks").appending(path: hosted).appending(path: "audio")
        return Playable(url: url, sourceID: id, durationMs: track.durationMs)
    }

    public func reference(for playable: Playable) -> String? { nil }
}
