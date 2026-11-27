import Foundation
import PlayerDSP
import PlayerAudio

// Il suono: equalizzatore, volume percepito (BS.1770), guadagno di normalizzazione, dissolvenze e passaggi fra brani.

private func coefficienti(_ c: BiquadCoefficients) -> J {
    ["b0": .d(c.b0), "b1": .d(c.b1), "b2": .d(c.b2), "a1": .d(c.a1), "a2": .d(c.a2)]
}

/// Le frequenze a cui si misura la risposta: le bande e i punti in mezzo, da 20 Hz a 20 kHz.
let frequenzeRisposta: [Double] = [20, 31.25, 40, 62.5, 80, 125, 160, 250, 315, 500, 630, 1000, 1250, 2000, 2500, 4000, 5000,
                                   8000, 10000, 12500, 14400, 16000, 18000, 20000]

// MARK: Equalizzatore

func equalizzatore(presets file: URL) throws -> J {
    let preset = try EQPresetLibrary.parse(Data(contentsOf: file))
    let frequenze: [Double] = [32_000, 44_100, 48_000]
    var perFrequenza: [J] = []
    for fs in frequenze {
        let curve: [J] = preset.map { p in
            let bande: [J] = (0..<EQBands.count).map { b in
                let tipo = b == 0 ? "lowShelf" : (b == EQBands.count - 1 ? "highShelf" : "peaking")
                return ["band": .i(b), "frequency": .d(EQBands.frequencies[b]), "type": .s(tipo), "gainDB": j(p.gains[b]),
                        "active": .b(EQBands.isActive(band: b, sampleRate: fs)),
                        "coefficients": coefficienti(EQBands.coefficients(band: b, gainDB: Double(p.gains[b]), sampleRate: fs))]
            }
            let impostazioni = EQSettings(enabled: true, gains: p.gains)
            return ["id": .s(p.id), "gains": j(p.gains), "bands": .a(bande),
                    "responseDB": j(frequenzeRisposta.map { EQDesign.combinedResponseDB(gains: p.gains, at: $0, sampleRate: fs) }),
                    "peakDB": .d(EQDesign.peakDB(gains: p.gains, sampleRate: fs)),
                    "autoPreampDB": .d(EQDesign.autoPreampDB(gains: p.gains, sampleRate: fs)),
                    "effectivePreampDB": .d(EQDesign.effectivePreampDB(impostazioni, sampleRate: fs)),
                    "curveDB": j(EQDesign.responseCurve(impostazioni, frequencies: frequenzeRisposta, sampleRate: fs))]
        }
        perFrequenza.append(["sampleRate": .d(fs), "presets": .a(curve)])
    }

    // una banda sola, a guadagni diversi, con la risposta frequenza per frequenza
    var singole: [J] = []
    for fs in [44_100.0, 48_000.0] {
        for (tipo, f) in [("peaking", 1000.0), ("lowShelf", 31.25), ("highShelf", 16000.0)] {
            for g in [-12.0, -6.0, 0.0, 3.5, 12.0] {
                let c: BiquadCoefficients
                switch tipo {
                case "peaking": c = .peaking(frequency: f, gainDB: g, q: EQBands.peakingQ, sampleRate: fs)
                case "lowShelf": c = .lowShelf(frequency: f, gainDB: g, q: EQBands.shelfQ, sampleRate: fs)
                default: c = .highShelf(frequency: f, gainDB: g, q: EQBands.shelfQ, sampleRate: fs)
                }
                singole.append(["type": .s(tipo), "frequency": .d(f), "gainDB": .d(g), "sampleRate": .d(fs),
                                "q": .d(tipo == "peaking" ? EQBands.peakingQ : EQBands.shelfQ), "coefficients": coefficienti(c),
                                "responseDB": j(frequenzeRisposta.map { c.frequencyResponse(at: $0, sampleRate: fs) })])
            }
        }
    }

    // come si puliscono le impostazioni salvate
    let sporche: [([Float], Float)] = [([15, -20, .nan, 3], 30), ([1, 2], -40), ([], 0), ([Float](repeating: 1, count: 12), 5.5), ([.infinity, -.infinity], .nan)]
    let pulite: [J] = sporche.map { g, pre in
        let s = EQSettings(enabled: true, gains: g, preampDB: pre)
        return ["gainsIn": .a(g.map { $0.isFinite ? .d(Double($0)) : .s($0.isNaN ? "NaN" : ($0 > 0 ? "Infinity" : "-Infinity")) }),
                "preampIn": pre.isFinite ? .d(Double(pre)) : .s("NaN"), "gains": j(s.gains), "preampDB": j(s.preampDB), "isFlat": .b(s.isFlat)]
    }

    return ["header": intestazione("PlayerDSP equaliser: RBJ biquad coefficients (normalised by a0) per band for every preset of spec/eq-presets.json at 32000 (16 kHz band bypassed), 44100 and 48000 Hz; combined magnitude response; peak, automatic and effective preamp; single band cases; settings clean up. Gains are float32 in the engine and written here as the exact double of the float.",
                                   tolleranza: "coefficients 1e-12 relative; responseDB and preamps 1e-9 dB; curveDB is float32: 1e-5 dB"),
            "frequencies": j(EQBands.frequencies), "peakingQ": .d(EQBands.peakingQ), "shelfQ": .d(EQBands.shelfQ), "bypassRatio": .d(EQBands.bypassRatio),
            "gainLimitDB": j(EQBands.gainLimitDB), "responseFrequencies": j(frequenzeRisposta),
            "bySampleRate": .a(perFrequenza), "singleBands": .a(singole), "settings": .a(pulite)]
}

