import AVFoundation
import CoreMedia
import MediaToolbox
import os
import PlayerDSP

private let tapLog = Logger(subsystem: "PlayerAudio", category: "tap")

/// I comandi che il thread principale manda al tap di un deck. Solo numeri: attraversano i thread senza lucchetti.
struct DeckControl: BitwiseCopyable, Sendable, Equatable {
    /// Guadagno di normalizzazione in dB, e in quanti secondi arrivarci se l'audio sta già suonando.
    var gainDB: Float = 0
    var gainGlideSeconds: Float = 0
    var limiterEnabled = true
    var mono = false
    /// Dissolvenze in secondi sul tempo del brano. Lunghezza zero: nessuna.
    var fadeInStart: Double = 0
    var fadeInLength: Double = 0
    var fadeOutStart: Double = 0
    var fadeOutLength: Double = 0
    var curve: FadeCurve = .equalPower
    /// Cambia ogni volta che la prossima partenza deve essere pulita (inizio brano, attacco senza pause):
    /// niente rampa contro i clic. Le altre ripartenze (ripresa, salto) la rampa ce l'hanno.
    var cleanStartToken: UInt32 = 0
    /// Dove finisce il brano, in secondi (negativo: non si sa).
    var endTime: Double = -1
    /// A fine brano lascia la memoria dei filtri al deck che segue, con questo numero.
    var handoffOutToken: UInt32 = 0
    /// Alla prossima partenza prova a prendere la memoria lasciata con questo numero.
    var handoffInToken: UInt32 = 0
    /// Scrive l'uscita nel nastro per livelli e spettro.
    var metering = false
    /// Cambia quando l'entrata in corso va chiusa prima del tempo (salto, uscente fermo): il tap la porta al
    /// pieno in `fadeInReleaseSeconds` partendo dal livello a cui si trova, senza gradino. Lo fa il tap perché
    /// solo lui sa a che punto del brano sta lavorando.
    var fadeInReleaseToken: UInt32 = 0
    var fadeInReleaseSeconds: Double = 0.15
}

/// La memoria dei filtri di un deck a fine brano, per il deck che continua.
struct HandoffSnapshot: BitwiseCopyable, Sendable {
    typealias Row = (Double, Double, Double, Double, Double, Double, Double, Double, Double, Double)
    static let zeroRow: Row = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0)

    var token: UInt32 = 0
    var sampleRate: Double = 0
    var channels: Int32 = 0
    var limiterGain: Double = 1
    var eq: (Row, Row, Row, Row) = (zeroRow, zeroRow, zeroRow, zeroRow)
}

/// Quello che il tap racconta al thread principale.
struct TapStats: BitwiseCopyable, Sendable, Equatable {
    var callbacks: Int64 = 0
    var framesProcessed: Int64 = 0
    var restarts: Int32 = 0
    var handoffsGiven: Int32 = 0
    var handoffsTaken: Int32 = 0
    var running = false
    /// La posizione stimata nel brano del prossimo campione, in campioni.
    var position: Int64 = 0
}

/// Registratore per le prove e per i controlli a mano: tiene da parte l'audio che esce dal tap.
/// La memoria è presa tutta all'inizio; il thread audio ci copia dentro e basta, senza mai aspettare chi legge.
final class TapCapture: @unchecked Sendable {
    struct Segment: Sendable, Equatable {
        /// Dove comincia il tratto dentro la registrazione.
        var index: Int
        /// La posizione stimata nel brano del suo primo campione.
        var position: Int64
        /// L'ora della macchina in cui il tap l'ha elaborato.
        var hostTime: UInt64
        var clean: Bool
        var tookHandoff: Bool
    }

    let capacity: Int
    private let left: UnsafeMutablePointer<Float>
    private let right: UnsafeMutablePointer<Float>
    private let segmentStorage: UnsafeMutablePointer<Segment>
    private static let maxSegments = 256
    private var count = 0
    private var segmentCount = 0
    private var storedSampleRate = 0.0
    private var storedChannels = 0
    private var storedInterleaved = false
    private var storedMaxFrames = 0
    private var storedCallbacks = 0
    private var storedLargestBlock = 0

