import Testing
import Foundation
@testable import PlayerWeb

@Suite struct FadeTests {
    @Test func potenzaCostanteNellIncrocio() {
        for step in 0...100 {
            let p = Double(step) / 100
            let out = FadeCurve.equalPower.gain(from: 1, to: 0, progress: p)
            let into = FadeCurve.equalPower.gain(from: 0, to: 1, progress: p)
            // i due quadrati fanno sempre uno: il volume insieme non scende a metà dissolvenza
            #expect(abs(out * out + into * into - 1) < 1e-12)
            #expect(abs(out - cos(p * .pi / 2)) < 1e-12)
            #expect(abs(into - sin(p * .pi / 2)) < 1e-12)
        }
        #expect(abs(FadeCurve.equalPower.gain(from: 0, to: 1, progress: 0.5) - 0.5.squareRoot()) < 1e-12)
    }

    @Test func estremiEValoriFuoriScala() {
        for curve in FadeCurve.allCases {
            #expect(curve.gain(from: 0.3, to: 0.9, progress: 0) == 0.3)
            #expect(abs(curve.gain(from: 0.3, to: 0.9, progress: 1) - 0.9) < 1e-12)
            #expect(curve.gain(from: 1, to: 0, progress: -4) == 1)
            #expect(abs(curve.gain(from: 1, to: 0, progress: 9)) < 1e-12)
            #expect(abs(curve.gain(from: 1, to: 0, progress: .nan)) < 1e-12)
            // sempre fra i due capi, e sempre nello stesso verso
            var last = 0.3
            for step in 1...50 {
                let g = curve.gain(from: 0.3, to: 0.9, progress: Double(step) / 50)
                #expect(g >= last - 1e-12 && g <= 0.9 + 1e-12)
                last = g
            }
        }
        #expect(FadeCurve.linear.gain(from: 0, to: 1, progress: 0.5) == 0.5)
        #expect(FadeCurve.linear.gain(from: 1, to: 0.2, progress: 0.25) == 0.8)
    }

    @Test func laDissolvenzaCamminaSoloQuandoGlieloSiDice() {
        var ramp = GainRamp(from: 1, to: 0, duration: 4, curve: .equalPower)
        #expect(ramp.value == 1)
        #expect(!ramp.isDone)
        #expect(abs(ramp.advance(by: 2) - cos(.pi / 4)) < 1e-12)
        // una pausa: il tempo non passa, il valore resta
        #expect(abs(ramp.advance(by: 0) - cos(.pi / 4)) < 1e-12)
        #expect(abs(ramp.advance(by: -3) - cos(.pi / 4)) < 1e-12)
        #expect(abs(ramp.advance(by: 5)) < 1e-12)
        #expect(ramp.isDone)
        #expect(ramp.progress == 1)

        var instant = GainRamp(from: 0.2, to: 2, duration: 0, curve: .linear)
        #expect(instant.isDone)
        // il traguardo è tenuto fra zero e uno
        #expect(instant.advance(by: 1) == 1)
    }
}

@Suite struct SoundSettingsTests {
    @Test func ilMessaggioPerLaPagina() throws {
        var settings = WebSoundSettings()
        settings.normalizationGainDB = -3.5
        #expect(settings.message.json() == #"{"eq":false,"gains":[0,0,0,0,0,0,0,0,0,0],"limiter":true,"mono":false,"normalizationGainDB":-3.5,"preampDB":0}"#)

        settings.eqEnabled = true
        settings.gains = [5, 4.5, 3.5, 2, 0.5, 0, 0, 0, 0, 0]
        settings.preampDB = -1
        settings.mono = true
        settings.limiterEnabled = false
        let message = settings.message
        #expect(message.eq && message.mono && !message.limiter)
        #expect(message.gains == [5, 4.5, 3.5, 2, 0.5, 0, 0, 0, 0, 0])
        // il preamplificatore che va alla pagina è quello a mano più quello automatico
        #expect(abs(message.preampDB - (-1 + settings.autoPreampDB)) < 1e-12)
        #expect(settings.autoPreampDB < -5 && settings.autoPreampDB > -9)
        let decoded = try JSONDecoder().decode(WebSoundMessage.self, from: Data(message.json().utf8))
        #expect(decoded == message)
    }