// MARK: Volume percepito

/// Il rumore dei segnali di prova: xorshift32 e il filtro rosa «economico» di Paul Kellet, tutto in conti esatti.
struct RumoreRosa {
    var stato: UInt32
    var b0 = 0.0, b1 = 0.0, b2 = 0.0

    init(seme: UInt32) { stato = seme }

    mutating func bianco() -> Double {
        stato ^= stato << 13
        stato ^= stato >> 17
        stato ^= stato << 5
        return Double(stato) / 4_294_967_296.0 * 2.0 - 1.0
    }

    mutating func rosa() -> Double {
        let w = bianco()
        b0 = 0.99765 * b0 + w * 0.0990460
        b1 = 0.96300 * b1 + w * 0.2965164
        b2 = 0.57000 * b2 + w * 1.0526913
        return b0 + b1 + b2 + w * 0.1848
    }
}

private func seno(_ n: Int, ampiezza: Double, frequenza: Double, fs: Double, fase: Double = 0) -> Float {
    Float(ampiezza * sin(2.0 * Double.pi * frequenza * Double(n) / fs + fase))
}

private func misura(_ nome: String, _ definizione: String, fs: Double, sinistra: [Float], destra: [Float]?, dualMono: Bool = true) -> J {
    let m = LoudnessMeter(sampleRate: fs, channels: destra == nil ? 1 : 2, dualMono: dualMono)
    sinistra.withUnsafeBufferPointer { l in
        if let destra {
            destra.withUnsafeBufferPointer { r in m.process(l.baseAddress!, r.baseAddress!, frames: sinistra.count) }
        } else {
            m.process(l.baseAddress!, nil, frames: sinistra.count)
        }
    }
    return ["name": .s(nome), "definition": .s(definizione), "sampleRate": .d(fs), "channels": .i(destra == nil ? 1 : 2), "dualMono": .b(dualMono),
            "frames": .i(sinistra.count), "integrated": .d(m.integrated), "momentary": .d(m.momentary), "shortTerm": .d(m.shortTerm),
            "samplePeakDB": .d(m.samplePeakDB), "truePeakDB": .d(m.truePeakDB)]
}

