import Testing
import Foundation
@testable import PlayerDSP

@Suite struct EqualizerTests {
    static let rates = [44_100.0, 48_000, 96_000]

    private func gains(_ band: Int, _ value: Float) -> [Float] {
        var g = [Float](repeating: 0, count: 10)
        g[band] = value
        return g
    }

    @Test func leBandeSonoQuelleDelFileCondiviso() {
        #expect(EQBands.frequencies == [31.25, 62.5, 125, 250, 500, 1000, 2000, 4000, 8000, 16000])
        #expect(EQBands.count == 10)
        #expect(EQBands.gainLimitDB == 12)
    }

    @Test func ogniCampanaDaSolaDàIlSuoGuadagnoAlCentro() {
        for rate in Self.rates {
            for band in 1...8 {
                for value: Float in [-12, -6, 3.5, 12] {
                    let got = EQDesign.combinedResponseDB(gains: gains(band, value), at: EQBands.frequencies[band], sampleRate: rate)
                    #expect(abs(got - Double(value)) < 0.2, "banda \(band) a \(rate) Hz: \(got) invece di \(value)")
                }
            }
        }
    }

    @Test func gliScaffaliDannoIlGuadagnoPienoDallaLoroParte() {
        for rate in Self.rates {
            for value: Float in [-12, 6, 12] {
                // Scaffale basso: pieno sotto, metà (in dB) alla frequenza della banda, niente in alto.
                let low = gains(0, value)
                #expect(abs(EQDesign.combinedResponseDB(gains: low, at: 2, sampleRate: rate) - Double(value)) < 0.2)
                #expect(abs(EQDesign.combinedResponseDB(gains: low, at: 31.25, sampleRate: rate) - Double(value) / 2) < 0.2)
                #expect(abs(EQDesign.combinedResponseDB(gains: low, at: 4000, sampleRate: rate)) < 0.2)
                // Scaffale alto: pieno a Nyquist, metà alla frequenza della banda, niente in basso.
                let high = gains(9, value)
                #expect(abs(EQDesign.combinedResponseDB(gains: high, at: rate / 2, sampleRate: rate) - Double(value)) < 0.2)
                #expect(abs(EQDesign.combinedResponseDB(gains: high, at: 16_000, sampleRate: rate) - Double(value) / 2) < 0.2)
                #expect(abs(EQDesign.combinedResponseDB(gains: high, at: 100, sampleRate: rate)) < 0.2)
            }
        }
    }

    @Test func unSenoVeroEsceColGuadagnoDellaBanda() {
        // Stessa verifica ma sull'audio: a 48 kHz ogni frequenza di banda ha un numero intero di campioni per ciclo.
        let rate = 48_000.0
        for band in 1...8 {
            let eq = GraphicEQ(sampleRate: rate, channels: 1)
            eq.set(EQSettings(enabled: true, gains: gains(band, 6), preampDB: 0, autoPreamp: false))
            var x = sine(frequency: EQBands.frequencies[band], amplitude: 0.2, sampleRate: rate, frames: 96_000)
            runMono(&x) { p, n, _ in eq.process(p, nil, frames: n) }
            let out = amplitude(of: x[48_000...], frequency: EQBands.frequencies[band], sampleRate: rate)
            #expect(abs(decibels(out / 0.2) - 6) < 0.2, "banda \(band)")
        }
    }

    @Test func leBandeTroppoAlteRestanoSpente() {
        // A 22,05 kHz il limite è 9922 Hz: 16 kHz è fuori, 8 kHz dentro.
        #expect(!EQBands.isActive(band: 9, sampleRate: 22_050))
        #expect(EQBands.isActive(band: 8, sampleRate: 22_050))
        #expect(EQBands.isActive(band: 9, sampleRate: 44_100))
        #expect(EQDesign.combinedResponseDB(gains: gains(9, 12), at: 9000, sampleRate: 22_050) == 0)
        #expect(EQBands.coefficients(band: 9, gainDB: 12, sampleRate: 22_050) == .identity)

        let eq = GraphicEQ(sampleRate: 22_050, channels: 1)
        eq.set(EQSettings(enabled: true, gains: gains(9, 12), preampDB: 0, autoPreamp: false))
        let original = sine(frequency: 5000, amplitude: 0.5, sampleRate: 22_050, frames: 22_050)
        var x = original
        runMono(&x) { p, n, _ in eq.process(p, nil, frames: n) }
        #expect(Array(x[4000...]) == Array(original[4000...]))
    }

