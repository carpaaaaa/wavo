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
    /// Si rifà dopo un errore: un `AVPlayer` fallito non suona più.
    private(set) var player = AVPlayer()
    /// Quante volte il lettore è stato rifatto (per le prove).
    private(set) var playerRebuilds = 0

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
    /// Il sistema dice che il brano non arriverà in fondo (rete, file rovinato).
    var onFailed: (@MainActor (Deck) -> Void)?
    /// L'ultimo resoconto del tap letto dal thread principale. Chi lo legge passa da `refreshStats`: la casella
    /// ammette un lettore solo e chi la svuota toglierebbe la novità agli altri.
    private(set) var lastStats = TapStats()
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
    /// L'errore detto dal sistema a brano avviato.
    private var failureMessage: String?
    /// Dopo un errore il prossimo brano parte con un lettore nuovo.
    private var needsFreshPlayer = false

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
        Self.configure(player)
    }

    private static func configure(_ player: AVPlayer) {
        // Le partenze sono sempre a un'ora fissata, e quelle il sistema le accetta solo così.
        player.automaticallyWaitsToMinimizeStalling = false
        player.actionAtItemEnd = .pause
        player.allowsExternalPlayback = false
    }

    /// Butta il lettore e ne prende uno nuovo con le stesse regolazioni (volume e muto compresi: uno nuovo
    /// nascerebbe a volume pieno).
    func rebuildPlayer() {
        let old = player
        if old.status == .readyToPlay { old.cancelPendingPrerolls() }
        old.pause()
        old.replaceCurrentItem(with: nil)
        let fresh = AVPlayer()
        Self.configure(fresh)
        fresh.isMuted = isMuted
        fresh.volume = max(0, min(volume * rampFactor, 1))
        #if os(macOS)
        fresh.audioOutputDeviceUniqueID = old.audioOutputDeviceUniqueID
        #endif
        player = fresh
        needsFreshPlayer = false
        playerRebuilds += 1
    }

    /// Da chiamare quando il brano di questo deck si è rotto: il lettore non verrà riusato.
    func noteFailure() {
        needsFreshPlayer = true
    }

    // MARK: Caricamento

    /// Carica un brano e aspetta che sia pronto a suonare. Lancia `EngineError`.
    func load(_ newItem: EngineItem, eq: EQSettings, control initial: DeckControl, outputDeviceUID: String?) async throws {
        unload()
        if needsFreshPlayer || player.status == .failed { rebuildPlayer() }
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
            throw EngineError.loadFailed(Self.describe(error))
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
        observers.append(center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: newPlayerItem, queue: .main) { [weak self] note in
            // Il testo si prende qui: la notifica non attraversa l'isolamento.
            let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            let message = error.map { Deck.describe($0) } ?? "playback failed before the end"
            MainActor.assumeIsolated {
                guard let self, self.generation == mine else { return }
                self.failureMessage = message
                self.needsFreshPlayer = true
                self.onFailed?(self)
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
            needsFreshPlayer = true
            let why = (newPlayerItem.error ?? player.error).map { Self.describe($0) } ?? "unknown error"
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
        failureMessage = nil
        lastStats = TapStats()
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

    /// Vero se l'orologio del brano sta andando: solo allora un tempo del brano ha un'ora della macchina.
    var isClockRunning: Bool {
        guard let timebase = playerItem?.timebase else { return false }
        return CMTimebaseGetRate(timebase) > 0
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

    /// Vero se il tap di questo deck non può fare le dissolvenze (formato che la catena non tratta): le fa il
    /// volume del lettore. Finché il formato non si sa, si presume che il tap sappia sfumare.
    var needsVolumeFades: Bool {
        guard let format = context?.currentFormat else { return false }
        return !format.usable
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
    /// e una rampa fatta lì arriverebbe tardi. Con `.equalPower` sale col seno e scende col coseno, come le
    /// dissolvenze del tap (serve quando il tap non le può fare).
    func rampVolume(to target: Float, seconds: TimeInterval, curve: FadeCurve = .linear) async {
        rampTask?.cancel()
        let from = rampFactor
        // Passi di 4 ms, ma al più 400: una discesa lunga non sveglia il thread principale 250 volte al secondo.
        // Il punto della curva si prende dal tempo passato davvero: i sonni durano sempre un po' di più e,
        // contando i passi, una dissolvenza di qualche secondo finirebbe in ritardo.
        let step = max(seconds / 400, 0.004)
        let rising = target > from
        let started = Date()
        let task = Task { @MainActor [weak self] in
            var x = 0.0
            while x < 1 {
                try? await Task.sleep(nanoseconds: UInt64(min(step, seconds) * 1_000_000_000))
                guard let self, !Task.isCancelled else { return }
                x = seconds > 0 ? min(Date().timeIntervalSince(started) / seconds, 1) : 1
                let shape = curve == .linear ? Float(x) : (rising ? curve.gainIn(x) : 1 - curve.gainOut(x))
                self.rampFactor = from + (target - from) * shape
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
        if let failureMessage { return failureMessage }
        if playerItem.status == .failed { return playerItem.error.map { Self.describe($0) } ?? "playback failed" }
        if player.status == .failed { return player.error.map { Self.describe($0) } ?? "playback failed" }
        return nil
    }

    /// La descrizione di un errore del sistema, con lo stato HTTP se l'errore lo porta con sé.
    nonisolated static func describe(_ error: Error) -> String {
        let text = error.localizedDescription
        guard let status = httpStatus(in: error as NSError), !text.contains("\(status)") else { return text }
        return "\(text) (HTTP \(status))"
    }

    /// Uno stato HTTP d'errore sepolto nella catena dell'errore, se c'è. Il sistema lo scrive solo come testo,
    /// nella descrizione di un errore interno ("HTTP 404: File Not Found" all'apertura; per un 403 niente).
    nonisolated static func httpStatus(in error: NSError) -> Int? {
        var current: NSError? = error
        var depth = 0
        while let e = current, depth < 8 {
            for text in [e.userInfo["NSDescription"] as? String, e.localizedDescription] {
                if let text, let status = httpStatus(in: text) { return status }
            }
            current = e.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return nil
    }

    /// "HTTP 403" dentro un testo, solo per gli stati d'errore.
    nonisolated static func httpStatus(in text: String) -> Int? {
        guard let range = text.range(of: #"HTTP [45][0-9][0-9]"#, options: .regularExpression) else { return nil }
        return Int(text[range].suffix(3))
    }

    /// Lo stato HTTP d'errore più recente che il sistema ha annotato per questo brano, se c'è. Per i file
    /// scaricati a pezzi (non HLS) a metà brano non ne annota nessuno (provato con 403 e connessione chiusa).
    var lastHTTPStatus: Int? {
        if let error = playerItem?.error, let status = Self.httpStatus(in: error as NSError) { return status }
        for event in (playerItem?.errorLog()?.events ?? []).reversed() {
            if (400..<600).contains(event.errorStatusCode) { return event.errorStatusCode }
            if let comment = event.errorComment, let status = Self.httpStatus(in: comment) { return status }
        }
        return nil
    }

    /// Aggiorna `lastStats` se il tap ha pubblicato qualcosa di nuovo. Vero se c'era una novità.
    @discardableResult
    func refreshStats() -> Bool {
        guard let context else { return false }
        return context.stats.take(into: &lastStats)
    }

    /// Di quanto il tap lavora in anticipo su quello che si sente, in secondi, se lo si sa: un cambio ai
    /// comandi del tap si sente dopo questo tempo.
    var tapLead: TimeInterval? {
        refreshStats()
        guard lastStats.running, let format = context?.currentFormat, format.usable, format.sampleRate > 0 else { return nil }
        let lead = Double(lastStats.position) / format.sampleRate - currentTime
        return (0...1).contains(lead) ? lead : nil
    }

    var isLikelyToKeepUp: Bool {
        guard let playerItem else { return false }
        return playerItem.isPlaybackLikelyToKeepUp || playerItem.isPlaybackBufferFull
    }
}