    init(capacityFrames: Int) {
        capacity = capacityFrames
        left = .allocate(capacity: capacityFrames)
        left.initialize(repeating: 0, count: capacityFrames)
        right = .allocate(capacity: capacityFrames)
        right.initialize(repeating: 0, count: capacityFrames)
        segmentStorage = .allocate(capacity: Self.maxSegments)
        segmentStorage.initialize(repeating: Segment(index: 0, position: 0, hostTime: 0, clean: false, tookHandoff: false), count: Self.maxSegments)
    }

    deinit {
        left.deallocate()
        right.deallocate()
        segmentStorage.deallocate()
    }

    /// Chi scrive (il thread audio) prova a entrare e se trova occupato salta il giro; chi legge aspetta.
    private let gate = AtomicByte.make(0)

    private func tryEnter() -> Bool { gate.tryExchange(1) == 0 }
    private func leave() { while gate.tryExchange(0) == nil {} }

    private func read<T>(_ body: () -> T) -> T {
        while gate.exchange(1) != 0 { Thread.sleep(forTimeInterval: 0.000_2) }
        defer { _ = gate.exchange(0) }
        return body()
    }

    // Thread audio (e preparazione)

    func noteFormat(sampleRate: Double, channels: Int, interleaved: Bool, maxFrames: Int) {
        read {
            self.storedSampleRate = sampleRate
            self.storedChannels = channels
            self.storedInterleaved = interleaved
            self.storedMaxFrames = maxFrames
        }
    }

    func noteCallback(frames: Int) {
        guard tryEnter() else { return }
        storedCallbacks += 1
        if frames > storedLargestBlock { storedLargestBlock = frames }
        leave()
    }

    func beginSegment(position: Int64, clean: Bool, tookHandoff: Bool) {
        guard tryEnter() else { return }
        if segmentCount < Self.maxSegments {
            segmentStorage[segmentCount] = Segment(index: count, position: position, hostTime: mach_absolute_time(), clean: clean, tookHandoff: tookHandoff)
            segmentCount += 1
        }
        leave()
    }

    func append(_ l: UnsafePointer<Float>, _ r: UnsafePointer<Float>?, stride: Int, frames: Int) {
        guard tryEnter() else { return }
        let n = min(frames, capacity - count)
        if n > 0 {
            var index = 0
            for i in 0..<n {
                left[count + i] = l[index]
                right[count + i] = r?[index] ?? l[index]
                index += stride
            }
            count += n
        }
        leave()
    }

    // Chi legge

    var sampleRate: Double { read { storedSampleRate } }
    var channels: Int { read { storedChannels } }
    var interleaved: Bool { read { storedInterleaved } }
    var maxFrames: Int { read { storedMaxFrames } }
    var callbacks: Int { read { storedCallbacks } }
    var largestBlock: Int { read { storedLargestBlock } }
    var frames: Int { read { count } }
    var leftSamples: [Float] { read { Array(UnsafeBufferPointer(start: left, count: count)) } }
    var rightSamples: [Float] { read { Array(UnsafeBufferPointer(start: right, count: count)) } }
    var segments: [Segment] { read { Array(UnsafeBufferPointer(start: segmentStorage, count: segmentCount)) } }
}