    @Test func guadagniSempreDieciESempreNelLimite() {
        var settings = WebSoundSettings(eqEnabled: true, gains: [40, -40, .nan, 3])
        #expect(settings.clampedGains == [12, -12, 0, 3, 0, 0, 0, 0, 0, 0])
        settings.gains = Array(repeating: 1, count: 14)
        #expect(settings.clampedGains.count == 10)
        settings.normalizationGainDB = .infinity
        #expect(settings.message.normalizationGainDB == 0)
        // equalizzatore spento: niente preamplificatore, né a mano né automatico
        settings.eqEnabled = false
        settings.preampDB = -6
        #expect(settings.message.preampDB == 0)
        #expect(settings.autoPreampDB == 0)
    }

    @Test func leFormuleSonoQuelleDiWebAudio() {
        // una campana a 1 kHz, +12 dB, Q 1,414 a 48 kHz: i numeri che dà il filtro di WebKit per la stessa banda
        var gains = Array(repeating: 0.0, count: 10)
        gains[5] = 12
        #expect(abs(WebEqualizer.responseDB(gains: gains, at: 1000) - 12.0) < 1e-6)
        #expect(abs(WebEqualizer.responseDB(gains: gains, at: 100) - 0.08154921) < 1e-4)
        #expect(abs(WebEqualizer.responseDB(gains: gains, at: 8000) - 0.10568467) < 1e-4)
        // gli scaffali: pieni dalla loro parte, metà guadagno alla frequenza di taglio, niente dall'altra
        var low = Array(repeating: 0.0, count: 10); low[0] = 6
        #expect(abs(WebEqualizer.responseDB(gains: low, at: 5) - 6) < 0.1)
        #expect(abs(WebEqualizer.responseDB(gains: low, at: 31.25) - 3) < 0.05)
        #expect(abs(WebEqualizer.responseDB(gains: low, at: 4000)) < 0.01)
        var high = Array(repeating: 0.0, count: 10); high[9] = -6
        #expect(abs(WebEqualizer.responseDB(gains: high, at: 23_000) + 6) < 0.3)
        #expect(abs(WebEqualizer.responseDB(gains: high, at: 16_000) + 3) < 0.05)
        #expect(abs(WebEqualizer.responseDB(gains: high, at: 100)) < 0.01)
    }

    @Test func ilPreamplificatoreAutomaticoToglieIlPicco() {
        #expect(WebEqualizer.autoPreampDB(gains: Array(repeating: 0, count: 10)) == 0)
        // solo tagli: non c'è niente da togliere
        #expect(WebEqualizer.autoPreampDB(gains: [-4, -3.5, -2.5, -1.5, -0.5, 0, 0, 0, 0, 0]) == 0)
        var one = Array(repeating: 0.0, count: 10); one[5] = 12
        #expect(abs(WebEqualizer.autoPreampDB(gains: one) + 12) < 0.05)
        // bande vicine alzate insieme si sommano: il picco supera il guadagno più alto
        let dance = [4, 5.5, 4, 0, 1.5, 3, 4, 3.5, 3, 0]
        let peak = WebEqualizer.peakDB(gains: dance)
        #expect(peak > 5.5)
        #expect(abs(WebEqualizer.autoPreampDB(gains: dance) + peak) < 1e-12)
    }

    @Test func leBandeSonoQuelleDellaSpecifica() throws {
        #expect(WebEqualizer.frequencies == [31.25, 62.5, 125, 250, 500, 1000, 2000, 4000, 8000, 16000])
        #expect(WebEqualizer.q == 1.414)
        // il file condiviso sta fuori dal pacchetto: se c'è, deve dire le stesse cose, per ogni curva
        let spec = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("spec/eq-presets.json")
        guard let data = try? Data(contentsOf: spec), let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        #expect(object["bande_hz"] as? [Double] == WebEqualizer.frequencies)
        #expect(object["limite_db"] as? Double == WebEqualizer.limitDB)
        let presets = object["preset"] as? [[String: Any]] ?? []
        #expect(presets.count >= 20)
        for preset in presets {
            let gains = try #require(preset["db"] as? [Double])
            #expect(gains.count == 10)
            let settings = WebSoundSettings(eqEnabled: true, gains: gains)
            #expect(settings.clampedGains == gains)
            // dopo il preamplificatore automatico la curva non supera mai zero dB
            #expect(WebEqualizer.peakDB(gains: gains) + settings.autoPreampDB <= 1e-9)
            #expect(settings.autoPreampDB <= 0 && settings.autoPreampDB > -13)
        }
    }

