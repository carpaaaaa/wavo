import Foundation
import PlayerModels

/// Quando due brani sono «la stessa canzone» per chi ascolta.
///
/// `Track.key` non basta: la stessa registrazione arriva come `isrc:…`, come `dz:…`, con un'edizione rimasterizzata,
/// una versione radio, dal vivo o in un remix, e a chi ascolta sono tutte la stessa canzone. Per non rimettere mai un
/// brano già suonato si confronta questa chiave: titolo senza code fra parentesi o dopo un trattino, più il primo
/// artista, tutto in minuscolo e senza accenti.
public enum SongIdentity {
    /// Dove comincia la coda di un titolo («Song (Live)», «Song - Remastered», «Song [Deluxe]»).
    private static let tailMarkers: [String] = [" (", " [", " - ", " \u{2013} ", " \u{2014} "]

    /// Il titolo senza le code: «Get Lucky (feat. Pharrell Williams)» diventa «Get Lucky».
    public static func baseTitle(_ title: String) -> String {
        var base = Normalize.cleanTitle(title)
        // il titolo che comincia con una parentesi («(I Can't Get No) Satisfaction») la tiene: si taglia solo dopo
        // almeno una lettera
        for marker in tailMarkers {
            if let range = base.range(of: marker), base.distance(from: base.startIndex, to: range.lowerBound) > 0 {
                base = String(base[..<range.lowerBound])
            }
        }
        return base.trimmingCharacters(in: .whitespaces)
    }

    public static func key(title: String, artist: String) -> String {
        Normalize.fold(baseTitle(title)) + "|" + Normalize.fold(Normalize.firstArtist(artist))
    }

    public static func key(_ track: Track) -> String {
        let base = Normalize.fold(baseTitle(track.title))
        // un titolo fatto solo di segni non si confronta: vale la chiave del brano
        guard !base.isEmpty else { return track.key }
        return key(title: track.title, artist: track.primaryArtist)
    }

    /// Il primo artista, piegato: serve a non mettere di fila brani dello stesso.
    public static func artistKey(_ track: Track) -> String {
        Normalize.fold(Normalize.firstArtist(track.primaryArtist))
    }
}
