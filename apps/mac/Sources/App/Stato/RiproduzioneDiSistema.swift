import Foundation
import ImageIO
import PlayerAudio
import PlayerModels
import PlayerWeb

/// Quello che il Mac sa di cosa suona: il Centro di Controllo e i tasti multimediali della tastiera.
/// Il lettore gli racconta brano, posizione e stato; i comandi che arrivano dal sistema tornano al lettore.
@MainActor
final class RiproduzioneDiSistema {
    private let ponte = NowPlayingBridge()
    private weak var lettore: Lettore?
    private var chiave: String?
    private var copertina: Data?
    private var scarico: Task<Void, Never>?
    /// L'ultimo che si è scritto nelle pagine del lettore web: si riscrive solo se cambia (brano, copertina arrivata).
    private var scrittoNelWeb: WebNowPlaying?

    init(lettore: Lettore) {
        self.lettore = lettore
        // gli stessi comandi possono arrivare anche dalla pagina del lettore web: li esegue tutti `comandoDiSistema`
        ponte.onPlay = { [weak self] in self?.lettore?.comandoDiSistema(.play, dallaPagina: false) }
        ponte.onPause = { [weak self] in self?.lettore?.comandoDiSistema(.pause, dallaPagina: false) }
        ponte.onTogglePlayPause = { [weak self] in
            guard let lettore = self?.lettore else { return }
            lettore.comandoDiSistema(lettore.suona ? .pause : .play, dallaPagina: false)
        }
        ponte.onNext = { [weak self] in self?.lettore?.comandoDiSistema(.next, dallaPagina: false) }
        ponte.onPrevious = { [weak self] in self?.lettore?.comandoDiSistema(.previous, dallaPagina: false) }
        ponte.onSeek = { [weak self] secondi in self?.lettore?.comandoDiSistema(.seek(secondi), dallaPagina: false) }
    }

    func racconta(_ brano: Track?, posizione: Double, durata: Double, suona: Bool) {
        // negli scatti e nelle prove in silenzio il Mac di chi lavora non deve vedere niente nel Centro di Controllo
        // (ma le pagine del lettore web ricevono lo stesso i dati: restano dentro l'app)
        let muto = lettore.map { $0.perFinta || $0.inSilenzio } ?? false
        guard let brano else {
            if !muto { ponte.clear() }
            chiave = nil
            scrittoNelWeb = nil
            lettore?.raccontaAlWeb(nil)
            return
        }
        if !muto { ponte.activate() }
        if brano.key != chiave {
            chiave = brano.key
            copertina = nil
            scaricaCopertina(brano)
        }
        // le pagine del lettore web dicono al sistema il brano di adesso: il sito lo farebbe solo per il primo
        let perIlWeb = WebNowPlaying(title: brano.title, artist: brano.artistLine, album: brano.album?.title,
                                     artworkDataURL: copertina.flatMap { $0.isEmpty ? nil : Self.indirizzoData($0) })
        if perIlWeb != scrittoNelWeb {
            scrittoNelWeb = perIlWeb
            lettore?.raccontaAlWeb(perIlWeb)
        }
        guard !muto else { return }
        ponte.update(NowPlayingBridge.Info(title: brano.title, artist: brano.artistLine, album: brano.album?.title,
                                           duration: durata > 0 ? durata : brano.duration, position: posizione,
                                           isPlaying: suona, artwork: copertina))
    }

    /// La copertina come indirizzo `data:`, perché la pagina non la scarichi da un sito suo.
    private static func indirizzoData(_ dati: Data) -> String {
        let tipo = dati.starts(with: [0x89, 0x50, 0x4E, 0x47]) ? "image/png" : "image/jpeg"
        return "data:\(tipo);base64,\(dati.base64EncodedString())"
    }

    /// La copertina in JPEG col lato lungo al massimo di `lato` pixel; se è già piccola o non si legge resta com'è.
    nonisolated static func rimpicciolita(_ dati: Data, lato: Int = 600) -> Data {
        guard let sorgente = CGImageSourceCreateWithData(dati as CFData, nil),
              let proprieta = CGImageSourceCopyPropertiesAtIndex(sorgente, 0, nil) as? [CFString: Any],
              let larga = proprieta[kCGImagePropertyPixelWidth] as? Int, let alta = proprieta[kCGImagePropertyPixelHeight] as? Int,
              max(larga, alta) > lato || dati.count > 400_000 else { return dati }
        let opzioni: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                       kCGImageSourceCreateThumbnailWithTransform: true,
                                       kCGImageSourceThumbnailMaxPixelSize: lato]
        guard let piccola = CGImageSourceCreateThumbnailAtIndex(sorgente, 0, opzioni as CFDictionary) else { return dati }
        let uscita = NSMutableData()
        guard let destinazione = CGImageDestinationCreateWithData(uscita, "public.jpeg" as CFString, 1, nil) else { return dati }
        CGImageDestinationAddImage(destinazione, piccola, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destinazione) else { return dati }
        return uscita as Data
    }

    /// La copertina arriva dopo: la prima volta il sistema mostra il brano senza, poi con.
    private func scaricaCopertina(_ brano: Track) {
        scarico?.cancel()
        guard let indirizzo = Indirizzi.permesso(brano.artwork) else { return }
        scarico = Task { [weak self] in
            guard let (grande, _) = try? await URLSession.shared.data(from: indirizzo), !Task.isCancelled else { return }
            // il sistema la passa intera a chi legge cosa suona (il notch di Charland) a ogni pausa e ripartenza: a piena
            // risoluzione erano 5 MB da leggere ogni volta, e il notch si inceppava. 600 punti come Musica e Spotify.
            let dati = await Task.detached(priority: .userInitiated) { Self.rimpicciolita(grande) }.value
            guard let self, self.chiave == brano.key, !Task.isCancelled else { return }
            self.copertina = dati
            if let lettore = self.lettore {
                self.racconta(brano, posizione: lettore.posizioneOra(), durata: lettore.durata, suona: lettore.suona)
            }
        }
    }
}
