import Foundation
import PlayerAudio
import PlayerModels

/// Quello che il Mac sa di cosa suona: il Centro di Controllo e i tasti multimediali della tastiera.
/// Il lettore gli racconta brano, posizione e stato; i comandi che arrivano dal sistema tornano al lettore.
@MainActor
final class RiproduzioneDiSistema {
    private let ponte = NowPlayingBridge()
    private weak var lettore: Lettore?
    private var chiave: String?
    private var copertina: Data?
    private var scarico: Task<Void, Never>?

    init(lettore: Lettore) {
        self.lettore = lettore
        ponte.onPlay = { [weak self] in if self?.lettore?.suona == false { self?.lettore?.alterna() } }
        ponte.onPause = { [weak self] in if self?.lettore?.suona == true { self?.lettore?.alterna() } }
        ponte.onTogglePlayPause = { [weak self] in self?.lettore?.alterna() }
        ponte.onNext = { [weak self] in self?.lettore?.avanti() }
        ponte.onPrevious = { [weak self] in self?.lettore?.indietro() }
        ponte.onSeek = { [weak self] secondi in self?.lettore?.cerca(a: secondi) }
    }

    func racconta(_ brano: Track?, posizione: Double, durata: Double, suona: Bool) {
        // negli scatti e nelle prove in silenzio il Mac di chi lavora non deve vedere niente nel Centro di Controllo
        if let lettore, lettore.perFinta || lettore.inSilenzio { return }
        guard let brano else {
            ponte.clear()
            chiave = nil
            return
        }
        ponte.activate()
        if brano.key != chiave {
            chiave = brano.key
            copertina = nil
            scaricaCopertina(brano)
        }
        ponte.update(NowPlayingBridge.Info(title: brano.title, artist: brano.artistLine, album: brano.album?.title,
                                           duration: durata > 0 ? durata : brano.duration, position: posizione,
                                           isPlaying: suona, artwork: copertina))
    }

    /// La copertina arriva dopo: la prima volta il sistema mostra il brano senza, poi con.
    private func scaricaCopertina(_ brano: Track) {
        scarico?.cancel()
        guard let indirizzo = brano.artwork else { return }
        scarico = Task { [weak self] in
            guard let (dati, _) = try? await URLSession.shared.data(from: indirizzo), !Task.isCancelled else { return }
            guard let self, self.chiave == brano.key else { return }
            self.copertina = dati
            if let lettore = self.lettore {
                self.racconta(brano, posizione: lettore.posizioneOra(), durata: lettore.durata, suona: lettore.suona)
            }
        }
    }
}
