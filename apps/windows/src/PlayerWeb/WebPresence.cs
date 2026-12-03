// Traduzione di Packages/PlayerWeb/Sources/PlayerWeb/WebPresence.swift.
namespace PlayerWeb;

/// <summary>
/// Da quanto la persona non usa il computer: serve alla domanda «c'è ancora qualcuno?» del sito.
/// </summary>
/// <remarks>
/// Il sito tiene nella pagina l'ultima volta che qualcuno l'ha toccata (<c>_lact</c>) e la manda con ogni brano chiesto.
/// Misurato sul Mac il 28 nov 2026: oltre i 40 minuti il sito ferma il brano appena parte («Video paused. Continue
/// watching?»). Le piastre sono finestre nascoste e non ricevono mai un tasto né il mouse: senza questo, per il sito
/// nessuno c'è da quando l'app si è aperta, e dopo 40 minuti ogni brano si ferma da solo.
/// </remarks>
public static class WebPresence
{
    /// <summary>
    /// Secondi dall'ultimo tasto o movimento; <c>null</c> se non si sa, e allora la pagina fa da sé. Si può sostituire.
    /// Di serie la pagina crede sempre che qualcuno ci sia, come sul Mac: la musica non deve fermarsi ogni 40 minuti
    /// anche se nessuno tocca il computer.
    /// </summary>
    public static Func<double?> SecondsSinceInput { get; set; } = () => 0;

    /// <summary>Lo stesso in millisecondi, per gli script della pagina: -1 se non si sa.</summary>
    internal static double IdleMilliseconds =>
        SecondsSinceInput() is double seconds && double.IsFinite(seconds) && seconds >= 0 ? Math.Round(seconds * 1000) : -1;
}
