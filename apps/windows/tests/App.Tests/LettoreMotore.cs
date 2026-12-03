using Avalonia.Headless.XUnit;
using Avalonia.Threading;
using App.Stato;
using NAudio.Wave;
using PlayerCore;
using PlayerModels;

namespace App.Tests;

/// <summary>
/// Il lettore col motore dei file vero, in silenzio e senza rete: brani di un secondo e mezzo scritti su disco, una
/// sorgente finta che li trova, l'uscita muta che va col tempo vero. Senza lettore web (non c'è fuori da Windows).
/// </summary>
public class LettoreMotore : IDisposable
{
    readonly string cartella = Path.Combine(Path.GetTempPath(), "lettore-motore-" + Guid.NewGuid().ToString("N"));

    public LettoreMotore() => Directory.CreateDirectory(cartella);

    public void Dispose()
    {
        try { Directory.Delete(cartella, recursive: true); } catch (Exception) { }
    }

    static Track Brano(string chiave, string artista = "Artista") =>
        new() { Key = chiave, Title = chiave.ToUpperInvariant(), Artists = [new ArtistRef(artista)], DurationMs = 1_500 };

    /// <summary>Un tono basso di un secondo e mezzo.</summary>
    Uri Tono(string nome)
    {
        var percorso = Path.Combine(cartella, nome + ".wav");
        using (var scrittore = new WaveFileWriter(percorso, new WaveFormat(44_100, 16, 2)))
        {
            var campioni = new float[44_100 * 3];
            for (var i = 0; i < campioni.Length / 2; i++) campioni[2 * i] = campioni[2 * i + 1] = 0.05f * MathF.Sin(2 * MathF.PI * 440 * i / 44_100f);
            scrittore.WriteSamples(campioni, 0, campioni.Length);
        }
        return new Uri(percorso);
    }

    /// <summary>Una sorgente che conosce solo i brani che le si danno.</summary>
    sealed class Finta(string id, IReadOnlyDictionary<string, Uri> brani, bool anteprima = false) : PlaybackSource
    {
        public override string Id => id;
        public override string DisplayName => id;
        public override bool IsPreviewOnly => anteprima;
        public override Task<Playable?> ResolveAsync(Track track, CancellationToken cancellationToken = default) =>
            Task.FromResult(brani.TryGetValue(track.Key, out var url)
                ? new Playable { Url = url, SourceId = id, IsPreview = anteprima, DurationMs = anteprima ? 30_000 : null }
                : null);
    }

    Lettore Vero(params IPlaybackSource[] sorgenti) => new()
    {
        PerFinta = false,
        InSilenzio = true,
        SorgentiAperte = sorgenti,
        // i toni di prova sono file: le sorgenti finte sono «file scelti qui»
        SorgentiDiFile = new HashSet<string> { "finta", "anteprima" },
        Continua = true,
        RegolazioniFile = () => new PlayerAudio.AudioSettings(crossfadeSeconds: 0),
    };

    /// <summary>Fa girare l'interfaccia finché la condizione è vera (al massimo dieci secondi).</summary>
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

    [AvaloniaFact]
    public void SuonaEPassaAlBranoDopoDaSolo()
    {
        var a = Brano("a");
        var b = Brano("b");
        var lettore = Vero(new Finta("finta", new Dictionary<string, Uri> { ["a"] = Tono("a"), ["b"] = Tono("b") }));
        var detti = new List<(string? Chiave, bool Suona)>();
        lettore.Racconta = (brano, _, _, suona) => detti.Add((brano?.Key, suona));
        lettore.Suona(a, [a, b]);
        Assert.True(Aspetta(() => lettore.Suonando && !lettore.InCaricamento && lettore.Durata > 1), "il primo brano non parte");
        Assert.Equal("a", lettore.Corrente!.Key);
        Assert.Null(lettore.AvvisoBrano);
        Assert.Equal("finta", lettore.SorgenteCorrente);
        Assert.Equal(1.5, lettore.Durata, 1);
        // il sistema, Discord e gli amici sanno che suona
        Assert.True(Aspetta(() => detti.Count > 0 && detti[^1] == ("a", true)), string.Join(", ", detti));
        // finito il primo, il secondo parte da solo
        Assert.True(Aspetta(() => lettore.Corrente?.Key == "b" && lettore.Suonando), "il secondo brano non parte da solo");
        // finito anche quello, senza riproduzione automatica, ci si ferma
        Assert.True(Aspetta(() => !lettore.Suonando), "a fine coda non si ferma");
        Assert.Equal("b", lettore.Corrente!.Key);
        Assert.True(Aspetta(() => detti[^1] == ("b", false)), string.Join(", ", detti));
    }