/// Lo stato di un tap: la catena del deck e la macchina che capisce cosa sta arrivando.
///
/// Come si comporta il tap sotto `AVPlayer` (osservato su macOS 27, non documentato):
/// - viene chiamato in tempo reale a blocchi di circa 85 ms, anche in pausa e prima della partenza, e in quei
///   momenti riceve zeri esatti; l'audio vero comincia e finisce a metà di un blocco;
/// - i flag di inizio e fine flusso non arrivano mai: una pausa o un salto si riconoscono dall'intervallo di
///   tempo che accompagna i campioni (fermo o discontinuo) e dagli zeri;
/// - tutto l'audio vero passa di qui una volta sola, in ordine, da 130 a 240 ms prima di sentirsi: un cambio
///   di parametri si sente con quel ritardo, e una rampa fatta qui non può servire a una pausa (per quella
///   il motore abbassa il volume del lettore);
/// - chiedere alla sorgente più campioni di quelli da rendere viene rifiutato, e quello che il tap scrive fuori
///   dal brano si perde: un ritardo dentro il tap mangerebbe la coda di ogni brano. Per questo la catena qui
///   non ritarda niente (limitatore senza ritardo).
/// Da qui la regola: gli zeri fuori dal brano non si elaborano, e alla ripartenza la catena riparte pulita.
///
/// Fra due brani attaccati la memoria di equalizzatore e limitatore passa dal tap che finisce a quello che
/// comincia, ma solo se il primo ha già elaborato il suo ultimo blocco quando il secondo elabora il suo primo:
/// i due tap girano su thread diversi e l'ordine dipende da come cadono i loro blocchi. Il motore avvia il
/// secondo deck subito dopo una chiamata del primo per mettere l'ordine dalla parte giusta; nelle prove a
/// macchina tranquilla è riuscito 23 volte su 23 (novembre 2026), ma l'ordine non è garantito e a processore
/// occupato può saltare. Quando non riesce il secondo brano parte coi filtri a zero: con la curva piatta
/// non cambia niente, con i bassi molto alzati si può sentire un piccolo colpo al cambio.
final class TapContext: @unchecked Sendable {
    struct Format: Sendable, Equatable {
        var sampleRate: Double
        var channels: Int
        var maxFrames: Int
        var interleaved: Bool
        /// Falso se il formato non è quello atteso: il tap lascia passare l'audio com'è (e lo scrive nel registro);
        /// le dissolvenze allora le fa il volume del lettore.
        var usable: Bool
    }

    let control: LatestValue<DeckControl>
    let stats = LatestValue(TapStats())
    let capture: TapCapture?
    private let handoffOut: LatestValue<HandoffSnapshot>?
    private let handoffIn: LatestValue<HandoffSnapshot>?

    /// Il cancello fra chi prepara e chi elabora. Il sistema promette che non si accavallano, ma una promessa
    /// non è una barriera di memoria: con questo byte atomico chi elabora prova a entrare e, se trova occupato,
    /// lascia passare l'audio com'è senza aspettare; chi prepara aspetta il suo turno.
    private let gate = AtomicByte.make(0)

    // Lato di controllo (e prepare/unprepare, che non sono in tempo reale): sotto lucchetto.
    private let lock = NSLock()
    private var eqSettings: EQSettings
    private var sharedFormat: Format?
    private var sharedRing: TapeRing?
    private var sharedChain: ProcessingChain?

    // Thread audio. Fra prepare e unprepare lo tocca solo lui.
    private var chain: ProcessingChain?
    private var ring: TapeRing?
    private var format = Format(sampleRate: 0, channels: 0, maxFrames: 0, interleaved: false, usable: false)
    private var ctl: DeckControl
    private var needsApply = true
    private var appliedGainDB = Float.nan
    private var running = false
    private var havePrevious = false
    private var previousEnd: Int64 = 0
    private var position: Int64 = 0
    private var validSilence: Int64 = 0
    private var usedCleanToken: UInt32
    private var usedHandoffIn: UInt32
    private var givenHandoff: UInt32
    private var usedReleaseToken: UInt32
    /// L'entrata accorciata e quella da cui è nata: vale finché il motore non ne arma un'altra.
    private var releasedFadeIn: FadeSegment?
    private var releasedFrom = FadeSegment.none
    private var releasePending = false
    private var snapshot = HandoffSnapshot()
    private var counters = TapStats()

