using Avalonia.Headless.XUnit;
using App.Design;
using App.Stato;
using App.Viste;

namespace App.Tests;

/// <summary>
/// Gli scatti delle pagine sociali, con gli stessi nomi di quelli del Mac (<c>scatti-mac.sh</c>). Le varianti che il Mac
/// sceglie con le variabili <c>PROVA_*</c> qui cambiano il mondo di prova prima di aprire la pagina.
/// </summary>
public class ScattiSociali
{
    /// <summary>Il mio profilo ritoccato, come fanno <c>PROVA_CARATTERE</c>, <c>PROVA_EFFETTO</c>, <c>PROVA_TINTE</c>, <c>PROVA_VUOTO</c>.</summary>
    static Func<AppModel, Task> Ritocca(Func<Profilo, Profilo> cambia) => async app =>
    {
        var mondo = app.Servizi.Mondo!;
        mondo.ImpostaMio(cambia(await mondo.MioProfilo()));
    };

    static Func<AppModel, Task>? Variante(string nome) => nome switch
    {
        "profilo-grotesk" => Ritocca(p => p with { Carattere = Profilo.CarattereNome.Grotesk }),
        "profilo-serif" => Ritocca(p => p with { Carattere = Profilo.CarattereNome.Serif }),
        "profilo-wide" => Ritocca(p => p with { Carattere = Profilo.CarattereNome.Wide }),
        "profilo-tinta" => Ritocca(p => p with { Effetto = Profilo.EffettoNome.Tinta }),
        "profilo-sfumato" => Ritocca(p => p with { Effetto = Profilo.EffettoNome.Sfumato }),
        "profilo-onda" => Ritocca(p => p with { Effetto = Profilo.EffettoNome.Onda }),
        "profilo-luccichio" => Ritocca(p => p with { Effetto = Profilo.EffettoNome.Luccichio }),
        "profilo-macchina" => Ritocca(p => p with { Effetto = Profilo.EffettoNome.Macchina }),
        "profilo-rilievo" => Ritocca(p => p with { Effetto = Profilo.EffettoNome.Rilievo }),
        "profilo-neri" => Ritocca(p => p with { Sfumatura = [0x000000, 0x6E7FD8] }),
        "profilo-bianchi" => Ritocca(p => p with { Sfumatura = [0xFFFFFF, 0xD07AA8] }),
        "profilo-vuoto" => Ritocca(p => p with { Sfumatura = [], Accento = null, Foto = null, Banner = null, AnelloFoto = null }),
        "profilo-senzavisite" => app => { app.Servizi.Mondo!.Riservatezza = app.Servizi.Mondo.Riservatezza with { MostraVisite = false }; return Task.CompletedTask; },
        // come `PROVA_JAM` del Mac: una jam già avviata, mia o di un'amica
        "jam-mia" => app => ((ProvaJam)app.Servizi.Jam).Riempi(mia: true),
        "jam-ospite" => app => ((ProvaJam)app.Servizi.Jam).Riempi(mia: false),
        _ => null,
    };

    [AvaloniaTheory]
    [InlineData("profilo", "profilo")]
    [InlineData("profilo-grotesk", "profilo")]
    [InlineData("profilo-serif", "profilo")]
    [InlineData("profilo-wide", "profilo")]
    [InlineData("profilo-tinta", "profilo")]
    [InlineData("profilo-sfumato", "profilo")]
    [InlineData("profilo-onda", "profilo")]
    [InlineData("profilo-luccichio", "profilo")]
    [InlineData("profilo-macchina", "profilo")]
    [InlineData("profilo-rilievo", "profilo")]
    [InlineData("profilo-neri", "profilo")]
    [InlineData("profilo-bianchi", "profilo")]
    [InlineData("profilo-badge", "profilo")]
    [InlineData("profilo-senzavisite", "profilo")]
    [InlineData("profilo-vuoto", "profilo")]
    [InlineData("persona", "persona:giuli")]
    [InlineData("persona-altra", "persona:violavinile")]
    [InlineData("persona-richiesta", "persona:irene.mp3")]
    [InlineData("amici", "amici")]
    [InlineData("impostazioni", "impostazioni")]
    [InlineData("sceltahandle", "sceltaHandle")]
    [InlineData("jam", "pannello:jam")]
    [InlineData("jam-mia", "pannello:jam")]
    [InlineData("jam-ospite", "pannello:jam")]
    [InlineData("classifica", "classifica")]
    [InlineData("classifica-amici", "classifica")]
    [InlineData("classifica-passata", "classifica")]
    [InlineData("classifica-lontana", "classifica")]
    public void Disegna(string nome, string vista)
    {
        if (Environment.GetEnvironmentVariable("SCATTI_SOLO") is { Length: > 0 } solo && !solo.Split(',').Any(nome.StartsWith)) return;
        foreach (var scuro in new[] { false, true })
        {
            StrisciaBadge.Prova = nome == "profilo-badge" ? 2 : null;
            // come `PROVA_STAGIONE` del Mac
            VistaClassifica.Prova = nome switch { "classifica-amici" => "amici", "classifica-passata" => MondoProva.StagioneDi(1),
                                             "classifica-lontana" => MondoProva.StagioneDi(2), _ => null };
            try
            {
                var (finestra, _) = Scatti.Prepara(vista, scuro, Variante(nome));
                var percorso = Scatti.Salva(finestra, $"{nome}-{(scuro ? "scuro" : "chiaro")}");
                finestra.Close();
                Assert.True(new FileInfo(percorso).Length > 10_000);
            }
            finally { StrisciaBadge.Prova = null; VistaClassifica.Prova = null; }
        }
    }

