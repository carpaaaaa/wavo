using Avalonia.Headless.XUnit;
using Avalonia.Threading;
using App.Stato;
using PlayerCore;
using PlayerModels;

namespace App.Tests;

/// <summary>
/// Come parte un brano sul lettore web, visto da chi preme (carpa, 1 dicembre: «quando premo si mettono prima in pausa,
/// poi vanno avviate»). Un secondo clic subito dopo non mette in pausa; una pausa chiesta mentre carica vale per il brano
/// nuovo e non per quello di prima; lo stesso brano premuto di nuovo non ricomincia; «avanti» usa il brano già pronto
/// nell'altra piastra.
/// </summary>
public class AvvioFluido
{
    /// <summary>Il sito finto: trova sempre il brano, quando gli si dice.</summary>
    sealed class Sito : PlaybackSource
    {
        public TaskCompletionSource<bool>? Attesa;
        public override string Id => "youtube";
        public override string DisplayName => "YouTube Music";
        public override async Task<Playable?> ResolveAsync(Track track, CancellationToken cancellationToken = default)
        {
            if (Attesa is { } a) await a.Task;
            return new Playable { Url = new Uri("https://music.youtube.com/watch?v=abcdefghijk"), SourceId = "youtube" };
        }
    }

    /// <summary>Il lettore web finto: segna ogni caricamento e ogni comando, e carica quando gli si dice.</summary>
    sealed class Motore(IPlaybackSource sorgente) : IMotoreWeb
    {
        public readonly List<(string Id, bool Parte)> Caricati = [];
        public readonly List<(string Id, bool Suona)> Voluti = [];
        public TaskCompletionSource<bool>? Attesa;
        /// <summary>Il brano pronto nella piastra di riserva.</summary>
        public string? Pronto;
        public int Pause;
        bool? voluto;

        public StatoWeb Stato { get; set; } = StatoWeb.Fermo;
        public bool BloccatoPerAccesso => false;
        public double Durata => 200;
        public double Posizione => 0;
        public double PosizioneAncora => 0;
        public double Volume { set { } }
        public RegolazioniWeb Regolazioni { set { } }
        public IPlaybackSource Sorgente => sorgente;
        public bool? Entrato => null;

        public async Task<bool> Carica(string id, Playable trovato, string? album, bool parte = true)
        {
            Caricati.Add((id, parte));
            voluto = null;
            Stato = StatoWeb.Carica;
            if (Attesa is { } a) await a.Task;
            Stato = voluto ?? parte ? StatoWeb.Suona : StatoWeb.Pausa;
            return true;
        }

        public void Prepara(string id, Playable? trovato, string? album) { }

        public bool SaltaAlPreparato(string id)
        {
            if (Pronto != id) return false;
            Pronto = null;
            Stato = StatoWeb.Suona;
            Passato?.Invoke(id);
            return true;
        }

        public void Vuole(string id, bool suona)
        {
            Voluti.Add((id, suona));
            voluto = suona;
        }

        public void Suona() => Stato = StatoWeb.Suona;
        public void Pausa() { Pause++; Stato = StatoWeb.Pausa; }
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
    }

    static readonly Track A = Brano("a"), B = Brano("b"), C = Brano("c");

    static Track Brano(string nome) => new() { Key = "prova:" + nome, Title = nome.ToUpperInvariant(), Artists = [new ArtistRef("Artista")], DurationMs = 200_000 };