    @Test func curvaPiattaNonToccaNemmenoUnBit() {
        var noise = Noise()
        let original = noise.samples(20_000, amplitude: 0.9)
        for settings in [EQSettings.flat, EQSettings(enabled: true), EQSettings(enabled: false, gains: [6, 6, 6, 6, 6, 6, 6, 6, 6, 6], preampDB: 3)] {
            for channels in [1, 2] {
                let eq = GraphicEQ(sampleRate: 48_000, channels: channels)
                eq.set(settings)
                var l = original, r = original
                runStereo(&l, &r, block: 333) { lp, rp, n, _ in eq.process(lp, channels == 2 ? rp : nil, frames: n) }
                #expect(l == original)
                #expect(r == original)
                #expect(eq.isBypassed)
            }
        }
    }

    @Test func tornataPiattaTornaTrasparente() {
        var noise = Noise(seed: 7)
        let eq = GraphicEQ(sampleRate: 48_000, channels: 2)
        eq.set(EQSettings(enabled: true, gains: [8, 4, 0, -3, 0, 0, 2, 0, 0, 6], preampDB: -2, autoPreamp: false))
        var l = noise.samples(48_000, amplitude: 0.5), r = noise.samples(48_000, amplitude: 0.5)
        runStereo(&l, &r) { lp, rp, n, _ in eq.process(lp, rp, frames: n) }
        #expect(!eq.isBypassed)
        eq.set(.flat)
        // Un secondo per stendere il cambio e far spegnere la memoria dei filtri.
        var l2 = noise.samples(48_000, amplitude: 0.5), r2 = noise.samples(48_000, amplitude: 0.5)
        runStereo(&l2, &r2) { lp, rp, n, _ in eq.process(lp, rp, frames: n) }
        let original = noise.samples(10_000, amplitude: 0.5)
        var l3 = original, r3 = original
        runStereo(&l3, &r3) { lp, rp, n, _ in eq.process(lp, rp, frames: n) }
        #expect(eq.isBypassed)
        #expect(l3 == original)
        #expect(r3 == original)
    }

    @Test func ilGuadagnoAutomaticoGuardaLaCurvaIntera() {
        // Due bande vicine a +6 si sommano: la curva sale ben oltre 6 dB e il guadagno automatico deve saperlo.
        let stacked: [Float] = [0, 0, 0, 6, 6, 6, 0, 0, 0, 0]
        let peak = EQDesign.peakDB(gains: stacked, sampleRate: 48_000)
        #expect(peak > 8)
        #expect(abs(EQDesign.autoPreampDB(gains: stacked, sampleRate: 48_000) + peak) < 1e-9)
        // Solo tagli: non c'è niente da abbassare.
        #expect(EQDesign.autoPreampDB(gains: [-6, -3, 0, 0, 0, 0, 0, 0, -2, -4], sampleRate: 48_000) == 0)
    }

    @Test func colGuadagnoAutomaticoLaCurvaNonSuperaLoZero() {
        var cases: [[Float]] = EQPresetLibrary.all.map(\.gains)
        cases.append([12, 12, 12, 12, 12, 12, 12, 12, 12, 12])
        cases.append([12, -12, 12, -12, 12, -12, 12, -12, 12, -12])
        cases.append([0, 0, 0, 6, 6, 6, 0, 0, 0, 0])
        #expect(cases.count > 20)
        for rate in [22_050.0, 44_100, 48_000, 96_000, 192_000] {
            // Griglia fitta e diversa da quella usata dentro, per non controllare il conto con sé stesso.
            let grid = (0..<3000).map { 1.0 * pow(rate / 2, Double($0) / 2999) }
            for g in cases {
                let settings = EQSettings(enabled: true, gains: g, preampDB: 0, autoPreamp: true)
                let curve = EQDesign.responseCurve(settings, frequencies: grid, sampleRate: rate)
                #expect((curve.max() ?? 0) <= 0.02, "curva sopra lo zero a \(rate) Hz con \(g)")
                // E non abbassa più del necessario: il punto più alto tocca quasi lo zero quando c'è un aumento.
                if g.contains(where: { $0 > 0 }) && EQDesign.peakDB(gains: g, sampleRate: rate) > 0.05 {
                    #expect((curve.max() ?? -99) > -0.1)
                }
            }
        }
    }