    [AvaloniaTheory]
    [InlineData("badge", "badge", null)]
    [InlineData("badge-minuti", "badge", "minutes_10k")]
    [InlineData("badge-dasbloccare", "badge", "supporter")]
    [InlineData("badge-altro", "badge:giuli", null)]
    [InlineData("modifica-identita", "modificaProfilo", "Identita")]
    [InlineData("modifica-aspetto", "modificaProfilo", "Aspetto")]
    [InlineData("modifica-musica", "modificaProfilo", "Musica")]
    [InlineData("modifica-badge", "modificaProfilo", "Badge")]
    [InlineData("modifica-legami", "modificaProfilo", "Legami")]
    [InlineData("modifica-riservatezza", "modificaProfilo", "Riservatezza")]
    [InlineData("nuovaplaylist", "nuovaPlaylist", null)]
    [InlineData("modificaplaylist", "playlist:buonumore", null)]
    public void Fogli(string nome, string argomento, string? scelta)
    {
        if (Environment.GetEnvironmentVariable("SCATTI_SOLO") is { Length: > 0 } solo && !solo.Split(',').Any(nome.StartsWith)) return;
        foreach (var scuro in new[] { false, true })
        {
            // come `PROVA_SCHEDA` e `PROVA_BADGE_SCELTO` del Mac
            if (argomento == "modificaProfilo") FoglioModificaProfilo.ProssimaScheda = Enum.Parse<FoglioModificaProfilo.Scheda>(scelta!);
            var (finestra, _) = Scatti.PreparaFoglio(argomento, scuro, badgeScelto: argomento.StartsWith("badge") ? scelta : null);
            var percorso = Scatti.Salva(finestra, $"{nome}-{(scuro ? "scuro" : "chiaro")}");
            finestra.Close();
            Assert.True(new FileInfo(percorso).Length > 10_000);
        }
    }

    /// <summary>La pagina d'accesso da sola, come <c>SCATTO_VISTA=accesso</c> del Mac (con <c>PROVA_ACCESSO</c>).</summary>
    [AvaloniaTheory]
    [InlineData("accesso", null)]
    [InlineData("accesso-crea", "crea")]
    [InlineData("accesso-codice", "codice")]
    public void Accesso(string nome, string? prova)
    {
        if (Environment.GetEnvironmentVariable("SCATTI_SOLO") is { Length: > 0 } solo && !solo.Split(',').Any(nome.StartsWith)) return;
        foreach (var scuro in new[] { false, true })
        {
            var (sotto, app) = Scatti.Prepara("home", scuro);
            sotto.Close();
            var finestra = new Avalonia.Controls.Window { Width = 1280, Height = 800, Content = new VistaAccesso(app, prova), RequestedThemeVariant = app.Aspetto.Variante };
            finestra.Show();
            Scatti.Aspetta();
            var percorso = Scatti.Salva(finestra, $"{nome}-{(scuro ? "scuro" : "chiaro")}");
            finestra.Close();
            Assert.True(new FileInfo(percorso).Length > 10_000);
        }
    }
}