    static (Lettore Lettore, Motore Motore, Sito Sito) Con()
    {
        var sito = new Sito();
        Motore? motore = null;
        var lettore = new Lettore
        {
            PerFinta = false,
            InSilenzio = true,
            CreaMotoreWeb = _ => motore = new Motore(sito),
        };
        lettore.PreparaMotore();
        return (lettore, motore!, sito);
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

    /// <summary>Lascia passare il tempo del doppio clic, facendo girare l'interfaccia.</summary>
    static void OltreIlDoppioClic() => Aspetta(() => false, 0.7);

    [AvaloniaFact]
    public void UnSecondoClicSubitoDopoNonMetteInPausa()
    {
        var (lettore, motore, _) = Con();
        motore.Attesa = new TaskCompletionSource<bool>();
        lettore.Suona(A, [A, B]);
        // il secondo clic del doppio clic, sul tasto che adesso mostra la pausa
        lettore.Alterna();
        Assert.True(lettore.Suonando);
        Assert.True(Aspetta(() => motore.Caricati.Count == 1));
        motore.Attesa.SetResult(true);
        Assert.True(Aspetta(() => !lettore.InCaricamento));
        Assert.Equal(("prova:a", true), motore.Caricati[0]);
        Assert.Empty(motore.Voluti);
        Assert.Equal(0, motore.Pause);
        Assert.True(lettore.Suonando);
    }

    [AvaloniaFact]
    public void UnaPausaMentreCaricaValePerIlBranoNuovo()
    {
        var (lettore, motore, _) = Con();
        motore.Attesa = new TaskCompletionSource<bool>();
        lettore.Suona(A, [A, B]);
        Assert.True(Aspetta(() => motore.Caricati.Count == 1));
        OltreIlDoppioClic();
        lettore.Alterna();
        // l'icona dice subito la pausa, e il comando va al brano che si sta caricando
        Assert.False(lettore.Suonando);
        Assert.Equal([("prova:a", false)], motore.Voluti);
        motore.Attesa.SetResult(true);
        Assert.True(Aspetta(() => !lettore.InCaricamento));
        Assert.False(lettore.Suonando);
        Assert.Equal(0, motore.Pause);
    }

    [AvaloniaFact]
    public void UnaPausaMentreSiCercaFaArrivareIlBranoFermo()
    {
        var (lettore, motore, sito) = Con();
        sito.Attesa = new TaskCompletionSource<bool>();
        lettore.Suona(A, [A, B]);
        OltreIlDoppioClic();
        lettore.Alterna();
        Assert.False(lettore.Suonando);
        sito.Attesa.SetResult(true);
        Assert.True(Aspetta(() => !lettore.InCaricamento));
        // il caricamento parte già fermo: non c'è niente da fermare dopo
        Assert.Equal(("prova:a", false), motore.Caricati.Single());
        Assert.False(lettore.Suonando);
    }

    [AvaloniaFact]
    public void PlayDopoUnaPausaMentreCaricaLoFaPartire()
    {
        var (lettore, motore, _) = Con();
        motore.Attesa = new TaskCompletionSource<bool>();
        lettore.Suona(A, [A, B]);
        Assert.True(Aspetta(() => motore.Caricati.Count == 1));
        OltreIlDoppioClic();
        lettore.Alterna();
        lettore.Alterna();
        Assert.True(lettore.Suonando);
        motore.Attesa.SetResult(true);
        Assert.True(Aspetta(() => !lettore.InCaricamento));
        Assert.True(lettore.Suonando);
    }

    [AvaloniaFact]
    public void LoStessoBranoPremutoDiNuovoNonRicomincia()
    {
        var (lettore, motore, _) = Con();
        motore.Attesa = new TaskCompletionSource<bool>();
        lettore.Suona(A, [A, B]);
        Assert.True(Aspetta(() => motore.Caricati.Count == 1));
        // il doppio clic sulla riga, dopo il clic sul suo tasto
        lettore.Suona(A, [A, B, C]);
        Aspetta(() => motore.Caricati.Count > 1, 0.5);
        Assert.Single(motore.Caricati);
        Assert.Equal(3, lettore.Coda.Count);
        motore.Attesa.SetResult(true);
        Assert.True(Aspetta(() => !lettore.InCaricamento));
        Assert.True(lettore.Suonando);
    }

    [AvaloniaFact]
    public void AvantiUsaIlBranoGiaProntoNellAltraPiastra()
    {
        var (lettore, motore, _) = Con();
        lettore.Suona(A, [A, B]);
        Assert.True(Aspetta(() => !lettore.InCaricamento && lettore.Suonando));
        motore.Pronto = B.Key;
        lettore.Avanti();
        Assert.Equal(B.Key, lettore.Corrente?.Key);
        Assert.False(lettore.InCaricamento);
        Assert.True(lettore.Suonando);
        // niente ricerca e niente caricamento: il brano era già lì
        Aspetta(() => motore.Caricati.Count > 1, 0.5);
        Assert.Single(motore.Caricati);
    }

    [AvaloniaFact]
    public void AvantiSenzaBranoProntoLoCaricaComeSempre()
    {
        var (lettore, motore, _) = Con();
        lettore.Suona(A, [A, B]);
        Assert.True(Aspetta(() => !lettore.InCaricamento));
        lettore.Avanti();
        Assert.Equal(B.Key, lettore.Corrente?.Key);
        Assert.True(Aspetta(() => motore.Caricati.Count == 2 && !lettore.InCaricamento));
        Assert.Equal(("prova:b", true), motore.Caricati[1]);
    }

    [AvaloniaFact]
    public void LaPiastraCheCaricaIlBranoDopoNonMostraLaPausa()
    {
        var (lettore, motore, _) = Con();
        lettore.Suona(A, [A, B]);
        Assert.True(Aspetta(() => !lettore.InCaricamento));
        // il passaggio da solo al brano dopo, non ancora pronto: la piastra carica, e sta per suonare
        motore.Stato = StatoWeb.Carica;
        Assert.True(lettore.Suonando);
        lettore.Alterna();
        Assert.Equal(1, motore.Pause);
    }
}
