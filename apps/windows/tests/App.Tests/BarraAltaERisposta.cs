using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Chrome;
using Avalonia.Headless;
using Avalonia.Headless.XUnit;
using Avalonia.Input;
using Avalonia.Threading;
using Avalonia.VisualTree;
using App.Stato;
using App.Viste;
using PlayerCore;
using PlayerModels;

namespace App.Tests;

/// <summary>
/// Due cose trovate sul PC vero: i controlli in alto (indietro, avanti, ricerca, profilo) stavano sotto la striscia che
/// Windows tratta come barra del titolo e il clic li saltava; e il lettore web che non rispondeva a freddo faceva dire
/// «non trovato» a ogni brano.
/// </summary>
public class BarraAltaERisposta
{
    /// <summary>
    /// Il ruolo che Windows vede sotto un controllo: il primo che si trova risalendo dal controllo stesso. User vuol dire
    /// clic al controllo; TitleBar, clic che trascina la finestra.
    /// </summary>
    static WindowDecorationsElementRole RuoloSotto(Visual controllo)
    {
        foreach (var antenato in controllo.GetSelfAndVisualAncestors())
            if (WindowDecorationProperties.GetElementRole(antenato) is var ruolo && ruolo != WindowDecorationsElementRole.None) return ruolo;
        return WindowDecorationsElementRole.None;
    }

    [AvaloniaFact]
    public void ICommandiInAltoRestanoCliccabili()
    {
        var (finestra, _) = Scatti.Prepara("home", scuro: true);
        var pulsanti = finestra.GetVisualDescendants().OfType<Button>()
            .Where(b => Avalonia.Automation.AutomationProperties.GetName(b) is "Back" or "Forward" or "Profile").ToList();
        Assert.Equal(3, pulsanti.Count);
        foreach (var pulsante in pulsanti)
            Assert.Equal(WindowDecorationsElementRole.User, RuoloSotto(pulsante));
        var ricerca = finestra.GetVisualDescendants().OfType<TextBox>().First();
        Assert.Equal(WindowDecorationsElementRole.User, RuoloSotto(ricerca));
    }

    [AvaloniaFact]
    public void IlRestoDellaBarraAltaSpostaLaFinestra()
    {
        var (finestra, _) = Scatti.Prepara("home", scuro: true);
        // la barra in alto è la striscia da cui si trascina: un punto vuoto fra ricerca e profilo
        var barra = finestra.GetVisualDescendants().OfType<BarraAlta>().First();
        Assert.Equal(WindowDecorationsElementRole.TitleBar, RuoloSotto(barra.GetVisualDescendants().OfType<Panel>().First()));
    }

    // MARK: Il lettore web che non risponde

    /// <summary>Una sorgente che fa quello che le si dice: risponde, non ce l'ha o si rompe.</summary>
    sealed class SorgenteWeb(string esito) : PlaybackSource
    {
        public int Domande;
        public override string Id => "youtube";
        public override string DisplayName => "YouTube Music";
        public override Task<Playable?> ResolveAsync(Track track, CancellationToken cancellationToken = default)
        {
            Interlocked.Increment(ref Domande);
            if (esito == "rotta") throw new InvalidOperationException("site not ready");
            return Task.FromResult<Playable?>(null);
        }
    }

    /// <summary>Un lettore web finto: nessuna pagina, solo la sorgente che gli si dà.</summary>
    sealed class MotoreFinto(IPlaybackSource sorgente) : IMotoreWeb
    {
        public StatoWeb Stato => StatoWeb.Fermo;
        public bool BloccatoPerAccesso => false;
        public double Durata => 0;
        public double Posizione => 0;
        public double PosizioneAncora => 0;
        public double Volume { set { } }
        public RegolazioniWeb Regolazioni { set { } }
        public IPlaybackSource Sorgente => sorgente;
        public bool? Entrato => null;
        public Task<bool> Carica(string id, Playable trovato, string? album, bool parte = true) => Task.FromResult(false);
        public void Prepara(string id, Playable? trovato, string? album) { }
        public bool SaltaAlPreparato(string id) => false;
        public void Vuole(string id, bool suona) { }
        public void Suona() { }
        public void Pausa() { }
        public void Vai(double secondi) { }
        public void Ferma() { }
        public Task<bool> Scalda() => Task.FromResult(true);
        public bool SitoAperto => false;
        public Task<IReadOnlyList<VersioneWeb>> Versioni(Track brano) => Task.FromResult<IReadOnlyList<VersioneWeb>>([]);
        public void Scegli(VersioneWeb versione, Track brano) { }
        public void Dimentica(Track brano) { }
        public Task Entra() => Task.CompletedTask;
        public Task Esci() => Task.CompletedTask;
        public Action? ServeProssimo { get; set; }
        public Action<string>? Passato { get; set; }
        public Action<string>? Finito { get; set; }
        public Action<string>? PreparatoRifiutato { get; set; }
        public Action? Cambiato { get; set; }
    }

