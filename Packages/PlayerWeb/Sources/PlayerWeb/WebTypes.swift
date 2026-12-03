import Foundation
import WebKit
import PlayerModels

/// Un brano da dare al motore web.
public struct WebItem: Sendable, Hashable, Codable, Identifiable {
    /// L'identificativo che l'app dà al brano nella sua coda (la `key`, di solito): torna nei richiami.
    public var id: String
    public var videoID: String
    /// La durata che il catalogo dice, in secondi: serve finché la pagina non dice la sua.
    public var durationHint: TimeInterval?
    /// L'album: due brani di fila dello stesso album non si incrociano, con la dissolvenza «intelligente».
    public var albumID: String?

    public init(id: String, videoID: String, durationHint: TimeInterval? = nil, albumID: String? = nil) {
        self.id = id; self.videoID = videoID; self.durationHint = durationHint; self.albumID = albumID
    }

    /// Da quello che `YouTubeMusicSource` ha trovato; `nil` se l'indirizzo non è una pagina di brano del sito.
    public init?(id: String, playable: Playable, albumID: String? = nil) {
        guard let videoID = WebSite.videoID(from: playable.url) else { return nil }
        self.init(id: id, videoID: videoID, durationHint: playable.durationMs.map { Double($0) / 1000 }, albumID: albumID)
    }
}

/// Un comando del sistema (tasti multimediali, Centro di Controllo, app del notch come Charland) arrivato alla pagina:
/// il Mac vede suonare la pagina, non l'app, quindi i comandi li riceve lei e li gira all'app (vedi guard.js).
public enum WebRemoteCommand: Sendable, Equatable {
    case play
    case pause
    case next
    case previous
    /// Al punto, in secondi.
    case seek(TimeInterval)
    /// Avanti o indietro di tanti secondi.
    case skip(TimeInterval)

    /// Dalla forma che manda la pagina: `play`, `pause`, `next`, `previous`, `seek:12.5`, `skip:-10`.
    public init?(page text: String) {
        let parts = text.split(separator: ":", maxSplits: 1).map(String.init)
        switch parts.first {
        case "play": self = .play
        case "pause": self = .pause
        case "next": self = .next
        case "previous": self = .previous
        case "seek":
            guard parts.count == 2, let s = Double(parts[1]), s.isFinite, s >= 0 else { return nil }
            self = .seek(s)
        case "skip":
            guard parts.count == 2, let s = Double(parts[1]), s.isFinite, s != 0 else { return nil }
            self = .skip(s)
        default: return nil
        }
    }
}

/// Quello che il sistema deve leggere di cosa suona (Centro di Controllo, tasti, altre app come Charland): lo scrive
/// l'app nella pagina a ogni brano, perché il sito lo scrive da sé solo quando il brano parte dalla sua interfaccia, e
/// Wavo cambia brano dal programma: senza questo restano titolo e copertina del primo.
public struct WebNowPlaying: Sendable, Equatable {
    public var title: String
    public var artist: String
    public var album: String?
    /// La copertina già scaricata come indirizzo `data:`: la pagina non va a prenderla da un sito suo.
    public var artworkDataURL: String?

    public init(title: String, artist: String, album: String? = nil, artworkDataURL: String? = nil) {
        self.title = title; self.artist = artist; self.album = album; self.artworkDataURL = artworkDataURL
    }

    /// Nella forma che il mondo della pagina costruisce in un `MediaMetadata`.
    var script: [String: Any] {
        var d: [String: Any] = ["title": title, "artist": artist, "album": album ?? ""]
        if let artworkDataURL { d["artwork"] = [["src": artworkDataURL, "sizes": "512x512"]] }
        return d
    }
}

/// Gli indirizzi del sito, in un posto solo.
public enum WebSite {
    public static let host = "music.youtube.com"
    public static let home = URL(string: "https://music.youtube.com/")!
    /// Dove il sito manda chi preme «Accedi».
    public static let signIn = URL(string: "https://accounts.google.com/ServiceLogin?ltmpl=music&service=youtube&continue=https%3A%2F%2Fmusic.youtube.com%2F")!
    /// Gli indirizzi di cui si cancellano i dati uscendo dall'account.
    public static let accountDomains = ["youtube.com", "google.com", "googleusercontent.com", "ggpht.com", "ytimg.com", "googlevideo.com", "gstatic.com"]

    public static func watch(_ videoID: String) -> URL {
        URL(string: "https://music.youtube.com/watch?v=\(videoID)") ?? home
    }

    /// Un identificativo di video ha undici caratteri fra lettere, cifre, trattino e sottolineato: niente altro entra in un indirizzo.
    public static func isVideoID(_ text: String) -> Bool {
        text.count == 11 && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    public static func videoID(from url: URL) -> String? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = parts.host, host == self.host || host == "www.youtube.com" || host == "youtube.com" || host == "youtu.be" else { return nil }
        if host == "youtu.be" {
            let id = String(parts.path.dropFirst())
            return isVideoID(id) ? id : nil
        }
        guard let id = parts.queryItems?.first(where: { $0.name == "v" })?.value, isVideoID(id) else { return nil }
        return id
    }
}

/// Perché il sito non fa suonare. Non si riprova e non si aggira: si dice all'app, che lo dice alla persona.
public struct WebBlockReason: Sendable, Equatable, Codable {
    public enum Kind: String, Sendable, Codable {
        /// Il video non c'è più, è privato o non si può suonare.
        case unavailable
        /// Non disponibile nel paese da cui ci si collega.
        case regionBlocked
        /// Il sito chiede di confermare l'età: serve l'accesso con il proprio account.
        case ageGate
        /// Il sito chiede l'accesso per questo contenuto.
        case signInRequired
        /// Il sito chiede di dimostrare di non essere un programma. Non si risponde: la persona accede col suo account.
        case botCheck
        /// La pagina del consenso torna anche dopo il rifiuto.
        case consentLoop
        /// Il sito ha scritto il suo avviso contro i blocchi di pubblicità: si spegne `blockAds`.
        case adBlockerRefused
        /// Il sito ha fermato l'ascolto per chiedere se c'è ancora qualcuno.
        case idleCheck
    }

