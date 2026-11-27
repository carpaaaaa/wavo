// La seconda prova: non la pagina nuda, ma una piastra della libreria. Stesse regole: niente si vede, niente si sente.
//
//   webcheck --deck [--video <id>] [--then <id>] [--ads]

#if os(macOS)
import AppKit
import WebKit
import PlayerWeb

@MainActor
enum DeckCheck {
    static func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }

    static func round(_ x: Double?) -> Any { x.map { ($0 * 1000).rounded() / 1000 } ?? NSNull() }

    static func brief(_ d: [String: Any]) -> [String: Any] {
        var out: [String: Any] = [:]
        for key in ["element", "paused", "t", "d", "ready", "ahead", "muted", "rate", "ad", "playing", "visibility"] { out[key] = d[key] ?? NSNull() }
        if let sound = d["sound"] as? [String: Any] {
            for key in ["mode", "fade", "hold", "quiet", "elementVolume"] { out["sound." + key] = sound[key] ?? NSNull() }
        }
        return out
    }

    static func run(first: String, second: String, more: [String] = [], blockAds: Bool, cold: Bool = false) async -> [String: Any] {
        let adsOnly = !blockAds
        var facts: [String: Any] = [:]
        let rules = FileManager.default.temporaryDirectory.appendingPathComponent("webcheck-rules-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.createDirectory(at: rules, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rules) }
        let store = WKWebsiteDataStore.nonPersistent()
        let deck = WebDeck(name: "a", dataStore: store,
                           configuration: WebDeck.Configuration(blockAds: blockAds, silent: true, ruleListDirectory: rules))
        defer { deck.invalidate() }

        var t = WebClock.now()
        if adsOnly {
            // senza trattamento della pubblicità: si guarda se il sito ne annuncia e se ne suona, su qualche brano di fila
            var loads: [[String: Any]] = []
            for (index, id) in ([first, second] + more).enumerated() {
                t = WebClock.now()
                let state = await deck.load(videoID: id, autoplay: true)
                var adSamples = 0, samples = 0
                var adSeconds = 0.0
                let end = WebClock.now() + 3
                while WebClock.now() < end || (deck.isAdShowing && adSeconds < 40) {
                    samples += 1
                    if deck.isAdShowing || deck.state == .adPlaying { adSamples += 1; adSeconds += 0.1 }
                    await pause(0.1)
                }
                loads.append(["video": id, "state": "\(state)", "afterWait": "\(deck.state)", "adsAnnounced": deck.adsAnnounced as Any? ?? NSNull(),
                              "samplesWithAd": adSamples, "samples": samples, "loadToFirstAudio": round(deck.timings.loadToFirstAudio),
                              "cold": index == 0, "position": round(deck.position.position())])
                guard state == .playing || state == .adPlaying else { break }
            }
            facts["withoutAdHandling"] = loads
            deck.stop()
            await pause(0.3)
            return facts
        }
        if cold {
            // a freddo: la pagina del sito non è ancora caricata quando si chiede il brano
            let state = await deck.load(videoID: first, autoplay: true)
            facts["coldLoad"] = ["state": "\(state)", "loadToFirstAudio": round(deck.timings.loadToFirstAudio), "returnedAfter": round(WebClock.now() - t)]
            await pause(1)
            deck.stop()
            await pause(0.3)
            return facts
        }
        let warm = await deck.warmUp()
        facts["warmUp"] = ["ok": warm, "seconds": round(WebClock.now() - t), "signedIn": deck.isSignedIn as Any? ?? NSNull(), "state": "\(deck.state)"]
        guard warm else { return facts }

        // 1. un brano, subito
        t = WebClock.now()
        var state = await deck.load(videoID: first, autoplay: true)
        facts["load"] = ["state": "\(state)", "returnedAfter": round(WebClock.now() - t), "loadToFirstAudio": round(deck.timings.loadToFirstAudio)]
        guard state == .playing || state == .adPlaying else { return facts }
        let p0 = deck.position
        await pause(3)
        let p1 = deck.position
        facts["advance"] = ["from": round(p0.position), "to": round(p1.position), "extrapolated": round(deck.position.position()),
                            "duration": round(p1.duration), "loudnessLUFS": round(deck.loudnessLUFS), "adsAnnounced": deck.adsAnnounced as Any? ?? NSNull(),
                            "adShowing": deck.isAdShowing, "page": brief(await deck.diagnostics())]

        // 2. pausa, salto, ripresa
        deck.pause()
        await pause(0.6)
        let paused = brief(await deck.diagnostics())
        deck.seek(to: 60)
        await pause(0.8)
        let sought = deck.position
        let stateAfterSeek = "\(deck.state)"
        deck.play()
        await pause(1.5)
        facts["pauseSeekPlay"] = ["afterPause": paused, "stateAfterSeek": stateAfterSeek, "positionAfterSeek": round(sought.position),
                                  "stateAfterPlay": "\(deck.state)", "positionAfterPlay": round(deck.position.position()),
                                  "playToAudio": round(deck.timings.playToAudio)]

        // 3. un altro brano preparato fermo, poi fatto partire
        t = WebClock.now()
        state = await deck.load(videoID: second, autoplay: false)
        let prepared = brief(await deck.diagnostics())
        let readyAfter = WebClock.now() - t
        await pause(0.5)
        deck.play()
        await pause(1.2)
        facts["prepare"] = ["state": "\(state)", "readyAfter": round(readyAfter), "page": prepared,
                            "playToAudio": round(deck.timings.playToAudio), "stateAfterPlay": "\(deck.state)", "position": round(deck.position.position())]

        // 4. la fine: il brano finisce e la pagina deve restare ferma e chiusa
        let duration = deck.position.duration
        if duration > 10 {
            deck.seek(to: duration - 3)
            let ended = await waitFor(8) { deck.state == .ended }
            await pause(2)
            let info = brief(await deck.diagnostics())
            facts["end"] = ["ended": ended, "state": "\(deck.state)", "twoSecondsLater": info]
        }

        // 5. fermo
        deck.stop()
        await pause(0.5)
        facts["stop"] = ["state": "\(deck.state)", "page": brief(await deck.diagnostics())]
        return facts
    }

    static func waitFor(_ timeout: Double, _ done: () -> Bool) async -> Bool {
        let end = WebClock.now() + timeout
        while WebClock.now() < end {
            if done() { return true }
            await pause(0.05)
        }
        return done()
    }
}
#endif