func volumePercepito() -> J {
    var segnali: [J] = []
    func db(_ x: Double) -> Double { pow(10, x / 20) }

    for (fs, livello) in [(48_000.0, -20.0), (44_100.0, -23.0), (48_000.0, -3.0)] {
        let n = Int(fs * 10)
        let s = (0..<n).map { seno($0, ampiezza: db(livello), frequenza: 1000, fs: fs) }
        segnali.append(misura("stereo 1 kHz sine at \(livello) dBFS peak, \(Int(fs)) Hz, 10 s",
                              "x[n] = Float(10^(L/20) * sin(2 * pi * 1000 * n / fs)), same on both channels", fs: fs, sinistra: s, destra: s))
    }
    do {
        let fs = 48_000.0, n = 480_000
        let s = (0..<n).map { seno($0, ampiezza: db(-20), frequenza: 1000, fs: fs) }
        segnali.append(misura("mono 1 kHz sine at -20 dBFS, dual mono", "one channel, counted twice", fs: fs, sinistra: s, destra: nil))
        segnali.append(misura("mono 1 kHz sine at -20 dBFS, not dual mono", "one channel, counted once", fs: fs, sinistra: s, destra: nil, dualMono: false))
        segnali.append(misura("silence", "zeros, 10 s stereo", fs: fs, sinistra: [Float](repeating: 0, count: n), destra: [Float](repeating: 0, count: n)))
        let corto = (0..<14_400).map { seno($0, ampiezza: db(-20), frequenza: 1000, fs: fs) }
        segnali.append(misura("300 ms sine (shorter than one block)", "1 kHz at -20 dBFS, 14400 frames", fs: fs, sinistra: corto, destra: corto))
        let gate = (0..<(2 * n)).map { i in seno(i, ampiezza: db(i < n ? -20 : -40), frequenza: 1000, fs: fs) }
        segnali.append(misura("relative gate: 10 s at -20 dBFS then 10 s at -40 dBFS", "1 kHz sine; amplitude switches at n = 480000", fs: fs, sinistra: gate, destra: gate))
        let assoluto = (0..<(2 * n)).map { i in seno(i, ampiezza: db(i < n ? -20 : -90), frequenza: 1000, fs: fs) }
        segnali.append(misura("absolute gate: 10 s at -20 dBFS then 10 s at -90 dBFS", "1 kHz sine; amplitude switches at n = 480000", fs: fs, sinistra: assoluto, destra: assoluto))
        let picco = (0..<n).map { seno($0, ampiezza: 1, frequenza: 12_000, fs: fs, fase: Double.pi / 4) }
        segnali.append(misura("true peak: 12 kHz sine at full scale, phase pi/4", "x[n] = Float(sin(2 * pi * 12000 * n / 48000 + pi / 4)); samples reach only 0.7071",
                              fs: fs, sinistra: picco, destra: picco))
        var rumore = RumoreRosa(seme: 0x1234_5678)
        var l: [Float] = [], r: [Float] = []
        l.reserveCapacity(n); r.reserveCapacity(n)
        for _ in 0..<n {
            l.append(Float(rumore.rosa() * 0.05))
            r.append(Float(rumore.rosa() * 0.05))
        }
        segnali.append(misura("pink-ish noise, seed 0x12345678, 10 s stereo", "see `noise` below: left and right take alternate values of one generator, each scaled by 0.05 then cast to Float",
                              fs: fs, sinistra: l, destra: r))
        var rumore44 = RumoreRosa(seme: 1)
        let fs44 = 44_100.0, n44 = 441_000
        var l44: [Float] = []
        for _ in 0..<n44 { l44.append(Float(rumore44.rosa() * 0.1)) }
        segnali.append(misura("pink-ish noise, seed 1, mono dual, 44100 Hz, 10 s", "one generator, each value scaled by 0.1 then cast to Float", fs: fs44, sinistra: l44, destra: nil))
    }

    // i primi valori del rumore, per controllare il generatore prima del misuratore
    var prova = RumoreRosa(seme: 0x1234_5678)
    let primi: [J] = (0..<8).map { _ in .d(prova.rosa()) }
    var provaBianco = RumoreRosa(seme: 0x1234_5678)
    let bianchi: [J] = (0..<8).map { _ in .d(provaBianco.bianco()) }

    var filtri: [J] = []
    for fs in [44_100.0, 48_000.0, 96_000.0] {
        filtri.append(["sampleRate": .d(fs), "shelf": coefficienti(KWeighting.shelf(sampleRate: fs)), "highPass": coefficienti(KWeighting.highPass(sampleRate: fs)),
                       "responseDB": j(frequenzeRisposta.map { KWeighting.responseDB(at: $0, sampleRate: fs) })])
    }
    let energie: [Double] = [1, 0.5, 1e-3, 1e-30, 1e-31, 0]
    return ["header": intestazione("PlayerDSP.LoudnessMeter (ITU-R BS.1770-4: K weighting, 400 ms blocks every 100 ms, absolute gate -70 LUFS, relative gate -10 LU, 0.1 LU histogram) on synthetic signals fed in one call; KWeighting coefficients. truePeakDB comes from float32 arithmetic.",
                                   tolleranza: "integrated/momentary/shortTerm 0.01 LU; samplePeakDB (float32) 1e-5 dB; truePeakDB (float32) 0.01 dB; coefficients 1e-12 relative; noise generator values exact"),
            "absoluteGate": .d(LoudnessMeter.absoluteGate), "relativeGate": .d(LoudnessMeter.relativeGate),
            "noise": ["algorithm": "state: UInt32 = seed; white(): state ^= state << 13; state ^= state >> 17; state ^= state << 5 (all on UInt32, shifts drop bits); return Double(state) / 4294967296.0 * 2.0 - 1.0. pink(): w = white(); b0 = 0.99765 * b0 + w * 0.0990460; b1 = 0.96300 * b1 + w * 0.2965164; b2 = 0.57000 * b2 + w * 1.0526913; return b0 + b1 + b2 + w * 0.1848 (b0, b1, b2 start at 0, all Double, evaluated left to right).",
                      "seed": .i(0x1234_5678), "firstWhite": .a(bianchi), "firstPink": .a(primi)],
            "sine": "x[n] = Float(amplitude * sin(2.0 * pi * frequency * Double(n) / sampleRate + phase)), amplitude = 10^(dBFS / 20)",
            "kWeighting": .a(filtri), "signals": .a(segnali),
            "energyToLoudness": .a(energie.map { ["energy": .d($0), "lufs": .d(LoudnessMeter.loudness($0))] })]
}