    /// Con l'algoritmo `varispeed` l'intervallo che accompagna un blocco descrive il blocco di prima, e il primo
    /// campione sta 48 campioni dopo la sua fine. Misurato a 44,1, 48 e 96 kHz su macOS 27; su altri sistemi
    /// la stima della posizione può sbagliare di un blocco, e serve solo a dissolvenze e lancette.
    private static let rangeOffset: Int64 = 48

    init(control initial: DeckControl, eq: EQSettings, handoffOut: LatestValue<HandoffSnapshot>?,
         handoffIn: LatestValue<HandoffSnapshot>?, capture: TapCapture? = nil) {
        control = LatestValue(initial)
        ctl = initial
        eqSettings = eq
        self.handoffOut = handoffOut
        self.handoffIn = handoffIn
        self.capture = capture
        // Quello che era armato prima che questo tap nascesse non lo riguarda: chi vuole una partenza pulita
        // cambia il numero dopo.
        usedCleanToken = initial.cleanStartToken
        usedHandoffIn = initial.handoffInToken
        givenHandoff = initial.handoffOutToken
        usedReleaseToken = initial.fadeInReleaseToken
        _ = publicationBarrier.exchange(1)
    }

    // MARK: Lato di controllo

    func setEQ(_ settings: EQSettings) {
        lock.lock()
        eqSettings = settings
        sharedChain?.setEQ(settings)
        lock.unlock()
    }

    /// Il formato che il sistema ha dato al tap, appena si sa.
    var currentFormat: Format? {
        lock.lock()
        defer { lock.unlock() }
        return sharedFormat
    }

    /// Il nastro con l'uscita recente, per livelli e spettro.
    var meterRing: TapeRing? {
        lock.lock()
        defer { lock.unlock() }
        return sharedRing
    }

    // MARK: Preparazione (thread del sistema, non in tempo reale)

    func prepare(maxFrames: Int, description: AudioStreamBasicDescription) {
        let flags = description.mFormatFlags
        let isFloat = description.mFormatID == kAudioFormatLinearPCM
            && flags & kAudioFormatFlagIsFloat != 0
            && flags & kAudioFormatFlagIsBigEndian == 0
            && description.mBitsPerChannel == 32
        let channels = Int(description.mChannelsPerFrame)
        let rate = description.mSampleRate
        let usable = isFloat && (1...2).contains(channels) && rate >= 8000 && rate <= 384_000 && maxFrames > 0
        if !usable {
            // Si sente lo stesso, ma senza catena: va detto, non scoperto a orecchio. Il motore lo legge da `currentFormat`.
            tapLog.error("tap format not handled (\(channels) channels, float32: \(isFloat), \(rate) Hz): audio passes through unprocessed")
        }
        let newFormat = Format(sampleRate: rate, channels: channels, maxFrames: maxFrames,
                               interleaved: flags & kAudioFormatFlagIsNonInterleaved == 0, usable: usable)
        var newChain: ProcessingChain?
        var newRing: TapeRing?
        if usable {
            newChain = ProcessingChain(sampleRate: rate, channels: channels, maxFrames: maxFrames, limiterMode: .blockBounded)
            newRing = TapeRing(minimumFrames: Int(rate * 1.5), channels: channels)
        }
        lock.lock()
        newChain?.setEQ(eqSettings)
        sharedFormat = newFormat
        sharedRing = newRing
        sharedChain = newChain
        lock.unlock()

        enterGate()
        format = newFormat
        chain = newChain
        ring = newRing
        needsApply = true
        appliedGainDB = .nan
        running = false
        havePrevious = false
        validSilence = 0
        capture?.noteFormat(sampleRate: rate, channels: channels, interleaved: newFormat.interleaved, maxFrames: maxFrames)
        leaveGate()
    }

    func unprepare() {
        lock.lock()
        sharedChain = nil
        sharedRing = nil
        lock.unlock()
        enterGate()
        chain = nil
        ring = nil
        running = false
        leaveGate()
    }

    /// Per chi non è in tempo reale: aspetta che il thread audio sia fuori.
    private func enterGate() {
        while gate.exchange(1) != 0 { Thread.sleep(forTimeInterval: 0.000_5) }
    }

