import Foundation

/// Lo scarto fra l'orologio di qui e quello del server, stimato dai giri `ping`/`pong`.
///
/// A ogni giro: il viaggio è durato `ricevuto - mandato`, e si suppone che l'andata e il ritorno durino uguale, quindi
/// il server ha letto la sua ora a metà del viaggio. Lo scarto di quel giro è `ora del server - (mandato + viaggio / 2)`.
/// Fra gli ultimi 8 giri vale quello col viaggio più corto: è quello in cui la supposizione sbaglia di meno.
public struct ClockSync: Sendable, Equatable {
    public struct Sample: Sendable, Equatable {
        /// Quanto è durato il giro, in secondi.
        public var roundTrip: TimeInterval
        /// Ora del server meno ora di qui, in secondi.
        public var offset: TimeInterval

        public init(roundTrip: TimeInterval, offset: TimeInterval) {
            self.roundTrip = roundTrip; self.offset = offset
        }
    }

    /// Quanti giri si tengono.
    public static let window = 8

    public private(set) var samples: [Sample] = []

    public init() {}

    /// Un giro finito. Un viaggio negativo (l'orologio di qui è stato spostato nel mezzo) non dice niente e si scarta.
    public mutating func record(sentAt: Date, receivedAt: Date, serverTime: ServerTime) {
        let roundTrip = receivedAt.timeIntervalSince(sentAt)
        guard roundTrip >= 0 else { return }
        let midpoint = sentAt.addingTimeInterval(roundTrip / 2)
        samples.append(Sample(roundTrip: roundTrip, offset: serverTime.date.timeIntervalSince(midpoint)))
        if samples.count > Self.window { samples.removeFirst(samples.count - Self.window) }
    }

    /// Il giro migliore fra quelli tenuti: quello col viaggio più corto (a parità il più recente).
    public var best: Sample? {
        var chosen: Sample?
        for sample in samples where chosen == nil || sample.roundTrip <= chosen!.roundTrip { chosen = sample }
        return chosen
    }

    /// Lo scarto da usare, in secondi; nullo finché non è finito nemmeno un giro.
    public var offset: TimeInterval? { best?.offset }

    /// L'ora del server in un istante di qui.
    public func serverTime(at local: Date) -> Date? {
        offset.map { local.addingTimeInterval($0) }
    }
}

/// Il tempo di una stanza, come lo calcola il server (src/timeline.js): funzioni pure, l'istante arriva da fuori.
public enum JamTimeline {
    /// La durata che vale per il server: quella dell'istantanea, se è un numero maggiore di zero.
    public static func duration(of item: PlaylistItem?) -> Int? {
        guard let duration = item?.track.durationMs, duration > 0 else { return nil }
        return duration
    }

    /// Dove è arrivata la riproduzione all'istante `serverNowMs` (ora del server, in millisecondi), senza uscire dal brano.
    public static func positionMs(of current: JamCurrent, durationMs: Int?, serverNowMs: Int64) -> Int {
        let raw = current.playing ? Int64(current.positionMs) + (serverNowMs - current.at.milliseconds) : Int64(current.positionMs)
        let capped = durationMs.map { min(raw, Int64($0)) } ?? raw
        return Int(max(0, capped))
    }
}

/// Dove dovrebbe essere la riproduzione adesso.
public struct JamPlayhead: Sendable, Equatable {
    /// L'elemento della coda in corso.
    public var itemID: String
    public var positionMs: Int
    public var playing: Bool

    public init(itemID: String, positionMs: Int, playing: Bool) {
        self.itemID = itemID; self.positionMs = positionMs; self.playing = playing
    }

    /// La posizione in secondi.
    public var position: TimeInterval { Double(positionMs) / 1000 }
}

/// Cosa fare per restare a tempo con la stanza, data la posizione di qui e quella attesa.
public enum SyncAdvice: Sendable, Equatable {
    /// Lo scarto non si sente: niente da fare.
    case inSync
    /// Uno scarto piccolo: si recupera suonando un po' più veloce o più lento (`rate` fra 0,96 e 1,04), senza salti.
    case nudge(rate: Double)
    /// Troppo lontani: si salta alla posizione attesa (in secondi).
    case seek(to: TimeInterval)

    /// Sotto i 40 ms si è a tempo.
    public static let tolerance: TimeInterval = 0.040
    /// Sopra 1,5 s si salta.
    public static let seekThreshold: TimeInterval = 1.5
    /// La velocità non cambia mai più del 4 %.
    public static let maxRateChange = 0.04
    /// Si punta a recuperare in due secondi, se il 4 % basta.
    public static let correctionWindow: TimeInterval = 2

    /// - Parameters:
    ///   - local: dove è arrivato il lettore di qui, in secondi.
    ///   - expected: dove dovrebbe essere, in secondi (`JamClient.expectedPosition`).
    ///   - playing: falso se la stanza è ferma: da fermi non si rincorre, si va al punto giusto.
    public static func advise(local: TimeInterval, expected: TimeInterval, playing: Bool = true) -> SyncAdvice {
        // In microsecondi interi: le soglie valgono esatte, senza gli scherzi dei numeri con la virgola.
        let drift = Int(((expected - local) * 1_000_000).rounded())
        let size = abs(drift)
        if size < Int(tolerance * 1_000_000) { return .inSync }
        if size > Int(seekThreshold * 1_000_000) || !playing { return .seek(to: expected) }
        let change = min(maxRateChange, Double(size) / 1_000_000 / correctionWindow)
        // Indietro rispetto alla stanza: più veloce. Avanti: più lento.
        return .nudge(rate: drift > 0 ? 1 + change : 1 - change)
    }
}
