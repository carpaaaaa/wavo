import Combine
import Foundation
import Observation
#if UFFICIALE
import Sparkle
#endif

/// Gli aggiornamenti dell'app, con Sparkle 2: legge `appcast.xml` dal sito (`SUFeedURL` nell'Info.plist), controlla la
/// firma Ed25519 del DMG con la chiave pubblica che l'app ha dentro (`SUPublicEDKey`), lo installa e riapre l'app.
/// Il controllo automatico è quello di serie di Sparkle, una volta al giorno (`SUEnableAutomaticChecks`), con la sua
/// finestra quando c'è una versione nuova; in più «Check for Updates…» nel menu dell'app.
///
/// Solo la copia da scaricare (compilata da Scripts/rilascio.sh con `UFFICIALE`) crea l'updater: le build di sviluppo
/// non cercano aggiornamenti e non si sostituiscono da sole alla copia di chi lavora.
@MainActor
@Observable
final class Aggiornamenti {
    static let comune = Aggiornamenti()

    /// Se questa copia ha gli aggiornamenti: solo quella ufficiale. Scripts/rilascio.sh lo chiede con `--ufficiale`.
    #if UFFICIALE
    nonisolated static let attivi = true
    #else
    nonisolated static let attivi = false
    #endif

    /// Falso mentre Sparkle sta già cercando o installando: la voce del menu si spegne.
    private(set) var puoCercare = false

    #if UFFICIALE
    @ObservationIgnored private var controllore: SPUStandardUpdaterController?
    @ObservationIgnored private var osserva: AnyCancellable?
    #endif

    /// Accende Sparkle, una volta, solo dall'app vera (mai negli scatti e nelle prove, che non passano di qui).
    func avvia() {
        #if UFFICIALE
        guard controllore == nil, Bundle.main.bundleURL.pathExtension == "app" else { return }
        let controllore = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        self.controllore = controllore
        osserva = controllore.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] valore in self?.puoCercare = valore }
        #endif
    }

    /// «Check for Updates…»: la finestra di Sparkle subito, anche per dire che non c'è niente di nuovo.
    func cerca() {
        #if UFFICIALE
        controllore?.checkForUpdates(nil)
        #endif
    }
}