    private func leaveGate() {
        _ = gate.exchange(0)
    }

    // MARK: Thread audio

    /// Elabora sul posto i campioni appena presi dalla sorgente. Niente memoria nuova, niente attese.
    func render(_ buffers: UnsafeMutableAudioBufferListPointer, frames: Int, range: CMTimeRange) {
        _ = publicationBarrier.tryLoad()
        // Si entra solo a cancello libero. Occupato (qualcuno sta preparando) o conteso: l'audio passa com'è.
        guard gate.tryExchange(1) == 0 else { return }
        renderInside(buffers, frames: frames, range: range)
        // Uscire non può aspettare nessuno: l'unica contesa possibile dura tre istruzioni dell'altro thread.
        while gate.tryExchange(0) == nil {}
    }

    private func renderInside(_ buffers: UnsafeMutableAudioBufferListPointer, frames: Int, range: CMTimeRange) {
        capture?.noteCallback(frames: frames)
        counters.callbacks &+= 1
        guard let chain, format.usable, frames > 0 else {
            stats.tryPublish(counters)
            return
        }
        if control.take(into: &ctl) || needsApply {
            apply(to: chain)
            needsApply = false
        }

        // I canali: separati (il caso solito) o intrecciati in un buffer solo.
        let ch0: UnsafeMutablePointer<Float>
        var ch1: UnsafeMutablePointer<Float>?
        let stride: Int
        if format.interleaved {
            guard buffers.count >= 1, let base = buffers[0].mData,
                  Int(buffers[0].mDataByteSize) >= frames * format.channels * MemoryLayout<Float>.size else { return }
            ch0 = base.assumingMemoryBound(to: Float.self)
            ch1 = format.channels == 2 ? ch0 + 1 : nil
            stride = format.channels
        } else {
            guard buffers.count >= format.channels, let base = buffers[0].mData,
                  Int(buffers[0].mDataByteSize) >= frames * MemoryLayout<Float>.size else { return }
            ch0 = base.assumingMemoryBound(to: Float.self)
            stride = 1
            if format.channels == 2 {
                guard let second = buffers[1].mData, Int(buffers[1].mDataByteSize) >= frames * MemoryLayout<Float>.size else { return }
                ch1 = second.assumingMemoryBound(to: Float.self)
            }
        }

        // L'intervallo di tempo: fermo (o assente) vuol dire che la sorgente non sta dando audio.
        var rangeStart: Int64 = 0
        var rangeLength: Int64 = 0
        let numeric = range.start.isNumeric && range.duration.isNumeric
        if numeric {
            rangeStart = toFrames(range.start)
            rangeLength = toFrames(range.duration)
        }
        let stalled = !numeric || rangeLength <= 0
        let lead = Self.leadingZeros(ch0, ch1, stride: stride, frames: frames)

        if running {
            if stalled {
                // La sorgente si è fermata dentro questo blocco: in testa c'è ancora audio vero, poi zeri.
                let trail = lead == frames ? frames : Self.trailingZeros(ch0, ch1, stride: stride, frames: frames)
                let n = frames - trail
                if n > 0 { run(chain, ch0, ch1, stride: stride, offset: 0, count: n) }
                if isNearEnd(position) {
                    giveHandoff(chain)
                } else if n > 0 {
                    // Fermata a metà brano (pausa, rete): la coda sfuma invece di troncarsi.
                    chain.fadeOutTail(ch0, ch1, stride: stride, frames: n)
                }
                running = false
                validSilence = 0
            } else if havePrevious && abs(rangeStart - previousEnd) > 2 {
                // Salto nel brano senza una fermata in mezzo: si riparte più sotto.
                running = false
                validSilence = 0
            } else if ctl.handoffOutToken != givenHandoff && isNearEnd(position + Int64(frames)) {
                // Ultimi blocchi del brano: dove l'audio finisce si fotografa la memoria dei filtri per chi segue.
                let trail = lead == frames ? frames : Self.trailingZeros(ch0, ch1, stride: stride, frames: frames)
                let n = frames - trail
                if trail > 0 {
                    if n > 0 { run(chain, ch0, ch1, stride: stride, offset: 0, count: n) }
                    if isNearEnd(position) { giveHandoff(chain) }
                    run(chain, ch0, ch1, stride: stride, offset: n, count: trail)
                } else {
                    run(chain, ch0, ch1, stride: stride, offset: 0, count: frames)
                }
            } else {
                run(chain, ch0, ch1, stride: stride, offset: 0, count: frames)
            }
        }

        if !running && !stalled {
            let blockStart = rangeStart + rangeLength + Self.rangeOffset
            if lead == frames {
                // Zeri con il tempo che avanza. Prima dell'inizio del brano sono rincorsa e non contano;
                // dentro il brano, se durano, è silenzio vero inciso nel file: si riparte senza aspettare un suono.
                validSilence += min(Int64(frames), max(0, blockStart + Int64(frames)))
                if validSilence > Int64(format.sampleRate * 0.3) {
                    begin(chain, at: blockStart + Int64(frames), allowRamp: false)
                }
            } else {
                begin(chain, at: blockStart + Int64(lead), allowRamp: true)
                run(chain, ch0, ch1, stride: stride, offset: lead, count: frames - lead)
            }
        }

        if !stalled {
            havePrevious = true
            previousEnd = rangeStart + rangeLength
        } else {
            havePrevious = false
        }
        counters.running = running
        counters.position = position
        stats.tryPublish(counters)
    }

