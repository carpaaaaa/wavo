import Foundation
import PlayerModels

/// Un candidato del catalogo con quanto somiglia al brano importato (da 0 a 1).
public struct ScoredTrack: Codable, Hashable, Sendable {
    public var track: Track
    public var score: Double

    public init(track: Track, score: Double) {
        self.track = track; self.score = score
    }
}

/// Perché un brano non è stato trovato.
public enum MissingReason: Codable, Hashable, Sendable {
    /// La sorgente non dava nemmeno il titolo.
    case noTitle
    /// Il catalogo non ha proposto niente.
    case noResults
    /// Il migliore dei candidati somiglia troppo poco (o è un'altra versione: dal vivo contro in studio).
    case lowScore(best: Double)
    /// Il catalogo non ha risposto: si potrà riprovare.
    case lookupFailed(String)
    /// La persona ha guardato i candidati e ha detto che non è nessuno di quelli.
    case declined

    public var text: String {
        switch self {
        case .noTitle: "The source gave no title."
        case .noResults: "Nothing like it in the catalogue."
        case .lowScore: "The closest results are a different song or a different version."
        case .lookupFailed(let why): "The catalogue could not be reached (\(why))."
        case .declined: "None of the suggestions was the right one."
        }
    }
}

/// Com'è andata per un brano.
public enum MatchOutcome: Codable, Hashable, Sendable {
    /// Trovato, con quanta sicurezza.
    case matched(Track, score: Double)
    /// Forse: i tre migliori candidati, dal più simile. Decide la persona.
    case uncertain([ScoredTrack])
    case missing(reason: MissingReason)
}

/// Un brano della raccolta dopo il confronto col catalogo.
public struct MatchedItem: Codable, Hashable, Sendable, Identifiable {
    /// La posizione nella raccolta, da zero.
    public var id: Int
    public var imported: ImportedTrack
    public var outcome: MatchOutcome
    /// Il brano da mettere in playlist: quello del catalogo se è stato trovato, altrimenti la fotografia
    /// di quello importato, con chiave a impronta.
    public var track: Track
    /// Vero quando a scegliere è stata la persona.
    public var chosenByPerson: Bool

    public init(id: Int, imported: ImportedTrack, outcome: MatchOutcome, track: Track, chosenByPerson: Bool = false) {
        self.id = id; self.imported = imported; self.outcome = outcome; self.track = track; self.chosenByPerson = chosenByPerson
    }

    public var isMatched: Bool {
        if case .matched = outcome { return true }
        return false
    }

    /// I candidati fra cui scegliere, quando l'esito è incerto.
    public var candidates: [ScoredTrack] {
        if case .uncertain(let candidates) = outcome { return candidates }
        return []
    }
}

/// Il conto finale di una raccolta.
public struct ImportReport: Codable, Hashable, Sendable {
    public var matched: Int
    public var uncertain: Int
    public var missing: Int
    public var duplicatesRemoved: Int

    public init(matched: Int = 0, uncertain: Int = 0, missing: Int = 0, duplicatesRemoved: Int = 0) {
        self.matched = matched; self.uncertain = uncertain; self.missing = missing; self.duplicatesRemoved = duplicatesRemoved
    }

    /// I brani rimasti nella raccolta.
    public var total: Int { matched + uncertain + missing }
}

/// Una raccolta confrontata col catalogo. Nessun brano sparisce: quelli non trovati restano al loro posto.
public struct MatchedCollection: Codable, Hashable, Sendable {
    public var name: String
    public var kind: CollectionKind
    public var description: String?
    public var origin: String
    public var completeness: ImportCompleteness
    public var sourceURL: URL?
    public var items: [MatchedItem]
    /// Album e artisti non passano dal confronto dei brani: arrivano così come sono stati letti.
    public var albums: [ImportedAlbum]
    public var artists: [ImportedArtist]
    public var duplicatesRemoved: Int

    public init(name: String, kind: CollectionKind, description: String? = nil, origin: String, completeness: ImportCompleteness = .complete,
                sourceURL: URL? = nil, items: [MatchedItem] = [], albums: [ImportedAlbum] = [], artists: [ImportedArtist] = [], duplicatesRemoved: Int = 0) {
        self.name = name; self.kind = kind; self.description = description; self.origin = origin; self.completeness = completeness
        self.sourceURL = sourceURL; self.items = items; self.albums = albums; self.artists = artists; self.duplicatesRemoved = duplicatesRemoved
    }

    /// I brani nell'ordine di partenza, pronti per la playlist.
    public var tracks: [Track] { items.map(\.track) }

    public var report: ImportReport {
        var report = ImportReport(duplicatesRemoved: duplicatesRemoved)
        for item in items {
            switch item.outcome {
            case .matched: report.matched += 1
            case .uncertain: report.uncertain += 1
            case .missing: report.missing += 1
            }
        }
        return report
    }

    /// I brani su cui deve decidere la persona.
    public var uncertainItems: [MatchedItem] {
        items.filter { if case .uncertain = $0.outcome { true } else { false } }
    }

    /// I brani ancora senza un corrispondente: incerti e mancanti.
    public var unresolvedItems: [MatchedItem] { items.filter { !$0.isMatched } }

    /// Applica la scelta della persona a un brano incerto o mancante: il brano giusto, oppure `nil` per
    /// «nessuno di questi». Il brano resta comunque al suo posto. Torna falso se la posizione non esiste.
    @discardableResult
    public mutating func resolve(item id: Int, with choice: Track?) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return false }
        if let choice {
            let score = items[index].candidates.first { $0.track.key == choice.key }?.score ?? 1
            items[index].outcome = .matched(choice, score: score)
            items[index].track = choice
        } else {
            items[index].outcome = .missing(reason: .declined)
            items[index].track = items[index].imported.snapshot()
        }
        items[index].chosenByPerson = true
        return true
    }
}

/// A che punto è il confronto.
public struct ImportProgress: Sendable, Hashable {
    public var done: Int
    public var total: Int
    /// Il titolo del brano appena cominciato (o appena finito, quando non ce ne sono altri da cominciare).
    public var currentTitle: String

    public init(done: Int, total: Int, currentTitle: String) {
        self.done = done; self.total = total; self.currentTitle = currentTitle
    }

    public var fraction: Double { total > 0 ? Double(done) / Double(total) : 1 }
}

extension ImportedTrack {
    /// La fotografia di un brano non ancora trovato: i dati della sorgente e una chiave a impronta, così resta
    /// nella playlist al suo posto e si può riprovare più tardi.
    public func snapshot() -> Track {
        let names = artistNames ?? (artist.isEmpty ? [] : [artist])
        var refs: [String: String] = [:]
        if let sourceService, let sourceID { refs[sourceService] = sourceID }
        return Track(key: TrackKey.hashed(title: title, artist: firstArtist, durationMs: durationMs), title: title,
                     artists: names.map { ArtistRef(name: $0) }, album: album.map { AlbumRef(title: $0) }, durationMs: durationMs,
                     isrc: ImportText.isrc(isrc), refs: refs)
    }
}
