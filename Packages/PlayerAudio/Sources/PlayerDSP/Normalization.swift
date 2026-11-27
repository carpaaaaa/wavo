import Foundation

/// A che volume percepito portare ogni brano.
public enum NormalizationTarget: String, Codable, Sendable, CaseIterable {
    case off, quiet, normal, loud

    /// Il traguardo in LUFS; `nil` se la normalizzazione è spenta.
    public var lufs: Double? {
        switch self {
        case .off: return nil
        case .quiet: return -19
        case .normal: return -14
        case .loud: return -11
        }
    }

    /// Solo il livello "forte" accetta di far lavorare il limitatore pur di arrivare al traguardo.
    public var allowsLimiter: Bool { self == .loud }
}

/// Il conto del guadagno di normalizzazione.
public enum NormalizationGain {
    /// I picchi veri non devono superare questo valore dopo il guadagno (dBTP).
    public static let peakCeilingDB = -1.0
    /// Il volume di riferimento dei guadagni in stile ReplayGain.
    public static let replayGainReferenceLUFS = -18.0
    /// Oltre questi limiti una misura è quasi certamente sbagliata: non la si insegue.
    public static let maximumGainDB = 20.0
    public static let minimumGainDB = -30.0

    /// Il guadagno in dB da dare a un brano (o a un album intero) misurato a `measuredLUFS`.
    ///
    /// Guadagno = traguardo meno misura. Se è positivo viene tagliato perché picco più guadagno resti sotto
    /// -1 dBTP, a meno che il traguardo ammetta il limitatore. Senza il picco si suppone che il brano tocchi
    /// già lo zero: nessun aumento finché non lo si conosce. `limiterAvailable` falso (limitatore spento
    /// dall'utente) toglie l'eccezione anche al livello forte.
    public static func gainDB(measuredLUFS: Double, truePeakDB: Double?, target: NormalizationTarget,
                              limiterAvailable: Bool = true) -> Double {
        guard let goal = target.lufs, measuredLUFS.isFinite else { return 0 }
        var gain = goal - measuredLUFS
        if gain > 0 && !(target.allowsLimiter && limiterAvailable) {
            let headroom = max(0, peakCeilingDB - (truePeakDB ?? 0))
            gain = min(gain, headroom)
        }
        return min(max(gain, minimumGainDB), maximumGainDB)
    }

    /// Da guadagno in stile ReplayGain (relativo a -18 LUFS) a volume misurato.
    public static func lufs(fromReplayGainDB gain: Double) -> Double {
        replayGainReferenceLUFS - gain
    }

    /// Da volume misurato a guadagno in stile ReplayGain.
    public static func replayGainDB(fromLUFS lufs: Double) -> Double {
        replayGainReferenceLUFS - lufs
    }

    /// Da picco lineare (come nei tag ReplayGain, 1.0 = fondo scala) a dB.
    public static func peakDB(fromLinear peak: Double) -> Double {
        Decibels.fromLinear(peak)
    }

    /// Il volume di un album dai suoi brani: media delle energie pesata sulle durate.
    /// È una stima (la misura vera vuole tutto l'audio di fila), buona entro qualche decimo.
    public static func albumLUFS(tracks: [(lufs: Double, duration: Double)]) -> Double? {
        var energy = 0.0
        var total = 0.0
        for t in tracks where t.lufs.isFinite && t.duration > 0 {
            energy += pow(10, t.lufs / 10) * t.duration
            total += t.duration
        }
        guard total > 0, energy > 0 else { return nil }
        return 10 * log10(energy / total)
    }
}
