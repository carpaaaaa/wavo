using Avalonia.Headless.XUnit;
using App.Stato;
using App.Viste;

namespace App.Tests;

/// <summary>
/// Gli scatti del foglio dell'importazione, con gli stessi nomi di quelli del Mac (<c>scatti-mac.sh</c>, variabile
/// <c>PROVA_IMPORTA</c>). Una differenza voluta: su Windows la riga di Apple Music non ha Connect (niente MusicKit).
/// </summary>
public class ScattiImporta
{
    [AvaloniaTheory]
    [InlineData("importa", null, false)]
    [InlineData("importa-account", "account", false)]
    [InlineData("importa-altri", "altri", false)]
    [InlineData("importa-scelta", "scelta", false)]
    [InlineData("importa-tutto", "scelta", true)]
    [InlineData("importa-avanzamento", "avanzamento", true)]
    [InlineData("importa-esito", "esito", false)]
    public void Disegna(string nome, string? prova, bool tutto)
    {
        if (Environment.GetEnvironmentVariable("SCATTI_SOLO") is { Length: > 0 } solo && !solo.Split(',').Any(nome.StartsWith)) return;
        foreach (var scuro in new[] { false, true })
        {
            // come `PROVA_IMPORTA_TUTTO=1` del Mac: anche dal link finto arriva l'archivio intero
            Func<AppModel, Task>? variante = tutto ? app => { ((ProvaImpostazioni)app.Servizi.Impostazioni).ImportaTutto = true; return Task.CompletedTask; } : null;
            FoglioImporta.ProssimaProva = prova;
            try
            {
                var (finestra, _) = Scatti.PreparaFoglio("importa", scuro, variante);
                var percorso = Scatti.Salva(finestra, $"{nome}-{(scuro ? "scuro" : "chiaro")}");
                finestra.Close();
                Assert.True(new FileInfo(percorso).Length > 10_000);
            }
            finally { FoglioImporta.ProssimaProva = null; }
        }
    }
}
