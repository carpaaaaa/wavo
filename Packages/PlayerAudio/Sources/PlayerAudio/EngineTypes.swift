import Foundation
import PlayerDSP

/// Quello che il motore deve sapere di un brano per suonarlo. Volutamente piccolo: non dipende da altri moduli.
public struct EngineItem: Sendable, Hashable, Identifiable {
    /// Identificativo stabile del brano: è anche la chiave con cui si ricordano le misure di volume.
    public var id: String
    /// File locale o file remoto scaricabile a pezzi (MP3, AAC/M4A, FLAC, WAV). Le liste HLS non sono ammesse.
    public var url: URL
    /// Intestazioni da mandare con la richiesta (un token, per esempio).
    public var headers: [String: String]
    /// La durata che la sorgente dichiara, mostrata finché quella vera non è nota.
    public var durationHint: TimeInterval?
    /// Il volume percepito in LUFS, se la sorgente lo sa.
    public var loudnessLUFS: Double?
    /// Brani con lo stesso album di fila non vengono dissolti (in modo "intelligente") e possono condividere il guadagno.
    public var albumID: String?
    /// Vero se è solo un'anteprima.
    public var isPreview: Bool

    public init(id: String, url: URL, headers: [String: String] = [:], durationHint: TimeInterval? = nil,
                loudnessLUFS: Double? = nil, albumID: String? = nil, isPreview: Bool = false) {
        self.id = id
        self.url = url
        self.headers = headers
        self.durationHint = durationHint
        self.loudnessLUFS = loudnessLUFS
        self.albumID = albumID
        self.isPreview = isPreview
    }
}

/// Le impostazioni audio che l'app salva e rimette.
public struct AudioSettings: Codable, Sendable, Equatable {
    public var eq: EQSettings
    public var normalization: NormalizationTarget
    /// Un guadagno solo per tutti i brani di un album. Il volume dell'album è quello dato con
    /// `AudioEngine.setAlbumLoudness`; se manca, la stima dai brani dell'album già misurati, rifatta a ogni brano
    /// misurato in più (con un brano solo l'album vale quanto lui). Senza nessuna misura dell'album vale il brano.
    public var albumMode: Bool
    /// Da 0 a 12 secondi. Zero è spento davvero: i brani si attaccano senza sovrapporsi.
    public var crossfadeSeconds: Double {
        didSet { crossfadeSeconds = Self.clampCrossfade(crossfadeSeconds) }
    }
    /// Niente dissolvenza fra due brani di fila dello stesso album.
    public var smartCrossfade: Bool
    /// Salta il silenzio in coda a un brano e in testa al successivo.
    public var trimSilence: Bool
    public var limiterEnabled: Bool
    public var mono: Bool
    /// Ricorda una curva di equalizzatore per ogni uscita audio e la rimette quando l'uscita cambia.
    public var rememberEQPerDevice: Bool
    /// Identificativo dell'uscita → curva ricordata.
    public var deviceEQ: [String: EQSettings]

    public static let maximumCrossfade = 12.0

    public init(eq: EQSettings = .flat, normalization: NormalizationTarget = .normal, albumMode: Bool = false,
                crossfadeSeconds: Double = 0, smartCrossfade: Bool = true, trimSilence: Bool = false,
                limiterEnabled: Bool = true, mono: Bool = false, rememberEQPerDevice: Bool = false,
                deviceEQ: [String: EQSettings] = [:]) {
        self.eq = eq
        self.normalization = normalization
        self.albumMode = albumMode
        self.crossfadeSeconds = Self.clampCrossfade(crossfadeSeconds)
        self.smartCrossfade = smartCrossfade
        self.trimSilence = trimSilence
        self.limiterEnabled = limiterEnabled
        self.mono = mono
        self.rememberEQPerDevice = rememberEQPerDevice
        self.deviceEQ = deviceEQ
    }

    private enum CodingKeys: String, CodingKey {
        case eq, normalization, albumMode, crossfadeSeconds, smartCrossfade, trimSilence, limiterEnabled, mono
        case rememberEQPerDevice, deviceEQ
    }

