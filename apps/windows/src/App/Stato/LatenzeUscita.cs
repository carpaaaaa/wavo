// Il ritardo dell'uscita audio per i testi. Sul Mac lo dice il sistema (latenza del dispositivo); Windows non dice
// quello vero delle cuffie Bluetooth: chi ascolta lo regola una volta per uscita e PlayerWindows lo ricorda.
#if WINDOWS
using PlayerWindows;
#endif

namespace App.Stato;

/// <summary>Il ritardo scelto per l'uscita audio di adesso, in secondi (zero fuori da Windows o se non c'è).</summary>
public sealed class LatenzeUscita(string cartella)
{
#if WINDOWS
    readonly OutputLatencyStore? memoria = OperatingSystem.IsWindows() ? new OutputLatencyStore(cartella) : null;
#endif

    /// <summary>Il ritardo dell'uscita predefinita, letto all'inizio di ogni brano.</summary>
    public double Secondi()
    {
#if WINDOWS
        if (memoria is null || !OperatingSystem.IsWindows()) return 0;
        try { return memoria.Seconds(AudioOutputs.Default()?.Id); } catch (Exception) { return 0; }
#else
        _ = cartella;
        return 0;
#endif
    }

    /// <summary>Imposta il ritardo dell'uscita di adesso, in millisecondi (zero lo toglie).</summary>
    public void Imposta(double millisecondi)
    {
#if WINDOWS
        if (memoria is null || !OperatingSystem.IsWindows() || AudioOutputs.Default() is not { } uscita) return;
        memoria.Set(uscita.Id, millisecondi);
#else
        _ = millisecondi;
#endif
    }
}
