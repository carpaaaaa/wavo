import AVFoundation
import CoreMedia
import MediaToolbox
import PlayerDSP

/// Un deck: un lettore di sistema con il suo brano e il suo tap.
///
/// Il motore ne tiene due. Ognuno ha la propria catena (guadagno, dissolvenza, equalizzatore, limitatore),
/// con gli stessi parametri e memoria separata: durante una dissolvenza suonano insieme e a sommarli è il sistema.
@MainActor
final class Deck {
    let name: String
    let player = AVPlayer()

    private(set) var item: EngineItem?
    private(set) var playerItem: AVPlayerItem?
    private(set) var context: TapContext?
    private(set) var duration: TimeInterval = 0
    private(set) var isReady = false
    private(set) var hasEnded = false
    private(set) var hasStalled = false
    /// Vero da quando è stato dato il via fino alla prossima fermata.
    private(set) var isStarted = false

    /// I comandi per il tap: si cambiano qui e si mandano con `publishControl()`.
    var control = DeckControl()
    var volume: Float = 1 { didSet { applyVolume() } }
    var isMuted = false { didSet { player.isMuted = isMuted } }
    /// Fattore di rampa in uscita (pausa, salto): moltiplica il volume.
    private(set) var rampFactor: Float = 1

    var onEnded: (@MainActor (Deck) -> Void)?
    var onStalled: (@MainActor (Deck) -> Void)?
    /// Il deck sta sfumando per farsi da parte: chi vuole riusarlo aspetta questo.
    var retirement: Task<Void, Never>?
    private(set) var isRetiring = false
    /// Solo per le prove: se c'è, ogni tap creato registra la sua uscita qui dentro.
    var captureFactory: (@MainActor () -> TapCapture)?

    private let handoffOut: LatestValue<HandoffSnapshot>
    private let handoffIn: LatestValue<HandoffSnapshot>
    private var generation = 0
    private var observers: [NSObjectProtocol] = []
    private var rampTask: Task<Void, Never>?

    /// Quanto prima bisogna programmare una partenza perché il primo campione non vada perso.
    /// Misurato: con 250 ms ogni tanto il sistema ammutolisce i primi millisecondi, da 300 in su mai
    /// (un centinaio di partenze a 44,1, 48 e 96 kHz, a macchina tranquilla).
    /// Questo vale per le ripartenze (ripresa, rete tornata): lì il tap entra comunque con una rampa.
    static let startLead: TimeInterval = 0.32
    /// Per l'inizio di un brano, dove un pezzo perso si sentirebbe: più margine, perché a processore occupato
    /// il sistema ci mette di più a mettersi in moto.
    static let cleanStartLead: TimeInterval = 0.5
    /// Il margine minimo per la partenza del deck successivo, che passa prima da `preroll`.
    static let scheduledLead: TimeInterval = 0.35

    init(name: String, handoffOut: LatestValue<HandoffSnapshot>, handoffIn: LatestValue<HandoffSnapshot>) {
        self.name = name
        self.handoffOut = handoffOut
        self.handoffIn = handoffIn
        // Le partenze sono sempre a un'ora fissata, e quelle il sistema le accetta solo così.
        player.automaticallyWaitsToMinimizeStalling = false
        player.actionAtItemEnd = .pause
        player.allowsExternalPlayback = false
    }

    // MARK: Caricamento

    /// Carica un brano e aspetta che sia pronto a suonare. Lancia `EngineError`.
    func load(_ newItem: EngineItem, eq: EQSettings, control initial: DeckControl, outputDeviceUID: String?) async throws {
        unload()
        generation += 1
        let mine = generation
        item = newItem
        control = initial

        // Le liste HLS non passano dal tap: meglio dirlo subito che suonare senza catena.
        let ext = newItem.url.pathExtension.lowercased()
        if ext == "m3u8" || ext == "m3u" {
            throw EngineError.unsupported("HLS playlists cannot be processed")
        }

        var options: [String: Any] = [:]
        if !newItem.headers.isEmpty && !newItem.url.isFileURL {
            options["AVURLAssetHTTPHeaderFieldsKey"] = newItem.headers
        }
        let asset = AVURLAsset(url: newItem.url, options: options.isEmpty ? nil : options)

        let tracks: [AVAssetTrack]
        let assetDuration: CMTime
        do {
            tracks = try await asset.loadTracks(withMediaType: .audio)
            assetDuration = try await asset.load(.duration)
        } catch {
            guard mine == generation else { throw EngineError.superseded }
            throw EngineError.loadFailed(error.localizedDescription)
        }
        guard mine == generation else { throw EngineError.superseded }
        guard let track = tracks.first else {
            // Un indirizzo che si lascia aprire ma non ha tracce audio proprie è quasi sempre una lista HLS.
            throw EngineError.unsupported("no audio track that can be processed (HLS or not audio)")
        }

        let tapContext = TapContext(control: initial, eq: eq, handoffOut: handoffOut, handoffIn: handoffIn,
                                    capture: captureFactory?())
        guard let tap = tapContext.makeTap() else {
            throw EngineError.loadFailed("could not create the audio processing tap")
        }
        let parameters = AVMutableAudioMixInputParameters(track: track)
        parameters.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]

