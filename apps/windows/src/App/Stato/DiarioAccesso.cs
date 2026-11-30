using System.ComponentModel;
using PlayerCloud;

namespace App.Stato;

/// <summary>
/// Un diario piccolo dell'accesso: qualche riga per ogni tentativo (con Google, Discord, la password, all'avvio), in un
/// file di testo nella cartella dei dati (<c>%LOCALAPPDATA%\&lt;nome&gt;\accesso.log</c> su Windows). Serve a carpa per
/// mandare cosa è successo quando un accesso non va. Mai token, biglietti, segreti, email o password: solo i passi, gli
/// stati HTTP e i codici d'errore.
///
/// Lo accende l'app vera (<see cref="AppModel.Accendi"/>) dando <see cref="Percorso"/>; senza, non scrive niente (le
/// prove lo accendono in una cartella loro).
/// </summary>
public static class DiarioAccesso
{
    /// <summary>Oltre questa misura si tengono solo le ultime righe.</summary>
    const long Misura = 200_000;
    const int RigheTenute = 400;
    static readonly Lock giro = new();

    public static string? Percorso { get; set; }

    /// <summary>Il nome del file, nella cartella dei dati.</summary>
    public const string NomeFile = "accesso.log";

    /// <summary>Una riga: l'ora (UTC), di cosa si parla (google, discord, password, avvio) e cosa è successo.</summary>
    public static void Scrivi(string dove, string cosa)
    {
        if (Percorso is not { } percorso) return;
        var riga = $"{DateTimeOffset.UtcNow:yyyy-MM-dd HH:mm:ss}Z  {dove,-8}  {cosa.ReplaceLineEndings(" ")}{Environment.NewLine}";
        lock (giro)
        {
            try
            {
                var file = new FileInfo(percorso);
                if (file.Exists && file.Length > Misura)
                    File.WriteAllLines(percorso, File.ReadAllLines(percorso).TakeLast(RigheTenute));
                File.AppendAllText(percorso, riga);
            }
            catch (Exception) { }
        }
    }

    /// <summary>Un errore detto in breve, senza niente di segreto: il tipo, il codice del server o di Windows, lo stato HTTP.</summary>
    public static string Descrivi(Exception errore) => errore switch
    {
        ApiError api => $"{api.Kind} status={api.ResponseStatus?.ToString() ?? "-"} code={api.Code ?? "-"}" +
                        (api.Network is { } rete ? $" network={rete}" : ""),
        DepositoNonScritto deposito => $"credential store: {Descrivi(deposito.InnerException ?? deposito)}",
        Win32Exception win32 => $"Win32Exception {win32.NativeErrorCode}",
        LoopbackReceiver.Failure ricevitore => $"receiver {ricevitore.Kind}",
        Avviso avviso => $"notice \"{avviso.Testo}\"",
        _ => errore.GetType().Name,
    };
}
