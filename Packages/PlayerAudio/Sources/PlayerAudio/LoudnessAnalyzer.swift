import AVFoundation
import Foundation
import PlayerDSP

/// Quello che si è misurato di un brano una volta per tutte.
public struct TrackAnalysis: Codable, Sendable, Equatable {
    /// Volume integrato in LUFS. `nil` se il brano è tutto sotto la soglia (silenzio).
    public var integratedLUFS: Double?
    /// Picco vero stimato, in dBTP.
    public var truePeakDB: Double
    /// Picco dei campioni, in dBFS.
    public var samplePeakDB: Double
    /// Silenzio in testa e in coda (sotto -60 dBFS), in secondi.
    public var leadingSilence: TimeInterval
    public var trailingSilence: TimeInterval
    public var duration: TimeInterval
    /// L'album a cui appartiene, per il guadagno d'album.
    public var albumID: String?

    public init(integratedLUFS: Double?, truePeakDB: Double, samplePeakDB: Double, leadingSilence: TimeInterval,
                trailingSilence: TimeInterval, duration: TimeInterval, albumID: String? = nil) {
        self.integratedLUFS = integratedLUFS
        self.truePeakDB = truePeakDB
        self.samplePeakDB = samplePeakDB
        self.leadingSilence = leadingSilence
        self.trailingSilence = trailingSilence
        self.duration = duration
        self.albumID = albumID
    }

    public var timing: TrackTiming {
        TrackTiming(duration: duration, leadingSilence: leadingSilence, trailingSilence: trailingSilence)
    }
}

