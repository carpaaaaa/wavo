import Foundation
import MediaPlayer
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// Il ponte con il sistema: quello che sta suonando (Centro di Controllo, schermata di blocco) e i tasti
/// multimediali. L'app gli dà titolo, artista e copertina e gli dice cosa fare quando arriva un comando.
@MainActor
public final class NowPlayingBridge {
    /// Quello che il sistema mostra.
    public struct Info: Sendable, Equatable {
        public var title: String
        public var artist: String?
        public var album: String?
        public var duration: TimeInterval?
        public var position: TimeInterval
        public var isPlaying: Bool
        /// L'immagine della copertina (PNG o JPEG), se c'è.
        public var artwork: Data?

        public init(title: String, artist: String? = nil, album: String? = nil, duration: TimeInterval? = nil,
                    position: TimeInterval = 0, isPlaying: Bool = false, artwork: Data? = nil) {
            self.title = title
            self.artist = artist
            self.album = album
            self.duration = duration
            self.position = position
            self.isPlaying = isPlaying
            self.artwork = artwork
        }
    }

    public var onPlay: (@MainActor () -> Void)?
    public var onPause: (@MainActor () -> Void)?
    public var onTogglePlayPause: (@MainActor () -> Void)?
    public var onNext: (@MainActor () -> Void)?
    public var onPrevious: (@MainActor () -> Void)?
    public var onSeek: (@MainActor (TimeInterval) -> Void)?

    private var targets: [(MPRemoteCommand, Any)] = []
    private var current: Info?
    private var artworkData: Data?
    private var artwork: MPMediaItemArtwork?

    public init() {}

    /// Vero dopo `activate()`.
    public var isActive: Bool { !targets.isEmpty }

    /// Si registra per ricevere i comandi del sistema. Da chiamare una volta, quando l'app è pronta a suonare.
    public func activate() {
        guard targets.isEmpty else { return }
        let center = MPRemoteCommandCenter.shared()
        add(center.playCommand) { $0.onPlay?() }
        add(center.pauseCommand) { $0.onPause?() }
        add(center.togglePlayPauseCommand) { $0.onTogglePlayPause?() }
        add(center.nextTrackCommand) { $0.onNext?() }
        add(center.previousTrackCommand) { $0.onPrevious?() }
        let seek = center.changePlaybackPositionCommand
        seek.isEnabled = true
        let token = seek.addTarget { [weak self] event in
            let position = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime ?? 0
            // Il sistema non dice su che thread chiama: il lavoro vero si rimanda al thread principale.
            Task { @MainActor in self?.onSeek?(position) }
            return .success
        }
        targets.append((seek, token))
    }

    /// Smette di ricevere comandi e toglie quello che il sistema mostrava.
    public func deactivate() {
        for (command, token) in targets { command.removeTarget(token) }
        targets.removeAll()
        clear()
    }

    /// Aggiorna quello che il sistema mostra.
    public func update(_ info: Info) {
        current = info
        var dictionary = Self.dictionary(for: info)
        if let data = info.artwork {
            if data != artworkData {
                artworkData = data
                artwork = Self.makeArtwork(data)
            }
            if let artwork { dictionary[MPMediaItemPropertyArtwork] = artwork }
        } else {
            artworkData = nil
            artwork = nil
        }
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = dictionary
        #if os(macOS)
        center.playbackState = info.isPlaying ? .playing : .paused
        #endif
    }

    /// Aggiorna solo posizione e stato (dopo un salto, una pausa, una ripresa).
    public func updatePlayback(position: TimeInterval, isPlaying: Bool) {
        guard var info = current else { return }
        info.position = position
        info.isPlaying = isPlaying
        update(info)
    }

    public func clear() {
        current = nil
        artworkData = nil
        artwork = nil
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = nil
        #if os(macOS)
        center.playbackState = .stopped
        #endif
    }

    /// Le voci che vanno al sistema, copertina esclusa. Separata per poterla controllare senza toccare il sistema.
    public nonisolated static func dictionary(for info: Info) -> [String: Any] {
        var d: [String: Any] = [
            MPMediaItemPropertyTitle: info.title,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: max(info.position, 0),
            MPNowPlayingInfoPropertyPlaybackRate: info.isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if let artist = info.artist { d[MPMediaItemPropertyArtist] = artist }
        if let album = info.album { d[MPMediaItemPropertyAlbumTitle] = album }
        if let duration = info.duration, duration > 0 { d[MPMediaItemPropertyPlaybackDuration] = duration }
        return d
    }

    private func add(_ command: MPRemoteCommand, _ action: @escaping @MainActor (NowPlayingBridge) -> Void) {
        command.isEnabled = true
        let token = command.addTarget { [weak self] _ in
            Task { @MainActor in
                if let self { action(self) }
            }
            return .success
        }
        targets.append((command, token))
    }

    /// La copertina per il sistema. Il sistema chiede l'immagine da un suo thread: la chiusura non deve
    /// appartenere al thread principale, altrimenti l'app si ferma.
    private nonisolated static func makeArtwork(_ data: Data) -> MPMediaItemArtwork? {
        #if canImport(AppKit)
        guard let probe = NSImage(data: data), probe.size.width > 0 else { return nil }
        let size = probe.size
        return MPMediaItemArtwork(boundsSize: size) { @Sendable _ in NSImage(data: data) ?? NSImage() }
        #elseif canImport(UIKit)
        guard let probe = UIImage(data: data) else { return nil }
        let size = probe.size
        return MPMediaItemArtwork(boundsSize: size) { @Sendable _ in UIImage(data: data) ?? UIImage() }
        #else
        return nil
        #endif
    }
}