    public var kind: Kind
    /// Le parole del sito, quando ci sono.
    public var message: String?

    public init(_ kind: Kind, message: String? = nil) { self.kind = kind; self.message = message }

    /// Vero se la risposta giusta è «accedi col tuo account».
    public var needsSignIn: Bool { kind == .ageGate || kind == .signInRequired || kind == .botCheck }
}

/// Lo stato di una piastra.
public enum WebDeckState: Sendable, Equatable {
    /// Niente caricato.
    case idle
    case loading
    case playing
    case paused
    case buffering
    case ended
    /// Sta passando una pubblicità (muta e veloce con `blockAds`, com'è senza).
    case adPlaying
    case blocked(WebBlockReason)
    case failed(String)

    public var isSettled: Bool {
        switch self {
        case .idle, .loading, .buffering: false
        default: true
        }
    }
}

/// L'orologio con cui si timbrano le posizioni: secondi dall'accensione, lo stesso di `mach_absolute_time`.
public enum WebClock {
    public static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }
}

/// A che punto è il brano, con l'istante in cui lo era: fra un aggiornamento e l'altro il nativo fa i conti da sé.
public struct WebPosition: Sendable, Equatable {
    public var position: TimeInterval
    public var duration: TimeInterval
    /// Quanto corre: zero quando è fermo o sta caricando.
    public var rate: Double
    /// L'istante di `position`, sull'orologio di `WebClock`.
    public var hostTime: TimeInterval
    /// Secondi già scaricati oltre la posizione.
    public var bufferedAhead: TimeInterval

    public init(position: TimeInterval = 0, duration: TimeInterval = 0, rate: Double = 0, hostTime: TimeInterval = WebClock.now(),
                bufferedAhead: TimeInterval = 0) {
        self.position = position; self.duration = duration; self.rate = rate; self.hostTime = hostTime; self.bufferedAhead = bufferedAhead
    }

    public static let zero = WebPosition(position: 0, duration: 0, rate: 0, hostTime: 0)

    /// La posizione a un istante dato, andando avanti alla velocità nota e senza superare la fine.
    public func position(at hostTime: TimeInterval = WebClock.now()) -> TimeInterval {
        guard rate > 0 else { return position }
        // oltre due secondi senza notizie non ci si fida più: meglio fermi che inventare
        let ahead = min(2, max(0, hostTime - self.hostTime)) * rate
        let moved = position + ahead
        return duration > 0 ? min(duration, moved) : moved
    }

    /// Dal messaggio della pagina: `sentAt` è l'ora della pagina (millisecondi dal 1970), che si porta sull'orologio
    /// di qui togliendo il tempo che il messaggio ha messo ad arrivare.
    public static func stamp(sentAtEpochMs: Double?, now: Date = Date(), hostNow: TimeInterval = WebClock.now()) -> TimeInterval {
        guard let sentAtEpochMs, sentAtEpochMs > 0 else { return hostNow }
        let travel = now.timeIntervalSince1970 - sentAtEpochMs / 1000
        // un viaggio negativo o lungo vuol dire orologi che non tornano: vale l'arrivo
        guard travel >= 0, travel < 0.5 else { return hostNow }
        return hostNow - travel
    }
}

/// I livelli che il grafo misura, quando c'è.
public struct WebLevels: Sendable, Equatable {
    /// Falso con la strada «solo volume»: la pagina non può misurare niente.
    public var available: Bool
    public var rms: Double
    public var peak: Double
    /// Sedici bande da 40 Hz a 16 kHz, in dB.
    public var spectrum: [Double]
    /// Quanto sta togliendo il limitatore, in dB (zero o negativo).
    public var reductionDB: Double

    public init(available: Bool = false, rms: Double = 0, peak: Double = 0, spectrum: [Double] = [], reductionDB: Double = 0) {
        self.available = available; self.rms = rms; self.peak = peak; self.spectrum = spectrum; self.reductionDB = reductionDB
    }

    public static let none = WebLevels()
}

/// Per dove passa il suono di una piastra.
public enum WebSoundPath: String, Sendable, Codable {
    /// Dissolvenze e volume percepito col volume dell'elemento. Niente equalizzatore. È la strada di serie: in
    /// WebKit l'elemento del lettore (alimentato da MediaSource) non dà i suoi campioni a Web Audio.
    case elementVolume
    /// Il grafo Web Audio di `sound.js`. Da accendere solo dove la prova di fattibilità dice che il grafo riceve
    /// l'audio: altrimenti il grafo resta muto.
    case graph
}

/// Dove la vista tiene cookie e dati.
public enum WebStore: Sendable, Equatable {
    /// Su disco, con un nome: l'accesso resta fra un avvio e l'altro.
    case persistent(UUID)
    /// Solo in memoria: finisce col processo.
    case nonPersistent

    /// Il nome di serie del deposito su disco.
    public static let defaultIdentifier = UUID(uuidString: "5B0B5D3A-6C1E-4F0B-9E57-2D0A6C4E7F11")!
    public static let standard = WebStore.persistent(defaultIdentifier)

    @MainActor
    public func make() -> WKWebsiteDataStore {
        switch self {
        case .persistent(let identifier): WKWebsiteDataStore(forIdentifier: identifier)
        case .nonPersistent: .nonPersistent()
        }
    }
}