    @Test func gliScriptSonoNelPacchetto() {
        let sound = WebDeck.resource("sound")
        #expect(sound.contains("[31.25, 62.5, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]"))
        #expect(sound.contains("Q = 1.414"))
        #expect(sound.contains("createDynamicsCompressor"))
        #expect(sound.contains("setTargetAtTime"))
        #expect(WebDeck.resource("deck").contains("messageHandlers.deck"))
        #expect(WebDeck.resource("guard").contains("HTMLMediaElement.prototype"))
        #expect(WebDeck.literal("a\"b\n</script>") == #""a\"b\n<\/script>""#)
    }
}

@Suite struct PositionTests {
    @Test func fraUnAggiornamentoELAltroSiCalcola() {
        let playing = WebPosition(position: 10, duration: 200, rate: 1, hostTime: 500)
        #expect(playing.position(at: 500.25) == 10.25)
        #expect(playing.position(at: 499) == 10)
        // senza notizie da più di due secondi non si inventa oltre
        #expect(playing.position(at: 530) == 12)
        let paused = WebPosition(position: 10, duration: 200, rate: 0, hostTime: 500)
        #expect(paused.position(at: 600) == 10)
        let nearEnd = WebPosition(position: 199.5, duration: 200, rate: 1, hostTime: 500)
        #expect(nearEnd.position(at: 501) == 200)
        let fast = WebPosition(position: 0, duration: 0, rate: 2, hostTime: 500)
        #expect(fast.position(at: 500.5) == 1)
    }

    @Test func ilTimbroToglieIlViaggioDelMessaggio() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        // partito otto millisecondi fa: l'istante è otto millisecondi prima dell'arrivo
        let sent = (1_800_000_000 - 0.008) * 1000
        #expect(abs(WebPosition.stamp(sentAtEpochMs: sent, now: now, hostNow: 77) - 76.992) < 1e-6)
        // orologi che non tornano (viaggio negativo o troppo lungo): vale l'arrivo
        #expect(WebPosition.stamp(sentAtEpochMs: (1_800_000_000 + 2) * 1000, now: now, hostNow: 77) == 77)
        #expect(WebPosition.stamp(sentAtEpochMs: (1_800_000_000 - 9) * 1000, now: now, hostNow: 77) == 77)
        #expect(WebPosition.stamp(sentAtEpochMs: nil, now: now, hostNow: 77) == 77)
    }
}

@Suite struct PageInfoTests {
    typealias Kind = WebBlockReason.Kind

    func kind(_ status: String, reason: String? = nil, sub: String? = nil, age: Bool = false, wall: Bool = false, inCountry: Bool? = nil) -> Kind {
        WebPageInfo.classify(status: status, reason: reason, subreason: sub, ageGate: age, enforcement: wall, inCountry: inCountry).kind
    }

    @Test func iMotiviDelRifiuto() {
        #expect(kind("ERROR", reason: "Video unavailable") == .unavailable)
        #expect(kind("UNPLAYABLE", reason: "This video is not available") == .unavailable)
        #expect(kind("UNPLAYABLE", reason: "Video unavailable", sub: "The uploader has not made this video available in your country") == .regionBlocked)
        #expect(kind("UNPLAYABLE", reason: "Video non disponibile", inCountry: false) == .regionBlocked)
        #expect(kind("LOGIN_REQUIRED", reason: "Sign in to confirm you’re not a bot") == .botCheck)
        #expect(kind("LOGIN_REQUIRED", reason: "Accedi per confermare che non sei un bot") == .botCheck)
        #expect(kind("LOGIN_REQUIRED", reason: "Sign in to confirm your age", age: true) == .ageGate)
        #expect(kind("LOGIN_REQUIRED", reason: "This video is private") == .signInRequired)
        #expect(kind("AGE_VERIFICATION_REQUIRED") == .ageGate)
        #expect(kind("CONTENT_CHECK_REQUIRED") == .ageGate)
        #expect(kind("LIVE_STREAM_OFFLINE") == .unavailable)
        #expect(kind("OK", wall: true) == .adBlockerRefused)
        let reason = WebPageInfo.classify(status: "UNPLAYABLE", reason: "A", subreason: "B", ageGate: false, enforcement: false, inCountry: nil)
        #expect(reason.message == "A B")
        #expect(WebBlockReason(.botCheck).needsSignIn && WebBlockReason(.ageGate).needsSignIn && !WebBlockReason(.regionBlocked).needsSignIn)
    }

