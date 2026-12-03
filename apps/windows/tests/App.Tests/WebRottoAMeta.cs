using Avalonia.Headless.XUnit;
using Avalonia.Threading;
using App.Stato;
using PlayerCore;
using PlayerModels;

namespace App.Tests;

/// <summary>
/// Il lettore web che si rompe a metà brano: prima la musica si fermava senza un avviso e senza andare avanti, perché
/// lo stato della piastra si controllava solo subito dopo il caricamento.
/// </summary>
public class WebRottoAMeta
{
    /// <summary>Il lettore web trova tutto, su YouTube Music.</summary>
    sealed class SorgenteWeb : PlaybackSource
    {
        public override string Id => "youtube";
        public override string DisplayName => "YouTube Music";
        public override Task<Playable?> ResolveAsync(Track track, CancellationToken cancellationToken = default) =>
            Task.FromResult<Playable?>(new Playable { Url = new Uri("https://music.youtube.com/watch?v=" + track.Key), SourceId = "youtube" });
    }

    /// <summary>Un lettore web finto: carica e suona, e la prova decide quando si rompe.</summary>
    sealed class MotoreFinto(IPlaybackSource sorgente) : IMotoreWeb
    {
        public StatoWeb Stato { get; set; } = StatoWeb.Fermo;
        public bool Bloccato { get; set; }
        public bool BloccatoPerAccesso => Bloccato;
        public bool Domanda { get; set; }
        public bool DomandaDelSito => Domanda;
        public string? Caricato;
        public double Durata => 200;
        public double Posizione => 30;
        public double PosizioneAncora => 30;
        public double Volume { set { } }
        public RegolazioniWeb Regolazioni { set { } }
        public IPlaybackSource Sorgente => sorgente;
        public bool? Entrato => null;
        public Task<bool> Carica(string id, Playable trovato, string? album, bool parte = true)
        {
            Caricato = id;
            Stato = StatoWeb.Suona;
            return Task.FromResult(true);
        }
        public void Prepara(string id, Playable? trovato, string? album) { }
        public bool SaltaAlPreparato(string id) => false;
        public void Vuole(string id, bool suona) { }
        public void Suona() => Stato = StatoWeb.Suona;
        public void Pausa() => Stato = StatoWeb.Pausa;
        public void Vai(double secondi) { }
        public void Ferma() => Stato = StatoWeb.Fermo;
        public Task<bool> Scalda() => Task.FromResult(true);
        public bool SitoAperto => true;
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

        /// <summary>La piastra cambia stato da sola, come quando la pagina va in errore.</summary>
        public void Diventa(StatoWeb stato) { Stato = stato; Cambiato?.Invoke(); }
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

    static Track Brano(string chiave) => new() { Key = chiave, Title = chiave.ToUpperInvariant(), Artists = [new ArtistRef("Artista")], DurationMs = 200_000 };

    static (Lettore, MotoreFinto) Avviato()
    {
        MotoreFinto? motore = null;
        var lettore = new Lettore
        {
            PerFinta = false,
            InSilenzio = true,
            Continua = false,
            CreaMotoreWeb = _ => motore = new MotoreFinto(new SorgenteWeb()),
        };
        Track a = Brano("a"), b = Brano("b");
        lettore.Suona(a, [a, b]);
        Assert.True(Aspetta(() => motore?.Caricato == "a" && !lettore.InCaricamento), "il primo brano non parte");
        Assert.Null(lettore.AvvisoBrano);
        return (lettore, motore!);
    }

    [AvaloniaFact]
    public void UnaPaginaCheVaInErroreAMetaPassaAlBranoDopo()
    {
        var (lettore, motore) = Avviato();
        motore.Diventa(StatoWeb.Errore);
        Assert.Equal("Can't play this song", lettore.AvvisoBrano);
        Assert.True(Aspetta(() => lettore.Corrente?.Key == "b" && motore.Caricato == "b"), "non va avanti: " + lettore.Corrente?.Key);
    }

    [AvaloniaFact]
    public void UnMuroDelSitoSiDiceMaNonSaltaTuttiIBrani()
    {
        var (lettore, motore) = Avviato();
        motore.Bloccato = true;
        motore.Diventa(StatoWeb.Bloccato);
        Assert.Equal("This song needs a YouTube sign-in", lettore.AvvisoBrano);
        Assert.False(Aspetta(() => lettore.Corrente?.Key == "b", 2.5));
    }

    [AvaloniaFact]
    public void LaDomandaDelSitoNonEUnGuasto()
    {
        var (lettore, motore) = Avviato();
        motore.Domanda = true;
        motore.Diventa(StatoWeb.Bloccato);
        Assert.Null(lettore.AvvisoBrano);
        Assert.Equal("a", lettore.Corrente?.Key);
    }
}