    @Test func colGuadagnoAutomaticoUnSenoAFondoScalaNonSatura() {
        let rate = 48_000.0
        let settings = EQSettings(enabled: true, gains: [5, 4.5, 3.5, 2, 0.5, 0, 0, 0, 0, 0], preampDB: 0, autoPreamp: true)
        for f in [31.25, 62.5, 125.0] {
            let eq = GraphicEQ(sampleRate: rate, channels: 1)
            eq.set(settings)
            eq.reset()
            var x = sine(frequency: f, amplitude: 1, sampleRate: rate, frames: 96_000)
            runMono(&x) { p, n, _ in eq.process(p, nil, frames: n) }
            #expect(peak(x[48_000...]) <= 1.001)
        }
    }

    @Test func ilGuadagnoAManoVienePresoSeÈPiùBasso() {
        let boosted = EQSettings(enabled: true, gains: [0, 0, 0, 0, 0, 6, 0, 0, 0, 0], preampDB: -9, autoPreamp: true)
        #expect(EQDesign.effectivePreampDB(boosted, sampleRate: 48_000) == -9)
        let manual = EQSettings(enabled: true, gains: [0, 0, 0, 0, 0, 6, 0, 0, 0, 0], preampDB: 2, autoPreamp: false)
        #expect(EQDesign.effectivePreampDB(manual, sampleRate: 48_000) == 2)
        let auto = EQSettings(enabled: true, gains: [0, 0, 0, 0, 0, 6, 0, 0, 0, 0], preampDB: 2, autoPreamp: true)
        #expect(abs(EQDesign.effectivePreampDB(auto, sampleRate: 48_000) + 6) < 0.01)
    }

    @Test func cambiareIlGuadagnoGeneraleNonFaGradini() {
        // Segnale costante: senza rampa un cambio di guadagno sarebbe un gradino netto.
        let rate = 48_000.0
        let eq = GraphicEQ(sampleRate: rate, channels: 1)
        eq.set(EQSettings(enabled: true, gains: [], preampDB: 0, autoPreamp: false))
        var x = [Float](repeating: 0.5, count: 24_000)
        var changed = false
        runMono(&x, block: 256) { p, n, position in
            if position >= 4096 && !changed {
                eq.set(EQSettings(enabled: true, gains: [], preampDB: -12, autoPreamp: false))
                changed = true
            }
            eq.process(p, nil, frames: n)
        }
        let jump = zip(x.dropFirst(), x).map { abs($0 - $1) }.max() ?? 1
        let total = 0.5 * (1 - pow(10, -12.0 / 20))
        // La discesa è stesa su 20 ms (960 campioni): ogni passo vale un novecentosessantesimo del totale.
        #expect(Double(jump) < total / 960 * 1.5)
        #expect(Double(jump) > 0)
        #expect(abs(Double(x.last!) - 0.5 * pow(10, -12.0 / 20)) < 1e-6)
    }