    @Test func laRispostaParlaDelVideoGiusto() throws {
        let ok = try JSONDecoder().decode(WebPageInfo.self, from: Data(#"{"ready":true,"api":true,"videoId":"BSTsnWoslP4","responseVideoId":"BSTsnWoslP4","status":"OK","loudnessDb":-4.88,"adsAnnounced":false}"#.utf8))
        #expect(ok.speaks(of: "BSTsnWoslP4"))
        #expect(!ok.speaks(of: "xQQxllqJXLc"))
        #expect(ok.block == nil)
        // la risposta del brano di prima non vale per quello nuovo
        let stale = try JSONDecoder().decode(WebPageInfo.self, from: Data(#"{"ready":true,"api":true,"videoId":"xQQxllqJXLc","responseVideoId":"BSTsnWoslP4","status":"OK"}"#.utf8))
        #expect(!stale.speaks(of: "xQQxllqJXLc"))
        // un video rifiutato non ha i suoi dettagli: vale l'identificativo che il lettore dice di avere
        let refused = try JSONDecoder().decode(WebPageInfo.self, from: Data(#"{"ready":true,"api":true,"videoId":"aaaaaaaaaaa","status":"ERROR","reason":"Video unavailable"}"#.utf8))
        #expect(refused.speaks(of: "aaaaaaaaaaa"))
        #expect(refused.block?.kind == .unavailable)
        #expect(refused.block?.message == "Video unavailable")
        let empty = try JSONDecoder().decode(WebPageInfo.self, from: Data(#"{"ready":false}"#.utf8))
        #expect(!empty.speaks(of: "aaaaaaaaaaa"))
    }
}

@Suite struct AdsTests {
    @Test func leRegoleSonoUnaListaValida() throws {
        let data = Data(WebAds.encodedRules.utf8)
        let rules = try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        #expect(rules.count == WebAds.paths.count + 1 + 2 + WebAds.adHosts.count + 1)
        for rule in rules {
            let trigger = try #require(rule["trigger"] as? [String: Any])
            let filter = try #require(trigger["url-filter"] as? String)
            #expect(throws: Never.self) { _ = try NSRegularExpression(pattern: filter) }
            #expect((rule["action"] as? [String: Any])?["type"] is String)
        }
        // l'eccezione per la prova del sito viene dopo i blocchi, se no non li supera
        #expect((rules.last?["action"] as? [String: Any])?["type"] as? String == "ignore-previous-rules")
        let filters = rules.compactMap { ($0["trigger"] as? [String: Any])?["url-filter"] as? String }
        // i percorsi delle pubblicità sì, quelli del brano mai
        func blocked(_ url: String) -> Bool {
            filters.dropLast().contains { (try? NSRegularExpression(pattern: $0))?.firstMatch(in: url, range: NSRange(url.startIndex..., in: url)) != nil }
        }
        #expect(blocked("https://music.youtube.com/api/stats/ads?ver=2"))
        #expect(blocked("https://www.youtube.com/pagead/viewthroughconversion/1"))
        #expect(blocked("https://music.youtube.com/api/stats/qoe?cpn=x&adformat=15_2"))
        #expect(blocked("https://googleads.g.doubleclick.net/pagead/id"))
        #expect(!blocked("https://music.youtube.com/api/stats/qoe?cpn=x&fmt=251"))
        #expect(!blocked("https://music.youtube.com/youtubei/v1/player?prettyPrint=false"))
        #expect(!blocked("https://music.youtube.com/youtubei/v1/search?prettyPrint=false"))
        #expect(!blocked("https://rr3---sn-abc.googlevideo.com/videoplayback?expire=1"))
        #expect(!blocked("https://music.youtube.com/watch?v=BSTsnWoslP4"))
    }

    @Test func gliScriptLavoranoSoloSulSito() {
        let page = WebAds.page(hosts: WebAds.hosts)
        #expect(page.contains(#"["music.youtube.com"].indexOf(location.hostname) < 0"#))
        for key in ["adPlacements", "adSlots", "playerAds", "adBreakHeartbeatParams"] { #expect(page.contains(key)) }
        let skipper = WebAds.skipper(hosts: WebAds.hosts)
        #expect(skipper.contains("ad-showing"))
        // non salta mai avanti nel brano: solo muto e veloce
        #expect(!skipper.contains("currentTime"))
        #expect(WebAds.fingerprint("a") != WebAds.fingerprint("b"))
        #expect(WebAds.fingerprint(WebAds.encodedRules) == WebAds.fingerprint(WebAds.encodedRules))
    }
}