    private func toFrames(_ time: CMTime) -> Int64 {
        if Double(time.timescale) == format.sampleRate { return time.value }
        return Int64((Double(time.value) / Double(time.timescale) * format.sampleRate).rounded())
    }

    private func isNearEnd(_ p: Int64) -> Bool {
        ctl.endTime > 0 && Double(p) >= (ctl.endTime - 0.25) * format.sampleRate
    }

    private func apply(to chain: ProcessingChain) {
        if ctl.gainDB != appliedGainDB {
            chain.setGain(dB: Double(ctl.gainDB), glideSeconds: running ? Double(ctl.gainGlideSeconds) : 0)
            appliedGainDB = ctl.gainDB
        }
        chain.isLimiterEnabled = ctl.limiterEnabled
        chain.isMono = ctl.mono
        if ctl.fadeInReleaseToken != usedReleaseToken {
            usedReleaseToken = ctl.fadeInReleaseToken
            releasePending = true
        }
        chain.fade = envelope()
    }

    @inline(__always) private func envelope() -> FadeEnvelope {
        var envelope = FadeEnvelope.unity
        let rate = format.sampleRate
        if let fadeIn = fadeInSegment() { envelope.fadeIn = fadeIn }
        if ctl.fadeOutLength > 0 {
            envelope.fadeOut = FadeSegment(start: Int64((ctl.fadeOutStart * rate).rounded()),
                                           length: Int64((ctl.fadeOutLength * rate).rounded()), curve: ctl.curve)
        }
        return envelope
    }

    /// L'entrata chiesta dal motore, accorciata se è stata chiusa prima del tempo.
    private func fadeInSegment() -> FadeSegment? {
        guard ctl.fadeInLength > 0 else {
            releasedFadeIn = nil
            releasePending = false
            return nil
        }
        let rate = format.sampleRate
        let base = FadeSegment(start: Int64((ctl.fadeInStart * rate).rounded()),
                               length: Int64((ctl.fadeInLength * rate).rounded()), curve: ctl.curve)
        // Il motore ha armato un'altra entrata: quella accorciata non vale più.
        if releasedFadeIn != nil, releasedFrom != base { releasedFadeIn = nil }
        // Da fermo la posizione è vecchia: si accorcia alla ripartenza, in `begin`.
        if releasePending, running {
            releasePending = false
            releasedFrom = base
            releasedFadeIn = Self.release(base, at: position, frames: Int64((max(ctl.fadeInReleaseSeconds, 0.001) * rate).rounded()))
        }
        return releasedFadeIn ?? base
    }

