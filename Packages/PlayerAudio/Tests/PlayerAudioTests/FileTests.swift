import AVFoundation
import Foundation
import MediaPlayer
import Testing
@testable import PlayerAudio
@testable import PlayerDSP

extension OneAtATime {
    @Suite struct LocalFileTests {
        @Test func unWavSenzaTagDàDurataFormatoENomeDelFile() async throws {
            let scratch = Scratch()
            let url = scratch.writeTone("Un brano qualunque.wav", frequency: 440, dBFS: -12, seconds: 1.5, sampleRate: 48_000)
            let info = try await LocalFileReader.read(url)
            #expect(abs(info.duration - 1.5) < 0.001)
            #expect(info.sampleRate == 48_000)
            #expect(info.channels == 2)
            #expect(info.title == nil)
            #expect(info.displayTitle == "Un brano qualunque")
            #expect(info.artwork == nil)
            #expect(info.isrc == nil)
            #expect(info.loudnessLUFS == nil)
        }

        @Test func iTagDiUnFileM4A() async throws {
            // Il file con i tag lo si costruisce qui: dal WAV generato a un M4A con titolo, artista, album e numero di traccia.
            guard #available(macOS 15, iOS 18, *) else { return }
            let scratch = Scratch()
            let wav = scratch.writeTone("source.wav", frequency: 1000, dBFS: -12, seconds: 2)
            let output = scratch.url("tagged.m4a")
            let session = try #require(AVAssetExportSession(asset: AVURLAsset(url: wav), presetName: AVAssetExportPresetAppleM4A))
            func tag(_ identifier: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
                let item = AVMutableMetadataItem()
                item.identifier = identifier
                item.value = value as NSString
                item.extendedLanguageTag = "und"
                return item
            }
            // Il numero di traccia dei file M4A: chiave `trkn`, otto byte col numero al terzo e quarto.
            let track = AVMutableMetadataItem()
            track.identifier = AVMetadataIdentifier("itsk/trkn")
            track.value = Data([0, 0, 0, 7, 0, 12, 0, 0]) as NSData
            track.dataType = kCMMetadataBaseDataType_RawData as String
            session.metadata = [
                tag(.commonIdentifierTitle, "Titolo di prova"),
                tag(.commonIdentifierArtist, "Artista di prova"),
                tag(.commonIdentifierAlbumName, "Album di prova"),
                track,
            ]
            try await session.export(to: output, as: .m4a)

            let info = try await LocalFileReader.read(output)
            #expect(info.title == "Titolo di prova")
            #expect(info.artist == "Artista di prova")
            #expect(info.album == "Album di prova")
            #expect(info.displayTitle == "Titolo di prova")
            #expect(abs(info.duration - 2) < 0.1)
            #expect(info.trackNumber == 7)
            // E il file compresso si misura come gli altri (un tono a 1 kHz a -12 dBFS legge -12 LUFS).
            let analysis = try await LoudnessAnalyzer.measure(fileURL: output)
            let lufs = try #require(analysis.integratedLUFS)
            #expect(abs(lufs + 12) < 0.5, "misurati \(lufs) LUFS")
        }

        @Test func iNumeriNeiTag() {
            #expect(LocalFileReader.number("-7.03 dB") == -7.03)
            #expect(LocalFileReader.number("+2.5 dB") == 2.5)
            #expect(LocalFileReader.number(" 0.988553 ") == 0.988553)
            #expect(LocalFileReader.number("-6,2 dB") == -6.2)
            #expect(LocalFileReader.number("dB") == nil)
            #expect(LocalFileReader.number(nil) == nil)
        }

        @Test func dalTagReplayGainAlVolume() {
            var info = LocalFileInfo(url: URL(fileURLWithPath: "/tmp/x.flac"), duration: 100)
            info.replayGainTrackDB = -7
            info.replayGainAlbumDB = -5.5
            #expect(info.loudnessLUFS == -11)
            #expect(info.albumLoudnessLUFS == -12.5)
            // Col traguardo normale (-14) quel brano viene abbassato di 3 dB.
            #expect(NormalizationGain.gainDB(measuredLUFS: info.loudnessLUFS!, truePeakDB: nil, target: .normal) == -3)
        }