    @Test func trascinareUnCursoreNonFaClic() {
        // Un seno a 1 kHz mentre la banda a 1 kHz passa da 0 a +12 e poi a -12: la curvatura dell'onda
        // (differenza seconda) non deve mai superare quella del seno più forte che ne esce. Un clic la farebbe schizzare.
        let rate = 48_000.0
        let f = 1000.0
        let eq = GraphicEQ(sampleRate: rate, channels: 1)
        eq.set(EQSettings(enabled: true, gains: [], preampDB: 0, autoPreamp: false))
        var x = sine(frequency: f, amplitude: 0.2, sampleRate: rate, frames: 72_000)
        var stage = 0
        runMono(&x, block: 128) { p, n, position in
            if position >= 12_032 && stage == 0 {
                eq.set(EQSettings(enabled: true, gains: [0, 0, 0, 0, 0, 12, 0, 0, 0, 0], preampDB: 0, autoPreamp: false)); stage = 1
            }
            if position >= 36_096 && stage == 1 {
                eq.set(EQSettings(enabled: true, gains: [0, 0, 0, 0, 0, -12, 0, 0, 0, 0], preampDB: 0, autoPreamp: false)); stage = 2
            }
            eq.process(p, nil, frames: n)
        }
        let loudest = 0.2 * pow(10, 12.0 / 20)
        let w = 2 * Double.pi * f / rate
        let natural = loudest * w * w
        var worst = 0.0
        for i in 2..<x.count {
            worst = max(worst, abs(Double(x[i]) - 2 * Double(x[i - 1]) + Double(x[i - 2])))
        }
        #expect(worst < natural * 1.25, "curvatura \(worst) contro \(natural) naturale")
        // E alla fine il livello è quello nuovo.
        #expect(abs(decibels(amplitude(of: x[60_000...], frequency: f, sampleRate: rate) / 0.2) + 12) < 0.1)
        #expect(abs(decibels(amplitude(of: x[30_000..<36_000], frequency: f, sampleRate: rate) / 0.2) - 12) < 0.1)
    }

    @Test func accendereESpegnereNonFaGradini() {
        // Segnale costante attraverso uno scaffale basso a +12: accendere e spegnere deve salire e scendere piano.
        let rate = 48_000.0
        let eq = GraphicEQ(sampleRate: rate, channels: 1)
        var x = [Float](repeating: 0.2, count: 96_000)
        var stage = 0
        runMono(&x, block: 512) { p, n, position in
            if position >= 8192 && stage == 0 {
                eq.set(EQSettings(enabled: true, gains: [12], preampDB: 0, autoPreamp: false)); stage = 1
            }
            if position >= 48_128 && stage == 1 { eq.set(.flat); stage = 2 }
            eq.process(p, nil, frames: n)
        }
        let jump = zip(x.dropFirst(), x).map { abs($0 - $1) }.max() ?? 1
        #expect(jump < 0.004)
        #expect(abs(x[40_000] - 0.2 * powf(10, 12.0 / 20)) < 0.002)
        #expect(abs(x[95_999] - 0.2) < 1e-5)
    }

    @Test func leImpostazioniAttraversanoIThreadSenzaRompersi() async {
        // Un thread cambia le impostazioni a raffica mentre un altro elabora: niente deve rompersi,
        // e alla fine vale l'ultima consegna. Provato con gli atomici veri e con quelli di ripiego.
        for fallback in [false, true] {
            let eq = GraphicEQ(sampleRate: 48_000, channels: 2, forceFallbackAtomics: fallback)
            let done = Box(false)
            let writer = Task.detached {
                for i in 0..<4000 {
                    let g = Float(i % 25) - 12
                    eq.set(EQSettings(enabled: true, gains: [g, -g, g, -g, g, -g, g, -g, g, -g], preampDB: 0, autoPreamp: i % 2 == 0))
                }
                eq.set(EQSettings(enabled: true, gains: [0, 0, 0, 0, 0, 6, 0, 0, 0, 0], preampDB: 0, autoPreamp: false))
                done.value = true
            }
            let reader = Task.detached { () -> Bool in
                var finite = true
                var l = [Float](repeating: 0, count: 512), r = [Float](repeating: 0, count: 512)
                var phase = 0
                while !done.value {
                    for i in 0..<512 { l[i] = Float(sin(Double(phase + i) * 0.13)) * 0.3; r[i] = l[i] }
                    phase += 512
                    l.withUnsafeMutableBufferPointer { lp in
                        r.withUnsafeMutableBufferPointer { rp in eq.process(lp.baseAddress!, rp.baseAddress!, frames: 512) }
                    }
                    if !l.allSatisfy({ $0.isFinite && abs($0) < 50 }) { finite = false }
                }
                return finite
            }
            await writer.value
            #expect(await reader.value)
            // Dopo l'ultima consegna: un seno a 1 kHz esce a +6 dB.
            var x = sine(frequency: 1000, amplitude: 0.1, sampleRate: 48_000, frames: 96_000)
            var y = x
            runStereo(&x, &y) { lp, rp, n, _ in eq.process(lp, rp, frames: n) }
            #expect(abs(decibels(amplitude(of: x[48_000...], frequency: 1000, sampleRate: 48_000) / 0.1) - 6) < 0.1)
        }
    }