    /// Un'entrata che da `position` arriva al pieno in `frames` campioni, partendo dal livello che l'entrata
    /// originale ha lì: stessa curva, solo più stretta. Niente gradino perché le due coincidono in quel punto.
    static func release(_ segment: FadeSegment, at position: Int64, frames: Int64) -> FadeSegment {
        guard segment.length > 0 else { return segment }
        let progress = Double(position - segment.start) / Double(segment.length)
        if progress >= 1 { return segment }
        let frames = max(frames, 1)
        // Non ancora cominciata: comincia dov'era previsto, ma corta.
        if progress <= 0 { return FadeSegment(start: segment.start, length: frames, curve: segment.curve) }
        let length = Double(frames) / (1 - progress)
        let start = Double(position) - progress * length
        return FadeSegment(start: Int64(start.rounded()), length: max(Int64(length.rounded()), 1), curve: segment.curve)
    }

    /// L'audio (ri)comincia da qui: catena pulita, e rampa contro i clic se non è una partenza voluta pulita.
    private func begin(_ chain: ProcessingChain, at start: Int64, allowRamp: Bool) {
        chain.reset()
        position = start
        validSilence = 0
        var clean = !allowRamp
        if ctl.cleanStartToken != usedCleanToken {
            usedCleanToken = ctl.cleanStartToken
            clean = true
        }
        if !clean { chain.beginAntiClickFadeIn() }

        var took = false
        if ctl.handoffInToken != usedHandoffIn {
            usedHandoffIn = ctl.handoffInToken
            // Se chi precede ha già lasciato la sua memoria la si riprende: i filtri continuano invece di ripartire.
            // Se non l'ha ancora lasciata (i due tap girano su thread diversi) si parte da zero.
            if let slot = handoffIn, slot.take(into: &snapshot), snapshot.token == ctl.handoffInToken,
               snapshot.sampleRate == format.sampleRate, Int(snapshot.channels) == format.channels {
                withUnsafeBytes(of: &snapshot.eq) { raw in
                    chain.equalizer.loadState(from: raw.baseAddress!.assumingMemoryBound(to: Double.self))
                }
                chain.limiter.heldGain = snapshot.limiterGain
                took = true
                counters.handoffsTaken &+= 1
            }
        }
        counters.restarts &+= 1
        ring?.markDiscontinuity(position: start)
        capture?.beginSegment(position: start, clean: clean, tookHandoff: took)
        running = true
        // Un'entrata chiusa mentre il tap era fermo si accorcia da qui, dove l'audio riparte davvero.
        if releasePending { chain.fade = envelope() }
    }

    private func giveHandoff(_ chain: ProcessingChain) {
        guard ctl.handoffOutToken != givenHandoff, let slot = handoffOut else { return }
        givenHandoff = ctl.handoffOutToken
        snapshot.token = ctl.handoffOutToken
        snapshot.sampleRate = format.sampleRate
        snapshot.channels = Int32(format.channels)
        snapshot.limiterGain = chain.limiter.heldGain
        withUnsafeMutableBytes(of: &snapshot.eq) { raw in
            chain.equalizer.copyState(to: raw.baseAddress!.assumingMemoryBound(to: Double.self))
        }
        if slot.tryPublish(snapshot) { counters.handoffsGiven &+= 1 }
    }

    private func run(_ chain: ProcessingChain, _ ch0: UnsafeMutablePointer<Float>, _ ch1: UnsafeMutablePointer<Float>?,
                     stride: Int, offset: Int, count: Int) {
        let l = ch0 + offset * stride
        var r: UnsafeMutablePointer<Float>?
        if let ch1 { r = ch1 + offset * stride }
        chain.process(l, r, stride: stride, frames: count, position: position)
        position += Int64(count)
        counters.framesProcessed &+= Int64(count)
        if ctl.metering, let ring {
            ring.write(UnsafePointer(l), r.map { UnsafePointer($0) }, stride: stride, frames: count, endPosition: position)
        }
        capture?.append(UnsafePointer(l), r.map { UnsafePointer($0) }, stride: stride, frames: count)
    }