    /// <summary>
    /// La stessa canzone due volte, coi brani che passano da soli (il motore segue il brano preparato, come quando
    /// nessuno tocca niente): prima, arrivato alla seconda copia, il lettore tornava al brano dopo la prima.
    /// </summary>
    [AvaloniaFact]
    public void LaStessaCanzoneDueVolteDaSolaNonGiraInTondo()
    {
        Track a = Brano("a"), b = Brano("b"), c = Brano("c");
        var lettore = Vero(new Finta("finta", new Dictionary<string, Uri> { ["a"] = Tono("a"), ["b"] = Tono("b"), ["c"] = Tono("c") }));
        lettore.Continua = false;
        var sentiti = new List<string>();
        lettore.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName == nameof(Lettore.Corrente) && lettore.Corrente is { } ora && (sentiti.Count == 0 || sentiti[^1] != ora.Key))
                sentiti.Add(ora.Key);
        };
        lettore.Suona(a, [a, b, a, c]);
        Assert.True(Aspetta(() => lettore.Corrente?.Key == "c" || sentiti.Count >= 5, 20), "non arriva a c: " + string.Join(", ", sentiti));
        Assert.True(Aspetta(() => !lettore.Suonando, 10), "a fine coda non si ferma");
        Assert.Equal(["a", "b", "a", "c"], sentiti);
    }

    [AvaloniaFact]
    public void IlRitardoDelMotoreSiTogliUnaVolta()
    {
        // L'uscita del motore dei file ha un buffer di 250 ms: la sua posizione dal vivo lo toglie già. Il testo toglie
        // in più solo il ritardo scelto per l'uscita (qui 100 ms), non di nuovo quello del motore.
        var lettore = Vero(new Finta("finta", new Dictionary<string, Uri> { ["a"] = Tono("a") }));
        lettore.UscitaFile = () => new PlayerAudio.NullAudioOutput(44_100, realTime: true) { Latency = 0.25 };
        lettore.RitardoUscita = () => 0.1;
        lettore.Suona(Brano("a"));
        Assert.True(Aspetta(() => lettore.Suonando && !lettore.InCaricamento && lettore.PosizioneOra() > 0.3), "il brano non parte");
        var ora = lettore.PosizioneOra();
        var testo = lettore.PosizioneTesto();
        Assert.InRange(testo - ora, -0.1 - 0.03, -0.1 + 0.03);
    }

    [AvaloniaFact]
    public void UnBranoCheNessunoHa()
    {
        var lettore = Vero(new Finta("finta", new Dictionary<string, Uri>()));
        lettore.Suona(Brano("x"));
        Assert.True(Aspetta(() => lettore.AvvisoBrano is not null));
        Assert.Equal("Can't find this song", lettore.AvvisoBrano);
        Assert.False(lettore.InCaricamento);
    }

    [AvaloniaFact]
    public void UnFileDaUnaSorgenteDiReteNonSiApre()
    {
        // Un brano arrivato da fuori che porta un file (qui uno vero, sul disco): il motore non lo apre. Su Windows un
        // file:// con un nome di macchina sarebbe una cartella condivisa di rete.
        var lettore = Vero(new Finta("rete", new Dictionary<string, Uri> { ["a"] = Tono("a"), ["b"] = new Uri("file://attacker.example/s/b.wav") }));
        lettore.Suona(Brano("a"));
        Assert.True(Aspetta(() => lettore.AvvisoBrano is not null));
        Assert.Equal("Can't find this song", lettore.AvvisoBrano);
        Assert.False(lettore.Suonando);
        lettore.Suona(Brano("b"));
        Assert.True(Aspetta(() => lettore.AvvisoBrano is not null && lettore.Corrente?.Key == "b"));
        Assert.False(lettore.Suonando);
    }

    [AvaloniaFact]
    public void UnBranoAutomaticoCheNessunoHaSiSalta()
    {
        var a = Brano("a");
        var lettore = Vero(new Finta("finta", new Dictionary<string, Uri> { ["a"] = Tono("a"), ["buono"] = Tono("buono") }));
        lettore.TrovaAltri = (_, _, _, _) => Task.FromResult<IReadOnlyList<Track>>([Brano("assente", "Altro"), Brano("buono", "Terzo")]);
        lettore.Suona(a, [a]);
        Assert.Equal(["assente", "buono"], lettore.Prossimi.Select(t => t.Key).ToList());
        // finito il primo, quello che nessuno ha si toglie dalla coda e si passa al dopo
        Assert.True(Aspetta(() => lettore.Corrente?.Key == "buono" && lettore.Suonando), $"suona {lettore.Corrente?.Key}");
        Assert.DoesNotContain(lettore.Coda, t => t.Key == "assente");
        Assert.Null(lettore.AvvisoBrano);
    }

    [AvaloniaFact]
    public void LAnteprimaHaIlTestoSenzaTempi()
    {
        var lettore = Vero(new Finta("anteprima", new Dictionary<string, Uri> { ["a"] = Tono("a") }, anteprima: true));
        lettore.CaricaTesto = (_, _) => Task.FromResult(new TestoCaricato(
            [new RigaATempo(0, 1, 2, [new ParolaATempo("prima", 1, 1.5), new ParolaATempo("riga", 1.5, 2)]),
             new RigaATempo(1, 3, 4, [new ParolaATempo("seconda", 3, 4)])], null, true));
        lettore.Suona(Brano("a"));
        Assert.True(Aspetta(() => lettore.SoloAnteprima && lettore.TestoSemplice is not null && !lettore.InCaricamento));
        Assert.Equal("Preview only", lettore.AvvisoBrano);
        Assert.Empty(lettore.Righe);
        Assert.Equal("prima riga\nseconda", lettore.TestoSemplice);
        Assert.True(lettore.PuoCercareVersioni);
    }
}
