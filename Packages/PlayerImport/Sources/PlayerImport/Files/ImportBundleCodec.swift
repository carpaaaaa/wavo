import Foundation

/// Il formato di andata e ritorno: una libreria si salva in un file JSON e si rilegge uguale.
public enum ImportBundleCodec {
    public static let formatName = "player.import.bundle"
    public static let version = 1
    public static let fileExtension = "json"

    private struct Envelope: Codable {
        var format: String
        var version: Int
        var exportedAt: String?
        var collections: [ImportedCollection]
        var warnings: [String]?

        enum CodingKeys: String, CodingKey {
            case format, version, collections, warnings
            case exportedAt = "exported_at"
        }
    }

    /// Scrive il file. Le chiavi sono in ordine, così due salvataggi uguali danno due file uguali.
    public static func encode(_ bundle: ImportBundle, exportedAt: Date? = nil) throws -> Data {
        let envelope = Envelope(format: formatName, version: version, exportedAt: exportedAt.map(ImportDates.format),
                                collections: bundle.collections, warnings: bundle.warnings.isEmpty ? nil : bundle.warnings)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(envelope)
    }

    /// Rilegge il file. Una versione più nuova si prova a leggere lo stesso, e lo si dice.
    public static func decode(_ data: Data) throws -> ImportBundle {
        let decoder = JSONDecoder()
        if let envelope = try? decoder.decode(Envelope.self, from: data) {
            var bundle = ImportBundle(collections: envelope.collections, warnings: envelope.warnings ?? [])
            if envelope.version > version {
                bundle.warnings.append("This backup was written by a newer version (format \(envelope.version)); some details may be missing.")
            }
            return bundle
        }
        // senza busta: solo `{collections, warnings}`
        return try decoder.decode(ImportBundle.self, from: data)
    }
}
