import Foundation

/// Una riga dell'elenco che si mostra prima di scrivere: una raccolta trovata, con quanto basta per sceglierla.
public struct ImportRow: Hashable, Sendable, Identifiable {
    /// Stabile dentro la stessa lettura: la posizione della raccolta.
    public var id: String
    public var kind: CollectionKind
    public var name: String
    /// Quante voci ha: quelle che la sorgente dichiara, se lo dice, se no quelle lette.
    public var count: Int
    public var artworkURL: URL?
    public var completeness: ImportCompleteness
    /// Quante voci arrivano senza titolo (le playlist di Takeout portano solo le sigle dei video).
    public var untitled: Int

    public init(id: String, kind: CollectionKind, name: String, count: Int, artworkURL: URL? = nil,
                completeness: ImportCompleteness = .complete, untitled: Int = 0) {
        self.id = id; self.kind = kind; self.name = name; self.count = count; self.artworkURL = artworkURL
        self.completeness = completeness; self.untitled = untitled
    }
}

extension ImportBundle {
    /// Le righe da scegliere, nell'ordine in cui le raccolte sono state lette. Le raccolte vuote non compaiono.
    public var rows: [ImportRow] {
        collections.enumerated().compactMap { index, collection in
            // di un album letto da un link si dichiarano i brani, ma la riga conta l'album
            let count = collection.kind == .playlist || collection.kind == .liked
                ? max(collection.declaredCount ?? 0, collection.count) : collection.count
            guard count > 0 else { return nil }
            let untitled = collection.items.filter { $0.title.trimmed.isEmpty }.count
            return ImportRow(id: String(index), kind: collection.kind, name: collection.name, count: count,
                             artworkURL: collection.artworkURL, completeness: collection.completeness, untitled: untitled)
        }
    }

    /// Solo le raccolte scelte, nel loro ordine. Gli avvisi che parlano di una raccolta lasciata fuori (cominciano
    /// col suo nome) se ne vanno con lei; quelli generali restano.
    public func selecting(_ ids: Set<String>) -> ImportBundle {
        var kept: [ImportedCollection] = []
        var left: Set<String> = []
        for (index, collection) in collections.enumerated() {
            if ids.contains(String(index)) { kept.append(collection) } else { left.insert(collection.name) }
        }
        let keptNames = Set(kept.map(\.name))
        let warnings = warnings.filter { warning in
            !left.contains { name in !keptNames.contains(name) && warning.hasPrefix(name + ":") }
        }
        return ImportBundle(collections: kept, warnings: warnings)
    }
}