    /// Legge anche un file vecchio o incompleto: quello che manca prende il valore di serie.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AudioSettings()
        self.init(eq: try c.decodeIfPresent(EQSettings.self, forKey: .eq) ?? d.eq,
                  normalization: try c.decodeIfPresent(NormalizationTarget.self, forKey: .normalization) ?? d.normalization,
                  albumMode: try c.decodeIfPresent(Bool.self, forKey: .albumMode) ?? d.albumMode,
                  crossfadeSeconds: try c.decodeIfPresent(Double.self, forKey: .crossfadeSeconds) ?? d.crossfadeSeconds,
                  smartCrossfade: try c.decodeIfPresent(Bool.self, forKey: .smartCrossfade) ?? d.smartCrossfade,
                  trimSilence: try c.decodeIfPresent(Bool.self, forKey: .trimSilence) ?? d.trimSilence,
                  limiterEnabled: try c.decodeIfPresent(Bool.self, forKey: .limiterEnabled) ?? d.limiterEnabled,
                  mono: try c.decodeIfPresent(Bool.self, forKey: .mono) ?? d.mono,
                  rememberEQPerDevice: try c.decodeIfPresent(Bool.self, forKey: .rememberEQPerDevice) ?? d.rememberEQPerDevice,
                  deviceEQ: try c.decodeIfPresent([String: EQSettings].self, forKey: .deviceEQ) ?? d.deviceEQ)
    }

    static func clampCrossfade(_ value: Double) -> Double {
        value.isFinite ? min(max(value, 0), maximumCrossfade) : 0
    }
}

/// Lo stato del motore, da osservare nell'interfaccia.
public enum EngineState: Sendable, Equatable {
    case idle
    case loading
    case playing
    case paused
    /// La rete non tiene il passo: l'audio riparte da solo appena c'è abbastanza da suonare. Dopo
    /// `AudioEngine.bufferingTimeout` senza progressi diventa `.failed`.
    case buffering
    /// Il brano è finito e non ce n'era un altro pronto.
    case ended
    case failed(String)
}

/// Quello che il motore racconta a chi lo usa.
public enum AudioEngineEvent: Sendable, Equatable {
    /// Un brano è arrivato in fondo da solo.
    case itemEnded(EngineItem)
    /// Si è passati da un brano a un altro (da solo, o con un salto).
    case transition(from: EngineItem?, to: EngineItem)
    /// Il brano sta per finire e non c'è un seguito pronto: è il momento di chiamare `prepareNext`.
    case needsNext(after: EngineItem)
    /// Un brano non si è potuto suonare.
    case failed(EngineItem, String)
}

/// Perché un brano non si può suonare.
public enum EngineError: Error, Sendable, Equatable, LocalizedError {
    /// Formato che questo motore non tratta (liste HLS, o nessuna traccia audio).
    case unsupported(String)
    case loadFailed(String)
    case superseded

    public var errorDescription: String? {
        switch self {
        case .unsupported(let why): return "unsupported: \(why)"
        case .loadFailed(let why): return why
        case .superseded: return "superseded"
        }
    }
}

/// Un'uscita audio del sistema.
public struct OutputDevice: Sendable, Hashable, Identifiable {
    /// L'identificativo stabile dell'uscita (quello di Core Audio sul Mac).
    public var uid: String
    public var name: String
    /// Vero se è l'uscita di sistema in questo momento.
    public var isDefault: Bool

    public var id: String { uid }

    public init(uid: String, name: String, isDefault: Bool) {
        self.uid = uid
        self.name = name
        self.isDefault = isDefault
    }
}

/// Quando misurare da soli il volume dei brani che non lo dichiarano.
public enum LoudnessAnalysisPolicy: String, Codable, Sendable {
    /// Mai: si usa solo quello che dichiara la sorgente o che è già in memoria.
    case never
    /// Solo i file sul disco (misurarli non costa rete).
    case localFiles
    /// Anche i file remoti: vengono scaricati una seconda volta per essere misurati.
    case all
}
