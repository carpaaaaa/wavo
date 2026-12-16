import Foundation
import PlayerModels

// I brani in evidenza: canzoni caricate su Wavo stesso, che la Home mette in cima a «Popular right now». La lista è
// pubblica (niente token) e il server la tiene in cache cinque minuti. L'audio lo suona `HostedSource` di PlayerCore,
// dall'id della chiave `wv:<id>`.

extension APIClient {
    /// `GET /v1/featured`: i brani in evidenza, in ordine. Quelli senza chiave `wv:` o senza titolo si scartano.
    public func featuredTracks() async throws -> [Track] {
        struct Answer: Decodable, Sendable {
            var tracks: [Track]
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                tracks = try c.decodeIfPresent([TolerantTrack].self, forKey: .tracks)?.map(\.value) ?? []
            }
            enum CodingKeys: String, CodingKey { case tracks }
        }
        let answer = try await json("GET", ["featured"], authenticated: false, as: Answer.self)
        return answer.tracks.filter { $0.key.hasPrefix("wv:") && !$0.title.isEmpty }
    }
}