/// Misura il volume dei brani più in fretta del tempo reale e ricorda i risultati in un piccolo file JSON.
///
/// I file remoti vengono prima scaricati nella cartella di appoggio (con le intestazioni del brano), misurati e
/// cancellati. La chiave con cui si ricorda una misura la sceglie chi chiama: di solito l'identificativo del brano.
public actor LoudnessAnalyzer {
    public enum AnalysisError: Error, Sendable { case download(String), noAudio }

    public let cacheDirectory: URL
    private let session: URLSession
    private var entries: [String: TrackAnalysis] = [:]
    private var loaded = false
    private var running: [String: Task<TrackAnalysis, Error>] = [:]

    /// - Parameter cacheDirectory: dove tenere il file delle misure e gli scaricamenti di passaggio.
    ///   Di serie una cartella dentro quella delle cache dell'utente.
    public init(cacheDirectory: URL? = nil, session: URLSession = .shared) {
        if let cacheDirectory {
            self.cacheDirectory = cacheDirectory
        } else {
            let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
            self.cacheDirectory = base.appendingPathComponent("PlayerAudio", isDirectory: true)
        }
        self.session = session
    }

    private var cacheFile: URL { cacheDirectory.appendingPathComponent("loudness.json") }

    // MARK: Memoria

    /// La misura ricordata per una chiave, se c'è.
    public func cached(_ key: String) -> TrackAnalysis? {
        loadIfNeeded()
        return entries[key]
    }

    /// Ricorda una misura fatta altrove (per esempio letta dai tag del file).
    public func store(_ analysis: TrackAnalysis, for key: String) {
        loadIfNeeded()
        entries[key] = analysis
        save()
    }

    public func removeAll() {
        entries = [:]
        loaded = true
        try? FileManager.default.removeItem(at: cacheFile)
    }

    /// Volume e picco di un album, stimati dai suoi brani già misurati. `nil` se non se ne conosce nessuno.
    public func albumLoudness(albumID: String) -> (lufs: Double, truePeakDB: Double)? {
        loadIfNeeded()
        let tracks = entries.values.filter { $0.albumID == albumID }
        guard let lufs = NormalizationGain.albumLUFS(tracks: tracks.compactMap { t in
            t.integratedLUFS.map { (lufs: $0, duration: t.duration) }
        }) else { return nil }
        return (lufs, tracks.map(\.truePeakDB).max() ?? 0)
    }

    // MARK: Misura

    /// Misura un brano del motore, usando il suo identificativo come chiave.
    public func analyze(_ item: EngineItem) async throws -> TrackAnalysis {
        try await analyze(url: item.url, headers: item.headers, key: item.id, albumID: item.albumID)
    }

    /// Misura un file locale o remoto. Se la chiave è già in memoria rende subito quella misura.
    public func analyze(url: URL, headers: [String: String] = [:], key: String, albumID: String? = nil) async throws -> TrackAnalysis {
        loadIfNeeded()
        if let known = entries[key] { return known }
        // Due richieste per lo stesso brano aspettano la stessa misura invece di farla due volte.
        if let task = running[key] { return try await task.value }
        let directory = cacheDirectory
        let session = self.session
        let task = Task.detached(priority: .utility) { () throws -> TrackAnalysis in
            var analysis: TrackAnalysis
            if url.isFileURL {
                analysis = try await Self.measure(fileURL: url)
            } else {
                let (local, mime) = try await Self.download(url, headers: headers, into: directory, session: session)
                defer { try? FileManager.default.removeItem(at: local) }
                analysis = try await Self.measure(fileURL: local, mimeType: mime)
            }
            analysis.albumID = albumID
            return analysis
        }
        running[key] = task
        defer { running[key] = nil }
        let result = try await task.value
        entries[key] = result
        save()
        return result
    }

    /// Misura un file sul disco senza toccare la memoria delle misure.
    public static func measure(fileURL: URL, mimeType: String? = nil) async throws -> TrackAnalysis {
        var meter: LoudnessMeter?
        var silence = SilenceDetector()
        var rate = 0.0
        do {
            try await AudioFileDecoder.read(fileURL, mimeType: mimeType) { samples, frames, format in
                if meter == nil {
                    meter = LoudnessMeter(sampleRate: format.sampleRate, channels: format.channels, dualMono: true)
                    rate = format.sampleRate
                }
                meter?.process(interleaved: samples, frames: frames)
                if format.channels == 1 {
                    silence.process(samples, nil, stride: 1, frames: frames)
                } else {
                    silence.process(samples, samples + 1, stride: 2, frames: frames)
                }
            }
        } catch AudioFileDecoder.DecodeError.noAudioTrack {
            throw AnalysisError.noAudio
        }
        guard let meter, rate > 0 else { throw AnalysisError.noAudio }
        let integrated = meter.integrated
        return TrackAnalysis(integratedLUFS: integrated.isFinite ? integrated : nil,
                             truePeakDB: meter.truePeakDB, samplePeakDB: meter.samplePeakDB,
                             leadingSilence: Double(silence.leadingFrames) / rate,
                             trailingSilence: Double(silence.trailingFrames) / rate,
                             duration: Double(silence.totalFrames) / rate)
    }

    /// Scarica un file remoto nella cartella di appoggio. Rende dove l'ha messo e il tipo dichiarato dal server.
    static func download(_ url: URL, headers: [String: String], into directory: URL, session: URLSession) async throws -> (URL, String?) {
        var request = URLRequest(url: url)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let (temporary, response): (URL, URLResponse)
        do {
            (temporary, response) = try await session.download(for: request)
        } catch {
            throw AnalysisError.download(error.localizedDescription)
        }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            try? FileManager.default.removeItem(at: temporary)
            throw AnalysisError.download("HTTP \(http.statusCode)")
        }
        let folder = directory.appendingPathComponent("downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // L'estensione aiuta il sistema a capire il formato; se manca ci pensa il tipo dichiarato dal server.
        let ext = url.pathExtension.isEmpty ? "audio" : url.pathExtension
        let destination = folder.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
        try FileManager.default.moveItem(at: temporary, to: destination)
        return (destination, url.pathExtension.isEmpty ? response.mimeType : nil)
    }

    // MARK: File

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let data = try? Data(contentsOf: cacheFile),
              let decoded = try? JSONDecoder().decode([String: TrackAnalysis].self, from: data) else { return }
        entries = decoded
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(entries).write(to: cacheFile, options: .atomic)
        } catch {
            // Senza file le misure restano in memoria fino alla chiusura: si rifaranno, non si perde altro.
        }
    }
}
