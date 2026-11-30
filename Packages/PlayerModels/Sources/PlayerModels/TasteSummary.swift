import Foundation

/// La sintesi dei gusti che una persona condivide con i suoi amici (impostazione «Share my taste», accesa di base per
/// gli account nuovi): gli artisti e i generi che ascolta di più, ognuno con un peso da 0 (escluso) a 1, il primo vale 1.
///
/// È la stessa forma che il server conserva e mostra (`taste` in `docs/API.md`). La calcola chi ascolta, sul suo
/// Mac, da quello che ha ascoltato; non contiene brani né date, solo nomi e pesi. Il confronto fra due persone
/// (`TasteCompatibility`) si fa qui, con le due sintesi in mano.
public struct TasteSummary: Codable, Hashable, Sendable {
    /// Un artista o un genere col suo peso.
    public struct Entry: Codable, Hashable, Sendable, Identifiable {
        public var name: String
        public var weight: Double
        public var id: String { name }

        public init(name: String, weight: Double) {
            self.name = name; self.weight = weight
        }
    }

    /// I limiti del server: oltre, la richiesta è un errore.
    public static let maxArtists = 20
    public static let maxGenres = 8
    public static let maxArtistName = 80
    public static let maxGenreName = 40

    public var topArtists: [Entry]
    public var topGenres: [Entry]
    /// Quando il server l'ha ricevuta (millisecondi dall'epoch Unix); nullo prima di averla pubblicata.
    public var updatedAt: Int64?

    public init(topArtists: [Entry] = [], topGenres: [Entry] = [], updatedAt: Int64? = nil) {
        self.topArtists = topArtists; self.topGenres = topGenres; self.updatedAt = updatedAt
    }

    /// Senza artisti né generi non c'è niente da mostrare né da confrontare.
    public var isEmpty: Bool { topArtists.isEmpty && topGenres.isEmpty }

    /// Quando è stata pubblicata, come data.
    public var updated: Date? { updatedAt.map { Date(timeIntervalSince1970: Double($0) / 1000) } }

    enum CodingKeys: String, CodingKey {
        case topArtists = "top_artists"
        case topGenres = "top_genres"
        case updatedAt = "updated_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        topArtists = try c.decodeIfPresent([Entry].self, forKey: .topArtists) ?? []
        topGenres = try c.decodeIfPresent([Entry].self, forKey: .topGenres) ?? []
        updatedAt = try c.decodeIfPresent(Int64.self, forKey: .updatedAt)
    }

    /// Mette in forma quello che il server accetta: voci con lo stesso nome (senza badare a maiuscole e accenti)
    /// sommate, nomi ripuliti e tagliati alle misure del server, pesi riscalati perché il più alto valga 1 e
    /// arrotondati a tre decimali (mai sotto 0,001), ordine dal più pesante, al massimo 20 artisti e 8 generi.
    public static func normalized(artists: [Entry], genres: [Entry]) -> TasteSummary {
        TasteSummary(topArtists: shape(artists, limit: maxArtists, nameLimit: maxArtistName, firstName: true),
                     topGenres: shape(genres, limit: maxGenres, nameLimit: maxGenreName, firstName: false))
    }

    private static func shape(_ entries: [Entry], limit: Int, nameLimit: Int, firstName: Bool) -> [Entry] {
        var merged: [String: Entry] = [:]
        for entry in entries where entry.weight > 0 && entry.weight.isFinite {
            let clean = String(String.UnicodeScalarView(entry.name.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }))
            let name = String(clean.trimmingCharacters(in: .whitespacesAndNewlines).prefix(nameLimit))
            let key = Normalize.fold(firstName ? Normalize.firstArtist(name) : name)
            guard !name.isEmpty, !key.isEmpty else { continue }
            if var old = merged[key] { old.weight += entry.weight; merged[key] = old } else { merged[key] = Entry(name: name, weight: entry.weight) }
        }
        let sorted = merged.values.sorted { $0.weight != $1.weight ? $0.weight > $1.weight : $0.name < $1.name }.prefix(limit)
        guard let top = sorted.first?.weight, top > 0 else { return [] }
        return sorted.map { Entry(name: $0.name, weight: max(0.001, ($0.weight / top * 1000).rounded() / 1000)) }
    }
}
