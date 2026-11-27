import Foundation

/// L'audio di un brano come lo dà una sorgente: un indirizzo da suonare, e quello che la sorgente sa di lui.
public struct Playable: Sendable, Hashable, Codable {
    public var url: URL
    /// Intestazioni da mandare con la richiesta (un token, per esempio).
    public var headers: [String: String]
    /// La sorgente che l'ha trovato: `local`, `audius`, `archive`, `subsonic`, `preview`…
    public var sourceID: String
    /// Vero se è solo un'anteprima di trenta secondi.
    public var isPreview: Bool
    public var durationMs: Int?
    public var mime: String?
    /// Il volume percepito del brano in LUFS, se la sorgente lo sa (serve a tenere lo stesso volume fra un brano e l'altro).
    public var loudnessLUFS: Double?

    public init(url: URL, headers: [String: String] = [:], sourceID: String, isPreview: Bool = false, durationMs: Int? = nil,
                mime: String? = nil, loudnessLUFS: Double? = nil) {
        self.url = url; self.headers = headers; self.sourceID = sourceID; self.isPreview = isPreview
        self.durationMs = durationMs; self.mime = mime; self.loudnessLUFS = loudnessLUFS
    }
}