    private static func leadingZeros(_ ch0: UnsafeMutablePointer<Float>, _ ch1: UnsafeMutablePointer<Float>?, stride: Int, frames: Int) -> Int {
        var i = 0
        var index = 0
        if let ch1 {
            while i < frames && ch0[index] == 0 && ch1[index] == 0 { i += 1; index += stride }
        } else {
            while i < frames && ch0[index] == 0 { i += 1; index += stride }
        }
        return i
    }

    private static func trailingZeros(_ ch0: UnsafeMutablePointer<Float>, _ ch1: UnsafeMutablePointer<Float>?, stride: Int, frames: Int) -> Int {
        var n = 0
        var index = (frames - 1) * stride
        if let ch1 {
            while n < frames && ch0[index] == 0 && ch1[index] == 0 { n += 1; index -= stride }
        } else {
            while n < frames && ch0[index] == 0 { n += 1; index -= stride }
        }
        return n
    }
}

/// Questo oggetto nasce sul thread principale e arriva al thread audio passando per il sistema, che non
/// dichiara come li mette in ordine. Una scrittura atomica alla nascita e una lettura atomica a ogni chiamata
/// rendono esplicito che la nascita viene prima: senza, sarebbe vero solo "di fatto".
private let publicationBarrier = AtomicByte.make(0)

// MARK: Le funzioni che il sistema chiama

private let tapInit: MTAudioProcessingTapInitCallback = { _, clientInfo, storageOut in
    storageOut.pointee = clientInfo
}

private let tapFinalize: MTAudioProcessingTapFinalizeCallback = { tap in
    Unmanaged<TapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
}

private let tapPrepare: MTAudioProcessingTapPrepareCallback = { tap, maxFrames, description in
    // Qui, e mai nel callback audio, si prende la memoria per il formato e la misura di blocco annunciati.
    let context = Unmanaged<TapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    context.prepare(maxFrames: Int(maxFrames), description: description.pointee)
}

private let tapUnprepare: MTAudioProcessingTapUnprepareCallback = { tap in
    let context = Unmanaged<TapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    context.unprepare()
}

private let tapProcess: MTAudioProcessingTapProcessCallback = { tap, numberFrames, _, bufferList, framesOut, flagsOut in
    var flags: MTAudioProcessingTapFlags = 0
    var range = CMTimeRange.invalid
    var got: CMItemCount = 0
    let status = MTAudioProcessingTapGetSourceAudio(tap, numberFrames, bufferList, &flags, &range, &got)
    guard status == noErr else {
        framesOut.pointee = 0
        flagsOut.pointee = 0
        return
    }
    framesOut.pointee = got
    flagsOut.pointee = flags
    guard got > 0 else { return }
    Unmanaged<TapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap))._withUnsafeGuaranteedRef { context in
        context.render(UnsafeMutableAudioBufferListPointer(bufferList), frames: Int(got), range: range)
    }
}

extension TapContext {
    /// Crea il tap del sistema legato a questo stato. Il tap lo tiene in vita finché esiste.
    /// `flags` si cambia solo nelle prove, per far fallire la creazione.
    func makeTap(flags: MTAudioProcessingTapCreationFlags = kMTAudioProcessingTapCreationFlag_PostEffects) -> MTAudioProcessingTap? {
        let retained = Unmanaged.passRetained(self)
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: retained.toOpaque(),
            init: tapInit, finalize: tapFinalize, prepare: tapPrepare, unprepare: tapUnprepare, process: tapProcess)
        var tap: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, flags, &tap)
        guard status == noErr, let tap else {
            // Senza tap nessuno chiamerà la chiusura che rilascia: lo si fa qui, o lo stato resta per sempre.
            retained.release()
            return nil
        }
        return tap
    }
}
