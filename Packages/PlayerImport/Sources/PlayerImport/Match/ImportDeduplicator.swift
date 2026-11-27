import Foundation
import PlayerModels

/// Toglie i doppioni dentro una raccolta lasciando l'ordine com'è: resta sempre il primo.
/// Due brani sono lo stesso se hanno lo stesso codice ISRC, lo stesso identificativo nel servizio di partenza,
/// oppure stesso titolo e stesso primo artista (confrontati senza maiuscole, accenti e code innocue) con durate
/// a non più di due secondi.
public enum ImportDeduplicator {
    public static let durationTolerance = 2000

    public static func deduplicate(_ tracks: [ImportedTrack]) -> (kept: [ImportedTrack], removed: Int) {
        var kept: [ImportedTrack] = []
        var codes: Set<String> = []
        var sources: Set<String> = []
        var named: [String: [Int?]] = [:]
        kept.reserveCapacity(tracks.count)

        for track in tracks {
            let code = ImportText.isrc(track.isrc)
            let source = track.sourceID.flatMap { id in track.sourceService.map { "\($0):\(id)" } }
            let name = nameKey(track)
            var duplicate = false
            if let code, codes.contains(code) { duplicate = true }
            if let source, sources.contains(source) { duplicate = true }
            if !duplicate, let durations = named[name] {
                duplicate = durations.contains { other in
                    // senza durata da una delle due parti non c'è modo di distinguerli: valgono come uguali
                    guard let a = track.durationMs, let b = other else { return true }
                    return abs(a - b) <= durationTolerance
                }
            }
            if duplicate { continue }
            kept.append(track)
            if let code { codes.insert(code) }
            if let source { sources.insert(source) }
            named[name, default: []].append(track.durationMs)
        }
        return (kept, tracks.count - kept.count)
    }

    static func nameKey(_ track: ImportedTrack) -> String {
        let title = Normalize.key(track.title).nilIfEmpty ?? track.title.lowercased()
        return title + "|" + Normalize.fold(track.firstArtist)
    }
}
