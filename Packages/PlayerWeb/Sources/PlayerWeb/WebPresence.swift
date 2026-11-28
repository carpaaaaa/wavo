import Foundation
#if os(macOS)
import CoreGraphics
#endif

/// Da quanto la persona non usa il computer: serve alla domanda «c'è ancora qualcuno?» del sito.
///
/// Il sito tiene nella pagina l'ultima volta che qualcuno l'ha toccata (`_lact`) e la manda con ogni brano chiesto.
/// Misurato il 28 nov 2026: sotto i 35 minuti non succede niente; fra 35 e 40 il sito fissa la domanda a metà brano,
/// allo scoccare dei 40 minuti; oltre i 40 la fa appena il brano parte, e ferma il brano («Video paused. Continue
/// watching?»). Le piastre sono viste nascoste e non ricevono mai un tasto né il mouse: senza questo, per il sito
/// nessuno c'è da quando l'app si è aperta, e dopo 40 minuti ogni brano si ferma da solo.
///
/// Qui si dice al sito la verità sulla persona davanti al computer, non «c'è sempre qualcuno»: se è lontana davvero da
/// più di 40 minuti, il sito chiede lo stesso, come nel browser (`WebBlockReason.idleCheck`: non si aggira).
@MainActor
public enum WebPresence {
    /// Secondi dall'ultimo tasto, clic o movimento su questo computer; `nil` se non si sa, e allora la pagina fa da sé.
    /// Si può sostituire (le prove fanno finta di una persona presente o lontana).
    /// Di serie la pagina crede sempre che qualcuno ci sia (carpa, 28 nov: la musica non deve fermarsi ogni 40 minuti
    /// anche se nessuno tocca il Mac). `systemIdle` resta per chi vuole il comportamento del browser.
    public static var secondsSinceInput: () -> TimeInterval? = { 0 }

    /// Lo stesso in millisecondi, per gli script della pagina: -1 se non si sa.
    static var idleMilliseconds: Double {
        guard let seconds = secondsSinceInput(), seconds.isFinite, seconds >= 0 else { return -1 }
        return (seconds * 1000).rounded()
    }

    nonisolated public static func systemIdle() -> TimeInterval? {
        #if os(macOS)
        // ogni tipo di evento (tastiera, mouse, trackpad) della sessione di chi è collegato; non chiede permessi
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        #else
        return nil
        #endif
    }
}