        let newPlayerItem = AVPlayerItem(asset: asset)
        newPlayerItem.audioMix = mix
        // A velocità normale questo algoritmo non tocca l'audio e ha il ritardo più corto.
        newPlayerItem.audioTimePitchAlgorithm = .varispeed
        playerItem = newPlayerItem
        context = tapContext
        duration = assetDuration.isNumeric ? max(assetDuration.seconds, 0) : (newItem.durationHint ?? 0)
        hasEnded = false
        hasStalled = false
        isStarted = false

        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: newPlayerItem, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.generation == mine else { return }
                self.hasEnded = true
                self.isStarted = false
                self.onEnded?(self)
            }
        })
        observers.append(center.addObserver(forName: AVPlayerItem.playbackStalledNotification, object: newPlayerItem, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.generation == mine else { return }
                self.hasStalled = true
                self.onStalled?(self)
            }
        })

        #if os(macOS)
        player.audioOutputDeviceUniqueID = outputDeviceUID
        #endif
        rampFactor = 1
        applyVolume()
        player.replaceCurrentItem(with: newPlayerItem)

        // Aspetta che il sistema dica "pronto" (o "rotto"). Un controllo ogni 10 ms costa meno di un osservatore
        // e non lascia chiusure in giro.
        var waited = 0.0
        while newPlayerItem.status == .unknown || player.status == .unknown {
            try? await Task.sleep(nanoseconds: 10_000_000)
            waited += 0.01
            guard mine == generation else { throw EngineError.superseded }
            if waited > 30 { throw EngineError.loadFailed("timed out while opening the file") }
        }
        guard mine == generation else { throw EngineError.superseded }
        if newPlayerItem.status == .failed || player.status == .failed {
            let why = newPlayerItem.error?.localizedDescription ?? player.error?.localizedDescription ?? "unknown error"
            throw EngineError.loadFailed(why)
        }
        if duration <= 0, newPlayerItem.duration.isNumeric { duration = max(newPlayerItem.duration.seconds, 0) }
        isReady = true
    }

    /// Lascia andare il brano e il suo tap.
    func unload() {
        generation += 1
        rampTask?.cancel()
        rampTask = nil
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers.removeAll()
        if player.status == .readyToPlay { player.cancelPendingPrerolls() }
        player.pause()
        if playerItem != nil { player.replaceCurrentItem(with: nil) }
        playerItem = nil
        context = nil
        item = nil
        duration = 0
        isReady = false
        isStarted = false
        hasEnded = false
        hasStalled = false
    }

    /// Sfuma sull'uscita, ferma e svuota. Il brano che c'era smette di sentirsi senza clic.
    /// `delay` rimanda l'inizio della discesa: serve a farla finire proprio quando parte il brano nuovo.
    func retire(fade: TimeInterval, delay: TimeInterval = 0) {
        let previous = retirement
        isRetiring = true
        retirement = Task { @MainActor [weak self] in
            await previous?.value
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            guard let self else { return }
            if self.isStarted { await self.rampVolume(to: 0, seconds: fade) }
            self.pauseNow()
            self.unload()
            self.isRetiring = false
        }
    }

    // MARK: Comandi al tap

    func publishControl() {
        context?.control.publish(control)
    }

    func setEQ(_ settings: EQSettings) {
        context?.setEQ(settings)
    }

    // MARK: Trasporto

    /// Il tempo del brano, in secondi.
    var currentTime: TimeInterval {
        guard playerItem != nil else { return 0 }
        // Fra il via e l'ora fissata l'orologio del lettore sta ancora prendendo la rincorsa: il brano è fermo
        // al punto da cui partirà.
        if isStarted, let pendingStart, CMTimeCompare(Self.hostNow, pendingStart.host) < 0 { return pendingStart.media }
        let t = player.currentTime()
        return t.isNumeric ? max(t.seconds, 0) : 0
    }

    private var pendingStart: (media: TimeInterval, host: CMTime)?

    /// L'ora della macchina in cui il brano arriverà a `mediaTime`, se sta suonando.
    func hostTime(forMediaTime mediaTime: TimeInterval) -> CMTime? {
        guard let timebase = playerItem?.timebase, CMTimebaseGetRate(timebase) > 0 else { return nil }
        let host = CMSyncConvertTime(Self.time(mediaTime), from: timebase, to: CMClockGetHostTimeClock())
        return host.isNumeric ? host : nil
    }

    static func time(_ seconds: TimeInterval) -> CMTime {
        CMTime(seconds: seconds, preferredTimescale: 1_000_000)
    }

    static var hostNow: CMTime { CMClockGetTime(CMClockGetHostTimeClock()) }

    /// Porta il lettore a un punto del brano, al campione.
    func seek(to seconds: TimeInterval) async {
        guard let playerItem else { return }
        let target = duration > 0 ? min(max(seconds, 0), duration) : max(seconds, 0)
        hasEnded = false
        _ = await playerItem.seek(to: Self.time(target), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// Prepara il sistema a partire senza esitazioni. Da chiamare prima di una partenza a un'ora fissata.
    func preroll() async {
        guard isReady, player.status == .readyToPlay, playerItem?.status == .readyToPlay else { return }
        _ = await player.preroll(atRate: 1)
    }

    /// Fa partire il brano da `mediaTime` esattamente all'ora `hostTime` (che deve essere almeno `startLead` più avanti).
    func start(atMediaTime mediaTime: TimeInterval, hostTime: CMTime) {
        guard isReady, playerItem != nil else { return }
        hasEnded = false
        hasStalled = false
        isStarted = true
        pendingStart = (mediaTime, hostTime)
        player.setRate(1, time: Self.time(mediaTime), atHostTime: hostTime)
    }

    /// Ferma subito.
    func pauseNow() {
        if player.status == .readyToPlay { player.cancelPendingPrerolls() }
        player.pause()
        isStarted = false
    }

    // MARK: Volume

    private func applyVolume() {
        player.volume = max(0, min(volume * rampFactor, 1))
    }

    /// Imposta il fattore di rampa senza scivolare.
    func setRamp(_ factor: Float) {
        rampTask?.cancel()
        rampTask = nil
        rampFactor = factor
        applyVolume()
    }

    /// Porta il fattore di rampa a `target` in `seconds`, a piccoli passi.
    /// Agisce sull'uscita del lettore, quindi su quello che si sta sentendo adesso: il tap lavora in anticipo
    /// e una rampa fatta lì arriverebbe tardi.
    func rampVolume(to target: Float, seconds: TimeInterval) async {
        rampTask?.cancel()
        let from = rampFactor
        let steps = max(Int(seconds / 0.004), 1)
        let task = Task { @MainActor [weak self] in
            for i in 1...steps {
                try? await Task.sleep(nanoseconds: UInt64(seconds / Double(steps) * 1_000_000_000))
                guard let self, !Task.isCancelled else { return }
                self.rampFactor = from + (target - from) * Float(i) / Float(steps)
                self.applyVolume()
            }
        }
        rampTask = task
        await task.value
    }

    // MARK: Rete

    /// I tratti già scaricati, in secondi.
    var bufferedRanges: [ClosedRange<TimeInterval>] {
        guard let playerItem else { return [] }
        return playerItem.loadedTimeRanges.compactMap { value in
            let r = value.timeRangeValue
            guard r.start.isNumeric, r.duration.isNumeric else { return nil }
            return r.start.seconds...(r.start.seconds + r.duration.seconds)
        }
    }

    /// Se il lettore di sistema ha smesso per un errore, la sua descrizione.
    var failureDescription: String? {
        guard isReady, let playerItem else { return nil }
        if playerItem.status == .failed { return playerItem.error?.localizedDescription ?? "playback failed" }
        if player.status == .failed { return player.error?.localizedDescription ?? "playback failed" }
        return nil
    }

    var isLikelyToKeepUp: Bool {
        guard let playerItem else { return false }
        return playerItem.isPlaybackLikelyToKeepUp || playerItem.isPlaybackBufferFull
    }
}
