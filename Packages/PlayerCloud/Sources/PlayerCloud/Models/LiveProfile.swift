import Foundation
import PlayerModels

// Il profilo vivo: lo stato scritto che scade, la nota veloce di 24 ore, e per un amico cosa sta ascoltando e la
// stanza che ospita. Tutto facoltativo in lettura: un server più vecchio non manda niente di questo.

extension ProfileStatus {
    /// Vero finché non è scaduto. Uno scaduto il server non lo manda più, ma una copia tenuta in memoria sì: si controlla
    /// anche qui, senza rete.
    public func isActive(at now: Date = Date()) -> Bool {
        guard let expiresAt else { return true }
        return expiresAt.date > now
    }

    /// Questo stato se è ancora valido, altrimenti niente.
    public func ifActive(at now: Date = Date()) -> ProfileStatus? {
        isActive(at: now) ? self : nil
    }
}

/// La nota veloce sopra la foto: poche parole (al massimo 60 caratteri) che durano 24 ore da quando si scrivono.
/// La scadenza la mette il server. La vedono gli amici e chi la scrive.
public struct ProfileNote: Codable, Hashable, Sendable {
    /// Il limite del server, in caratteri veri (un'emoji vale uno).
    public static let maxCharacters = 60
    /// Quanto dura, dal momento in cui si scrive.
    public static let lifetime: TimeInterval = 24 * 3600

    public var text: String
    public var expiresAt: ServerTime?
    public var createdAt: ServerTime?

    public init(text: String, expiresAt: ServerTime? = nil, createdAt: ServerTime? = nil) {
        self.text = text; self.expiresAt = expiresAt; self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey {
        case text
        case expiresAt = "expires_at"
        case createdAt = "created_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        expiresAt = try c.decodeIfPresent(ServerTime.self, forKey: .expiresAt)
        createdAt = try c.decodeIfPresent(ServerTime.self, forKey: .createdAt)
    }

    public func isActive(at now: Date = Date()) -> Bool {
        guard !text.isEmpty else { return false }
        guard let expiresAt else { return true }
        return expiresAt.date > now
    }

    /// Questa nota se è ancora valida, altrimenti niente.
    public func ifActive(at now: Date = Date()) -> ProfileNote? {
        isActive(at: now) ? self : nil
    }
}

/// Dove è arrivata una riproduzione adesso, da quello che ha detto l'ultima volta: la posizione di allora più il tempo
/// passato, solo se sta suonando, e mai oltre la fine del brano. Una stima senza chiedere niente al server.
enum PlaybackEstimate {
    static func positionMs(positionMs: Int, playing: Bool, updatedAt: ServerTime, durationMs: Int?, now: Date) -> Int {
        guard playing else { return positionMs }
        let elapsed = max(0, Int((now.timeIntervalSince(updatedAt.date) * 1000).rounded()))
        let position = positionMs + elapsed
        return durationMs.map { min(position, $0) } ?? position
    }
}

/// Cosa sta ascoltando una persona, nel suo profilo (`now_playing`): solo per un amico che condivide. Gli stessi dati
/// di una voce di `GET /v1/friends/activity`, senza l'utente.
public struct NowPlaying: Codable, Hashable, Sendable {
    public var track: Track
    /// Falso se è in pausa o se l'ultimo aggiornamento è vecchio («ultimo ascolto»).
    public var playing: Bool
    /// Dov'era la riproduzione all'istante `updatedAt`.
    public var positionMs: Int
    public var context: PresenceContext?
    public var updatedAt: ServerTime

    public init(track: Track, playing: Bool, positionMs: Int, context: PresenceContext? = nil, updatedAt: ServerTime) {
        self.track = track; self.playing = playing; self.positionMs = positionMs; self.context = context; self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case track, playing, context
        case positionMs = "position_ms"
        case updatedAt = "updated_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        track = try c.track(forKey: .track)
        playing = try c.decodeIfPresent(Bool.self, forKey: .playing) ?? false
        positionMs = try c.decodeIfPresent(Int.self, forKey: .positionMs) ?? 0
        context = try? c.decodeIfPresent(PresenceContext.self, forKey: .context)
        updatedAt = try c.decode(ServerTime.self, forKey: .updatedAt)
    }

    /// Dove dovrebbe essere arrivato adesso: la posizione mandata più il tempo passato, solo se sta suonando, mai
    /// oltre la durata del brano.
    public func estimatedPositionMs(at now: Date = Date()) -> Int {
        PlaybackEstimate.positionMs(positionMs: positionMs, playing: playing, updatedAt: updatedAt, durationMs: track.durationMs, now: now)
    }

    /// Vero se la stima è arrivata in fondo al brano (che si sappia quanto dura): oltre non c'è altro da muovere.
    public func hasReachedEnd(at now: Date = Date()) -> Bool {
        guard playing, let duration = track.durationMs else { return false }
        return estimatedPositionMs(at: now) >= duration
    }
}

/// La stanza che una persona ospita adesso (`jam` nel suo profilo): basta il codice per entrare.
public struct JamHint: Codable, Hashable, Sendable {
    public var code: String

    public init(code: String) { self.code = code }
}