    static bool Aspetta(Func<bool> condizione, double secondi = 10)
    {
        var limite = DateTime.UtcNow.AddSeconds(secondi);
        while (DateTime.UtcNow < limite)
        {
            Dispatcher.UIThread.RunJobs();
            if (condizione()) return true;
            Thread.Sleep(10);
        }
        Dispatcher.UIThread.RunJobs();
        return condizione();
    }

    static Lettore Con(SorgenteWeb web) => new()
    {
        PerFinta = false,
        InSilenzio = true,
        CreaMotoreWeb = _ => new MotoreFinto(web),
    };

    static Track Brano() => new() { Key = "prova:a", Title = "A", Artists = [new ArtistRef("Artista")], DurationMs = 1_500 };

    [AvaloniaFact]
    public void ConIlSitoCheNonRispondeSiDiceCosiENonCheIlBranoNonCe()
    {
        var web = new SorgenteWeb("rotta");
        var lettore = Con(web);
        lettore.Suona(Brano());
        Assert.True(Aspetta(() => lettore.AvvisoBrano is not null));
        Assert.Equal(Lettore.NonRaggiungibile, lettore.AvvisoBrano);
        Assert.False(lettore.PuoCercareVersioni);
        Assert.Equal(1, web.Domande);
    }

    [AvaloniaFact]
    public void PremerePlayDiNuovoRiprovaSubitoSenzaAspettareDueMinuti()
    {
        var web = new SorgenteWeb("rotta");
        var lettore = Con(web);
        lettore.Suona(Brano());
        Assert.True(Aspetta(() => lettore.AvvisoBrano is not null));
        lettore.Alterna();
        Assert.True(Aspetta(() => web.Domande == 2), "il secondo play non ha richiesto il brano al sito");
    }

    [AvaloniaFact]
    public void ConIlSitoCheNonHaIlBranoRestaNonTrovato()
    {
        var web = new SorgenteWeb("no");
        var lettore = Con(web);
        lettore.Suona(Brano());
        Assert.True(Aspetta(() => lettore.AvvisoBrano is not null));
        Assert.Equal(Lettore.NonTrovato, lettore.AvvisoBrano);
    }

    // MARK: Tastiera e testo aperto

    [AvaloniaFact]
    public void LoSpazioFaPlayPausaAncheConUnPulsanteInFocus()
    {
        // dopo un clic il pulsante tiene il fuoco: lo spazio deve fermare la musica, non premere di nuovo il pulsante
        var (finestra, app) = Scatti.Prepara("home", scuro: true);
        var impostazioni = finestra.GetVisualDescendants().OfType<Button>()
            .First(b => Avalonia.Automation.AutomationProperties.GetName(b) == "Settings");
        app.Lettore.Suona(new Track { Key = "prova:spazio", Title = "Spazio", Artists = [new ArtistRef("Artista")], DurationMs = 200_000 });
        impostazioni.Focus();
        Scatti.Aspetta();
        var suonava = app.Lettore.Suonando;
        finestra.KeyPress(Key.Space, RawInputModifiers.None, PhysicalKey.Space, " ");
        finestra.KeyRelease(Key.Space, RawInputModifiers.None, PhysicalKey.Space, " ");
        Scatti.Aspetta();
        Assert.NotEqual(suonava, app.Lettore.Suonando);
        Assert.Equal(TipoPagina.Home, app.PaginaAperta.Tipo);
    }

    [AvaloniaFact]
    public void ConUnFoglioApertoLoSpazioRestaAlPulsante()
    {
        var (finestra, app) = Scatti.Prepara("home", scuro: true);
        app.Lettore.Suona(new Track { Key = "prova:spazio", Title = "Spazio", Artists = [new ArtistRef("Artista")], DurationMs = 200_000 });
        app.Domanda = new Domanda("Title", "Text", "Do it", () => { });
        Scatti.Aspetta();
        var suonava = app.Lettore.Suonando;
        finestra.KeyPress(Key.Space, RawInputModifiers.None, PhysicalKey.Space, " ");
        finestra.KeyRelease(Key.Space, RawInputModifiers.None, PhysicalKey.Space, " ");
        Scatti.Aspetta();
        Assert.Equal(suonava, app.Lettore.Suonando);
    }

    [AvaloniaFact]
    public void ConIlTestoApertoLaFinestraSiSposta()
    {
        // il testo copre anche la barra in alto: sopra di lui serve una striscia da cui trascinare la finestra
        var (finestra, _) = Scatti.Prepara("testo", scuro: true);
        var testo = finestra.GetVisualDescendants().OfType<VistaTesto>().First();
        var involucro = Assert.IsAssignableFrom<Panel>(testo.GetVisualParent());
        Assert.Contains(involucro.Children.OfType<Border>(), b => WindowDecorationProperties.GetElementRole(b) == WindowDecorationsElementRole.TitleBar);
    }
}