        @Test func unFileCheNonÈMusica() async {
            let scratch = Scratch()
            let url = scratch.url("note.txt")
            try? Data("ciao".utf8).write(to: url)
            await #expect(throws: (any Error).self) { try await LocalFileReader.read(url) }
        }
    }
}

@Suite struct SettingsTests {
    @Test func leImpostazioniSiSalvanoESiRileggono() throws {
        var settings = AudioSettings(eq: EQSettings(enabled: true, gains: [1, 2, 3], preampDB: -2, autoPreamp: false),
                                     normalization: .loud, albumMode: true, crossfadeSeconds: 7.5, smartCrossfade: false,
                                     trimSilence: true, limiterEnabled: false, mono: true, rememberEQPerDevice: true)
        settings.deviceEQ["cuffie"] = EQSettings(enabled: true, gains: [4])
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(AudioSettings.self, from: data) == settings)
    }

    @Test func unFileVecchioOIncompletoSiLeggeLoStesso() throws {
        let partial = try JSONDecoder().decode(AudioSettings.self, from: Data(#"{"normalization":"quiet","crossfadeSeconds":30}"#.utf8))
        #expect(partial.normalization == .quiet)
        #expect(partial.crossfadeSeconds == 12)
        #expect(partial.eq == .flat)
        #expect(partial.limiterEnabled && partial.smartCrossfade && !partial.trimSilence && !partial.mono)
        #expect(try JSONDecoder().decode(AudioSettings.self, from: Data("{}".utf8)) == AudioSettings())
    }

    @Test func iValoriDiSerie() {
        let settings = AudioSettings()
        #expect(settings.normalization == .normal)
        #expect(settings.crossfadeSeconds == 0)
        #expect(settings.limiterEnabled)
        #expect(!settings.rememberEQPerDevice && settings.deviceEQ.isEmpty)
    }

    @Test func ilBranoDelMotore() {
        let url = URL(string: "https://example.invalid/a.mp3")!
        let item = EngineItem(id: "x", url: url, headers: ["Authorization": "Bearer t"], durationHint: 200, loudnessLUFS: -9, albumID: "al", isPreview: true)
        #expect(item.id == "x" && item.headers["Authorization"] == "Bearer t" && item.isPreview)
        #expect(EngineItem(id: "x", url: url) != item)
        #expect(EngineItem(id: "y", url: url).headers.isEmpty)
    }
}

@Suite struct NowPlayingTests {
    // Qui si controlla solo cosa verrebbe detto al sistema. Registrarsi davvero farebbe comparire le prove
    // fra le cose in riproduzione del Mac e prenderebbe i tasti multimediali: non si fa.
    @Test func leVociPerIlSistema() {
        let info = NowPlayingBridge.Info(title: "Titolo", artist: "Artista", album: "Album", duration: 215, position: 12.5, isPlaying: true)
        let d = NowPlayingBridge.dictionary(for: info)
        #expect(d[MPMediaItemPropertyTitle] as? String == "Titolo")
        #expect(d[MPMediaItemPropertyArtist] as? String == "Artista")
        #expect(d[MPMediaItemPropertyAlbumTitle] as? String == "Album")
        #expect(d[MPMediaItemPropertyPlaybackDuration] as? Double == 215)
        #expect(d[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double == 12.5)
        #expect(d[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 1)
        #expect(d[MPMediaItemPropertyArtwork] == nil)
    }

    @Test func inPausaESenzaDati() {
        let d = NowPlayingBridge.dictionary(for: NowPlayingBridge.Info(title: "Solo titolo", position: -4))
        #expect(d[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 0)
        #expect(d[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double == 0)
        #expect(d[MPMediaItemPropertyArtist] == nil)
        #expect(d[MPMediaItemPropertyPlaybackDuration] == nil)
    }

    @MainActor @Test func ilPonteNasceSpento() {
        let bridge = NowPlayingBridge()
        #expect(!bridge.isActive)
        var played = false
        bridge.onPlay = { played = true }
        bridge.onPlay?()
        #expect(played)
    }
}
