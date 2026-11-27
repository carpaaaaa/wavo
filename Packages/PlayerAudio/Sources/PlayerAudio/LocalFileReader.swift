import AVFoundation
import Foundation
import PlayerDSP

/// Quello che si legge da un file di musica sul disco, per la libreria locale dell'app.
public struct LocalFileInfo: Sendable, Equatable {
    public var url: URL
    public var title: String?
    public var artist: String?
    public var album: String?
    public var albumArtist: String?
    public var trackNumber: Int?
    public var discNumber: Int?
    public var duration: TimeInterval
    /// Il codice internazionale della registrazione, quando il file lo porta.
    public var isrc: String?
    /// I tag ReplayGain, quando ci sono: guadagni in dB (relativi a -18 LUFS) e picchi lineari (1.0 = fondo scala).
    public var replayGainTrackDB: Double?
    public var replayGainAlbumDB: Double?
    public var replayGainTrackPeak: Double?
    public var replayGainAlbumPeak: Double?
    /// La copertina incorporata (PNG o JPEG), se c'è.
    public var artwork: Data?
    public var sampleRate: Double?
    public var channels: Int?

    /// Il titolo da mostrare: quello dei tag, o il nome del file.
    public var displayTitle: String {
        if let title, !title.isEmpty { return title }
        return url.deletingPathExtension().lastPathComponent
    }

    /// Il volume del brano in LUFS ricavato dal tag ReplayGain, da passare al motore.
    public var loudnessLUFS: Double? {
        replayGainTrackDB.map { NormalizationGain.lufs(fromReplayGainDB: $0) }
    }

    /// Il volume dell'album in LUFS ricavato dal tag ReplayGain.
    public var albumLoudnessLUFS: Double? {
        replayGainAlbumDB.map { NormalizationGain.lufs(fromReplayGainDB: $0) }
    }
}

/// Legge tag e copertina di un file con gli strumenti del sistema.
public enum LocalFileReader {
    public enum ReadError: Error, Sendable { case notAudio }

    public static func read(_ url: URL, includeArtwork: Bool = true) async throws -> LocalFileInfo {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard let track = tracks.first else { throw ReadError.notAudio }
        let duration = try await asset.load(.duration)
        var info = LocalFileInfo(url: url, duration: duration.isNumeric ? max(duration.seconds, 0) : 0)
        if let description = try await track.load(.formatDescriptions).first,
           let basic = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee {
            info.sampleRate = basic.mSampleRate
            info.channels = Int(basic.mChannelsPerFrame)
        }

        // I tag comuni, poi quelli di ogni formato che il file contiene (ID3, MPEG-4 e gli altri):
        // numero di traccia, ISRC e ReplayGain stanno solo lì.
        var items = (try? await asset.load(.commonMetadata)) ?? []
        for format in (try? await asset.load(.availableMetadataFormats)) ?? [] {
            items += (try? await asset.loadMetadata(for: format)) ?? []
        }
        for item in items {
            await absorb(item, into: &info, includeArtwork: includeArtwork)
        }
        return info
    }

    private static func absorb(_ item: AVMetadataItem, into info: inout LocalFileInfo, includeArtwork: Bool) async {
        if let common = item.commonKey {
            switch common {
            case .commonKeyTitle:
                if info.title == nil { info.title = await string(item) }
                return
            case .commonKeyArtist:
                if info.artist == nil { info.artist = await string(item) }
                return
            case .commonKeyAlbumName:
                if info.album == nil { info.album = await string(item) }
                return
            case .commonKeyArtwork:
                if includeArtwork, info.artwork == nil { info.artwork = try? await item.load(.dataValue) }
                return
            default:
                break
            }
        }

        // Un nome solo per riconoscere il tag, qualunque sia il formato: identificativo, chiave e, per i tag
        // liberi (TXXX di ID3, "----" dei file M4A), la descrizione che portano negli attributi.
        var names: [String] = []
        if let identifier = item.identifier?.rawValue { names.append(identifier) }
        if let key = item.key as? String { names.append(key) }
        if let extras = try? await item.load(.extraAttributes) {
            for (_, value) in extras {
                if let text = value as? String { names.append(text) }
            }
        }
        let name = names.joined(separator: " ").lowercased()

        if name.contains("replaygain_") {
            let value = number(await string(item))
            if name.contains("replaygain_track_gain") {
                info.replayGainTrackDB = info.replayGainTrackDB ?? value
            } else if name.contains("replaygain_album_gain") {
                info.replayGainAlbumDB = info.replayGainAlbumDB ?? value
            } else if name.contains("replaygain_track_peak") {
                info.replayGainTrackPeak = info.replayGainTrackPeak ?? value
            } else if name.contains("replaygain_album_peak") {
                info.replayGainAlbumPeak = info.replayGainAlbumPeak ?? value
            }
        } else if name.contains("isrc") || name.contains("tsrc") {
            if info.isrc == nil, let text = await string(item) {
                let code = text.uppercased().filter { $0.isLetter || $0.isNumber }
                if code.count == 12 { info.isrc = code }
            }
        } else if name.contains("trkn") || name.contains("trck") || name.contains("tracknumber") || name.hasSuffix("/trk") {
            if info.trackNumber == nil { info.trackNumber = await index(item) }
        } else if name.contains("disk") || name.contains("tpos") || name.contains("discnumber") {
            if info.discNumber == nil { info.discNumber = await index(item) }
        } else if name.contains("aart") || name.contains("tpe2") || name.contains("albumartist") {
            if info.albumArtist == nil { info.albumArtist = await string(item) }
        }
    }

    private static func string(_ item: AVMetadataItem) async -> String? {
        if let text = try? await item.load(.stringValue), !text.isEmpty { return text }
        if let number = try? await item.load(.numberValue) { return number.stringValue }
        return nil
    }

    /// Il primo numero in un testo come "-7.03 dB" o "0.988".
    static func number(_ text: String?) -> Double? {
        guard let text else { return nil }
        let allowed = Set("+-.0123456789")
        let trimmed = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        let prefix = String(trimmed.prefix { allowed.contains($0) })
        return Double(prefix)
    }

    /// Numero di traccia o di disco: testo ("3" o "3/12") oppure, nei file M4A, otto byte con il numero al terzo e quarto.
    private static func index(_ item: AVMetadataItem) async -> Int? {
        if let text = try? await item.load(.stringValue), let first = text.split(separator: "/").first,
           let n = Int(first.trimmingCharacters(in: .whitespaces)), n > 0 {
            return n
        }
        if let number = try? await item.load(.numberValue), number.intValue > 0 { return number.intValue }
        if let data = try? await item.load(.dataValue), data.count >= 4 {
            let n = Int(data[data.startIndex + 2]) << 8 | Int(data[data.startIndex + 3])
            return n > 0 ? n : nil
        }
        return nil
    }
}