// MARK: Normalizzazione

func normalizzazioneVolume() -> J {
    let traguardi: [J] = NormalizationTarget.allCases.map { ["target": .s($0.rawValue), "lufs": j($0.lufs), "allowsLimiter": .b($0.allowsLimiter)] }
    var guadagni: [J] = []
    for t in NormalizationTarget.allCases {
        for misura in [-30.0, -14.0, -8.0, -60.0, 20.0, -.infinity] {
            for picco in [nil, -0.1, -3.0, -6.0] as [Double?] {
                for limitatore in [true, false] {
                    guadagni.append(["target": .s(t.rawValue), "measuredLUFS": .d(misura), "truePeakDB": j(picco), "limiterAvailable": .b(limitatore),
                                     "gainDB": .d(NormalizationGain.gainDB(measuredLUFS: misura, truePeakDB: picco, target: t, limiterAvailable: limitatore))])
                }
            }
        }
    }
    let album: [[(Double, Double)]] = [[(-14, 200), (-10, 100)], [(-14, 200)], [(-14, 0), (-.infinity, 100)], [], [(-20, 60), (-8, 30), (-14, 300)]]
    let albumJ: [J] = album.map { l in
        ["tracks": .a(l.map { ["lufs": .d($0.0), "duration": .d($0.1)] }), "albumLUFS": j(NormalizationGain.albumLUFS(tracks: l.map { (lufs: $0.0, duration: $0.1) }))]
    }
    let rg: [J] = [-8.0, 0, 4.5].map { ["replayGainDB": .d($0), "lufs": .d(NormalizationGain.lufs(fromReplayGainDB: $0)), "back": .d(NormalizationGain.replayGainDB(fromLUFS: NormalizationGain.lufs(fromReplayGainDB: $0)))] }
    let picchi: [J] = [1.0, 0.5, 0.988553, 1e-8, 1e-9, 0].map { ["linear": .d($0), "dB": .d(NormalizationGain.peakDB(fromLinear: $0))] }
    let decibel: [J] = [-160.0, -60, -6, 0, 6, 12].map { ["dB": .d($0), "linear": .d(Decibels.toLinear($0)), "linearFloat": j(Decibels.toLinear(Float($0)))] }
    return ["header": intestazione("PlayerDSP normalisation (file engine): targets, NormalizationGain.gainDB (gain = target - measured; a positive gain is capped by -1 dBTP minus the true peak, assumed 0 dBTP when unknown, unless the target allows the limiter and the limiter is on; then clamped to [-30, +20]), album loudness, ReplayGain conversions, decibel helpers.",
                                   tolleranza: "1e-9 absolute; decibels[].linearFloat is float32: 1e-5 relative"),
            "peakCeilingDB": .d(NormalizationGain.peakCeilingDB), "replayGainReferenceLUFS": .d(NormalizationGain.replayGainReferenceLUFS),
            "maximumGainDB": .d(NormalizationGain.maximumGainDB), "minimumGainDB": .d(NormalizationGain.minimumGainDB), "decibelFloor": j(Decibels.floor),
            "targets": .a(traguardi), "gain": .a(guadagni), "album": .a(albumJ), "replayGain": .a(rg), "peakFromLinear": .a(picchi), "decibels": .a(decibel)]
}