    @Test func laMemoriaDeiFiltriPassaDaUnBranoAlSuccessivo() {
        // Lo stesso audio in un equalizzatore solo, oppure spezzato in due con la memoria passata di mano:
        // deve uscire identico. È quello che serve a non sentire lo stacco fra due brani di un album.
        let rate = 44_100.0
        let settings = EQSettings(enabled: true, gains: [9, 6, 3, 0, -2, 0, 2, 4, 0, 5], preampDB: -3, autoPreamp: false)
        var noise = Noise(seed: 99)
        let source = noise.samples(40_000, amplitude: 0.4)

        let whole = GraphicEQ(sampleRate: rate, channels: 1)
        whole.set(settings); whole.reset()
        var expected = source
        runMono(&expected) { p, n, _ in whole.process(p, nil, frames: n) }

        let first = GraphicEQ(sampleRate: rate, channels: 1)
        let second = GraphicEQ(sampleRate: rate, channels: 1)
        first.set(settings); first.reset()
        second.set(settings); second.reset()
        var a = Array(source[..<17_000]), b = Array(source[17_000...])
        runMono(&a) { p, n, _ in first.process(p, nil, frames: n) }
        var state = [Double](repeating: 0, count: GraphicEQ.stateCount)
        state.withUnsafeMutableBufferPointer { first.copyState(to: $0.baseAddress!) }
        state.withUnsafeBufferPointer { second.loadState(from: $0.baseAddress!) }
        runMono(&b) { p, n, _ in second.process(p, nil, frames: n) }
        #expect(a + b == expected)

        // Senza passare la memoria il secondo pezzo parte diverso: la prova sopra non passa per caso.
        let cold = GraphicEQ(sampleRate: rate, channels: 1)
        cold.set(settings); cold.reset()
        var c = Array(source[17_000...])
        runMono(&c) { p, n, _ in cold.process(p, nil, frames: n) }
        #expect(c != Array(expected[17_000...]))
    }

    @Test func dopoUnResetLeImpostazioniValgonoSubito() {
        let eq = GraphicEQ(sampleRate: 48_000, channels: 1)
        eq.set(EQSettings(enabled: true, gains: [], preampDB: -6, autoPreamp: false))
        eq.reset()
        var x = [Float](repeating: 1, count: 64)
        runMono(&x) { p, n, _ in eq.process(p, nil, frames: n) }
        #expect(abs(x[0] - powf(10, -6.0 / 20)) < 1e-6)
    }
}

@Suite struct EQSettingsTests {
    @Test func iGuadagniSonoSempreDieciEDentroILimiti() {
        #expect(EQSettings(gains: [1, 2]).gains == [1, 2, 0, 0, 0, 0, 0, 0, 0, 0])
        #expect(EQSettings(gains: [Float](repeating: 30, count: 14)).gains == [Float](repeating: 12, count: 10))
        var s = EQSettings()
        s.gains = [-40, .nan, 3]
        #expect(s.gains == [-12, 0, 3, 0, 0, 0, 0, 0, 0, 0])
    }

