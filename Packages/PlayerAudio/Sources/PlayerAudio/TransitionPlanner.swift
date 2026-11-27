import Foundation
import PlayerDSP

/// Quello che serve sapere dei tempi di un brano per attaccarlo a un altro.
public struct TrackTiming: Sendable, Equatable {
    public var duration: TimeInterval
    /// Silenzio in testa e in coda (sotto -60 dBFS), se è stato misurato.
    public var leadingSilence: TimeInterval
    public var trailingSilence: TimeInterval

    public init(duration: TimeInterval, leadingSilence: TimeInterval = 0, trailingSilence: TimeInterval = 0) {
        self.duration = max(duration, 0)
        self.leadingSilence = max(leadingSilence, 0)
        self.trailingSilence = max(trailingSilence, 0)
    }
}

/// Come si passa da un brano al successivo, in tempi dei due brani.
public struct TransitionPlan: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// Attaccati: il secondo parte nell'istante in cui il primo finisce.
        case gapless
        /// Sovrapposti: il primo scende mentre il secondo sale.
        case crossfade
    }

    public var kind: Kind
    /// Per quanti secondi suonano tutti e due (zero se attaccati).
    public var overlap: TimeInterval
    /// Il tempo del brano uscente in cui parte quello entrante.
    public var outgoingStart: TimeInterval
    /// Il tempo del brano uscente in cui smette di sentirsi.
    public var outgoingEnd: TimeInterval
    /// Il tempo del brano entrante da cui si comincia.
    public var incomingStart: TimeInterval
    public var curve: FadeCurve

    /// L'inviluppo del brano uscente, in campioni alla sua frequenza.
    public func outgoingEnvelope(sampleRate: Double) -> FadeEnvelope {
        guard overlap > 0 else { return .unity }
        return FadeEnvelope(fadeOut: FadeSegment(start: Int64((outgoingStart * sampleRate).rounded()),
                                                 length: Int64((overlap * sampleRate).rounded()), curve: curve))
    }

    /// L'inviluppo del brano entrante, in campioni alla sua frequenza.
    public func incomingEnvelope(sampleRate: Double) -> FadeEnvelope {
        guard overlap > 0 else { return .unity }
        return FadeEnvelope(fadeIn: FadeSegment(start: Int64((incomingStart * sampleRate).rounded()),
                                                length: Int64((overlap * sampleRate).rounded()), curve: curve))
    }
}

/// Decide il passaggio fra due brani. Solo conti, niente audio: lo usano il motore e la resa fuori linea.
public enum TransitionPlanner {
    /// Un salto chiesto a mano usa una dissolvenza corta, non quella lunga fra i brani.
    public static let manualSkipFade: TimeInterval = 0.15

    /// Quanto prima della fine chiedere all'app il brano successivo: 30 secondi, o dissolvenza più 10 se è di più.
    public static func needsNextLead(crossfadeSeconds: Double) -> TimeInterval {
        max(30, AudioSettings.clampCrossfade(crossfadeSeconds) + 10)
    }

    /// Vero se fra questi due brani la dissolvenza va saltata perché sono dello stesso album.
    public static func isSameAlbum(_ a: EngineItem, _ b: EngineItem) -> Bool {
        guard let x = a.albumID, let y = b.albumID, !x.isEmpty else { return false }
        return x == y
    }

    /// - Parameter earliestOutgoingStart: il primo tempo del brano uscente in cui si fa ancora in tempo a far
    ///   partire l'altro (posizione di adesso più il margine per programmarlo). Se la dissolvenza chiesta
    ///   comincerebbe prima, viene accorciata.
    public static func plan(settings: AudioSettings, outgoing: EngineItem, outgoingTiming: TrackTiming,
                            incoming: EngineItem, incomingTiming: TrackTiming,
                            earliestOutgoingStart: TimeInterval? = nil) -> TransitionPlan {
        var end = outgoingTiming.duration
        var start = 0.0
        if settings.trimSilence {
            // Mai tagliare più di quanto resta: un brano tutto silenzio non diventa di durata negativa.
            end = max(outgoingTiming.duration - outgoingTiming.trailingSilence, min(outgoingTiming.duration, 0.05))
            start = min(incomingTiming.leadingSilence, max(incomingTiming.duration - 0.05, 0))
        }

        var overlap = AudioSettings.clampCrossfade(settings.crossfadeSeconds)
        if settings.smartCrossfade && isSameAlbum(outgoing, incoming) { overlap = 0 }
        // Mai più di metà di un brano: due brani corti non devono sciogliersi uno nell'altro per intero.
        overlap = min(overlap, end / 2, max(incomingTiming.duration - start, 0) / 2)
        if let earliest = earliestOutgoingStart, end - overlap < earliest {
            overlap = max(0, end - earliest)
        }
        if overlap < 0.02 { overlap = 0 }

        return TransitionPlan(kind: overlap > 0 ? .crossfade : .gapless, overlap: overlap,
                              outgoingStart: end - overlap, outgoingEnd: end, incomingStart: start, curve: .equalPower)
    }
}