// MARK: Dissolvenze e passaggi

func dissolvenze() -> J {
    let tempi: [Double] = [-0.1, 0, 0.1, 0.25, 0.5, 0.75, 0.9, 1, 1.1]
    let curve: [J] = [FadeCurve.linear, .equalPower].map { c in
        ["curve": .s(c == .linear ? "linear" : "equalPower"),
         "samples": .a(tempi.map { ["t": .d($0), "gainIn": j(c.gainIn($0)), "gainOut": j(c.gainOut($0))] })]
    }
    let inviluppo = FadeEnvelope(fadeIn: FadeSegment(start: 100, length: 1000, curve: .equalPower),
                                 fadeOut: FadeSegment(start: 5000, length: 2000, curve: .linear))
    let posizioni: [Int64] = [0, 99, 100, 350, 600, 1099, 1100, 3000, 4999, 5000, 5500, 6000, 6999, 7000, 9000]
    let inv: J = ["fadeIn": ["start": 100, "length": 1000, "curve": "equalPower"], "fadeOut": ["start": 5000, "length": 2000, "curve": "linear"],
                  "samples": .a(posizioni.map { ["position": .i(Int($0)), "gain": j(inviluppo.gain(at: $0)), "overlapShare": j(inviluppo.overlapShare(at: $0))] })]

    func voce(_ id: String, album: String?) -> EngineItem { EngineItem(id: id, url: URL(fileURLWithPath: "/dev/null"), albumID: album) }
    typealias Caso = (String, AudioSettings, String?, TrackTiming, String?, TrackTiming, Double?)
    let casi: [Caso] = [
        ("crossfade 6 s, different albums", AudioSettings(crossfadeSeconds: 6), "a", TrackTiming(duration: 200), "b", TrackTiming(duration: 180), nil),
        ("crossfade 6 s, same album, smart on: gapless", AudioSettings(crossfadeSeconds: 6, smartCrossfade: true), "a", TrackTiming(duration: 200), "a", TrackTiming(duration: 180), nil),
        ("crossfade 6 s, same album, smart off", AudioSettings(crossfadeSeconds: 6, smartCrossfade: false), "a", TrackTiming(duration: 200), "a", TrackTiming(duration: 180), nil),
        ("crossfade off", AudioSettings(crossfadeSeconds: 0), "a", TrackTiming(duration: 200), "b", TrackTiming(duration: 180), nil),
        ("crossfade asked above 12 s is clamped", AudioSettings(crossfadeSeconds: 20), "a", TrackTiming(duration: 200), "b", TrackTiming(duration: 180), nil),
        ("short tracks: at most half of each", AudioSettings(crossfadeSeconds: 12), "a", TrackTiming(duration: 10), "b", TrackTiming(duration: 8), nil),
        ("trim silence", AudioSettings(crossfadeSeconds: 4, trimSilence: true), "a", TrackTiming(duration: 200, leadingSilence: 0.5, trailingSilence: 3),
         "b", TrackTiming(duration: 180, leadingSilence: 1.2, trailingSilence: 0), nil),
        ("trim silence on an all silent track", AudioSettings(crossfadeSeconds: 4, trimSilence: true), "a", TrackTiming(duration: 2, trailingSilence: 2),
         "b", TrackTiming(duration: 3, leadingSilence: 3), nil),
        ("late: the crossfade is shortened to start at the earliest time", AudioSettings(crossfadeSeconds: 6), "a", TrackTiming(duration: 200), "b", TrackTiming(duration: 180), 196),
        ("too late: below 20 ms becomes gapless", AudioSettings(crossfadeSeconds: 6), "a", TrackTiming(duration: 200), "b", TrackTiming(duration: 180), 199.99),
        ("no album ids: not the same album", AudioSettings(crossfadeSeconds: 6), nil, TrackTiming(duration: 200), nil, TrackTiming(duration: 180), nil),
        ("empty album id: not the same album", AudioSettings(crossfadeSeconds: 6), "", TrackTiming(duration: 200), "", TrackTiming(duration: 180), nil),
    ]
    let piani: [J] = casi.map { nome, s, albumA, tempoA, albumB, tempoB, presto in
        let p = TransitionPlanner.plan(settings: s, outgoing: voce("out", album: albumA), outgoingTiming: tempoA,
                                       incoming: voce("in", album: albumB), incomingTiming: tempoB, earliestOutgoingStart: presto)
        let fuori = p.outgoingEnvelope(sampleRate: 44_100), dentro = p.incomingEnvelope(sampleRate: 44_100)
        return ["name": .s(nome),
                "settings": ["crossfadeSeconds": .d(s.crossfadeSeconds), "smartCrossfade": .b(s.smartCrossfade), "trimSilence": .b(s.trimSilence)],
                "outgoing": ["albumID": j(albumA), "duration": .d(tempoA.duration), "leadingSilence": .d(tempoA.leadingSilence), "trailingSilence": .d(tempoA.trailingSilence)],
                "incoming": ["albumID": j(albumB), "duration": .d(tempoB.duration), "leadingSilence": .d(tempoB.leadingSilence), "trailingSilence": .d(tempoB.trailingSilence)],
                "earliestOutgoingStart": j(presto),
                "plan": ["kind": .s(p.kind == .gapless ? "gapless" : "crossfade"), "overlap": .d(p.overlap), "outgoingStart": .d(p.outgoingStart),
                         "outgoingEnd": .d(p.outgoingEnd), "incomingStart": .d(p.incomingStart), "curve": .s(p.curve == .linear ? "linear" : "equalPower")],
                "envelopes44100": ["outgoingFadeOut": ["start": .i(Int(fuori.fadeOut.start)), "length": .i(Int(fuori.fadeOut.length))],
                                   "incomingFadeIn": ["start": .i(Int(dentro.fadeIn.start)), "length": .i(Int(dentro.fadeIn.length))]]]
    }
    let anticipi: [J] = [0.0, 6, 12, 20, 25, -3].map { ["crossfadeSeconds": .d($0), "needsNextLead": .d(TransitionPlanner.needsNextLead(crossfadeSeconds: $0))] }
    let rampe: [J] = [44_100.0, 48_000.0, 96_000.0].map { ["sampleRate": .d($0), "rampFrames": .i(AntiClickRamp(sampleRate: $0).rampFrames)] }
    return ["header": intestazione("Fades (file engine): PlayerDSP.FadeCurve gainIn/gainOut (float32), FadeEnvelope.gain/overlapShare, PlayerAudio.TransitionPlanner.plan / needsNextLead, AntiClickRamp length. The web engine uses its own equal power curve on gain (see docs/PLAYER.md).",
                                   tolleranza: "float32 gains 1e-6; times 1e-9; sample positions exact"),
            "manualSkipFade": .d(TransitionPlanner.manualSkipFade), "maximumCrossfade": .d(AudioSettings.maximumCrossfade),
            "curves": .a(curve), "envelope": inv, "plans": .a(piani), "needsNextLead": .a(anticipi), "antiClickRamp": .a(rampe)]
}