    @Test func siSalvanoESiRileggono() throws {
        let s = EQSettings(enabled: true, gains: [1, -2, 3, -4, 5, -6, 7, -8, 9, -10], preampDB: -3.5, autoPreamp: false)
        let data = try JSONEncoder().encode(s)
        #expect(try JSONDecoder().decode(EQSettings.self, from: data) == s)
        // Un file vecchio o scritto a mano, con pezzi mancanti, si legge lo stesso.
        let partial = try JSONDecoder().decode(EQSettings.self, from: Data(#"{"enabled":true,"gains":[3,3]}"#.utf8))
        #expect(partial.enabled && partial.gains.count == 10 && partial.autoPreamp)
    }

    @Test func iPresetArrivanoDalFile() throws {
        // Il contenuto del file può cambiare (è condiviso fra le piattaforme): qui si controlla la forma.
        let presets = EQPresetLibrary.all
        #expect(presets.count >= 10)
        let flat = try #require(presets.first)
        #expect(flat.id == "flat")
        #expect(flat.gains == [Float](repeating: 0, count: 10))
        #expect(Set(presets.map(\.id)).count == presets.count)
        for preset in presets {
            #expect(preset.gains.count == 10)
            #expect(preset.gains.allSatisfy { abs($0) <= EQBands.gainLimitDB })
            #expect(!(preset.names["it"] ?? "").isEmpty, "manca il nome italiano di \(preset.id)")
            #expect(!(preset.names["en"] ?? "").isEmpty, "manca il nome inglese di \(preset.id)")
            #expect(preset.name(for: "it") == preset.names["it"])
            // Una lingua che non c'è ripiega sull'inglese.
            #expect(preset.name(for: "xx") == preset.names["en"])
            #expect(EQPresetLibrary.preset(id: preset.id) == preset)
        }
        #expect(EQPresetLibrary.preset(id: "non esiste") == nil)
        let curved = try #require(presets.first { $0.gains.contains { $0 != 0 } })
        let applied = EQSettings().applying(curved)
        #expect(applied.enabled && applied.gains == curved.gains)
    }

    @Test func ilFormatoDelFileDeiPreset() throws {
        let json = #"{"versione":1,"preset":[{"id":"a","it":"Uno","en":"One","db":[1,2,3,4,5,6,7,8,9,10]},{"id":"b","en":"Two","db":[0,0,0,0,0,0,0,0,0,-20]}]}"#
        let parsed = try EQPresetLibrary.parse(Data(json.utf8))
        #expect(parsed.count == 2)
        #expect(parsed[0] == EQPreset(id: "a", names: ["it": "Uno", "en": "One"], gains: [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]))
        #expect(parsed[1].gains.last == -12)
        #expect(parsed[1].name(for: "it") == "Two")
    }

    @Test func laCopiaDeiPresetÈUgualeAlFileCondiviso() throws {
        // Il file condiviso sta nella cartella `spec` in cima al progetto, cinque livelli sopra questo file.
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let shared = root.appendingPathComponent("spec/eq-presets.json")
        let bundled = try #require(EQPresetLibrary.bundledFileURL)
        guard FileManager.default.fileExists(atPath: shared.path) else {
            // Pacchetto usato da solo, senza il resto del progetto: non c'è niente con cui confrontare.
            return
        }
        let a = try Data(contentsOf: shared)
        let b = try Data(contentsOf: bundled)
        #expect(a == b, "Sources/PlayerDSP/Resources/eq-presets.json non è più uguale a spec/eq-presets.json: va ricopiato")
        // Anche la copia nei sorgenti (quella che finisce nel pacchetto alla prossima compilazione).
        var package = URL(fileURLWithPath: #filePath)
        for _ in 0..<3 { package.deleteLastPathComponent() }
        let checkedIn = try Data(contentsOf: package.appendingPathComponent("Sources/PlayerDSP/Resources/eq-presets.json"))
        #expect(a == checkedIn)
    }

    @Test func unFileRottoVieneRifiutato() {
        #expect(throws: (any Error).self) { try EQPresetLibrary.parse(Data("{}".utf8)) }
        #expect(throws: (any Error).self) { try EQPresetLibrary.parse(Data(#"{"preset":[{"id":"x","db":[1,2,3]}]}"#.utf8)) }
    }
}
