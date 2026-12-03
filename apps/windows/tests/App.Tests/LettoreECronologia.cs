using App.Stato;
using PlayerCore;
using PlayerModels;

namespace App.Tests;

/// <summary>
/// Le regole del lettore che non dipendono dai motori (docs/PLAYER.md, sezioni 2, 4 e 8): la coda che non finisce
/// mai, le canzoni mai rimesse, la cronologia su disco. Il tempo è quello per finta, come negli scatti.
/// </summary>
public class LettoreECronologia
{
    static Track Brano(string chiave, string artista = "Artista", string? titolo = null) =>
        new() { Key = chiave, Title = titolo ?? chiave.ToUpperInvariant(), Artists = [new ArtistRef(artista)], DurationMs = 180_000 };

    /// <summary>Un lettore con la riproduzione automatica: chi trova altri brani risponde subito con questi.</summary>
    static (Lettore Lettore, List<(Track Seme, IReadOnlySet<string> Evitando, IReadOnlySet<string> Recenti)> Domande) ConAltri(params Track[] altri)
    {
        var domande = new List<(Track, IReadOnlySet<string>, IReadOnlySet<string>)>();
        var lettore = new Lettore
        {
            Adesso = () => new DateTimeOffset(2026, 11, 27, 21, 0, 0, TimeSpan.Zero),
            Continua = true,
            TrovaAltri = (seme, evitando, recenti, quanti) =>
            {
                domande.Add((seme, evitando, recenti));
                return Task.FromResult<IReadOnlyList<Track>>(altri.Take(quanti).ToList());
            },
        };
        return (lettore, domande);
    }

    [Fact]
    public void LaCodaSiRiforniscePrimaDiFinire()
    {
        var (lettore, domande) = ConAltri(Brano("x", "Altro"), Brano("y", "Terzo"));
        var a = Brano("a");
        lettore.Suona(a, [a]);
        // meno di quattro brani dopo quello in corso: si chiedono subito, continuando dall'ultimo della coda
        var domanda = Assert.Single(domande);
        Assert.Equal("a", domanda.Seme.Key);
        Assert.Contains(SongIdentity.Key(a), domanda.Evitando);
        Assert.Contains(SongIdentity.ArtistKey(a), domanda.Recenti);
        Assert.Equal(["x", "y"], lettore.Prossimi.Select(b => b.Key).ToList());
        Assert.True(lettore.Automatici.SetEquals(["x", "y"]));
    }

    /// <summary>
    /// Una playlist con la stessa canzone due volte (capita spesso nelle playlist importate): arrivati alla seconda, il
    /// lettore si credeva alla prima e ripeteva il pezzo di mezzo all'infinito.
    /// </summary>
    [Fact]
    public void LaStessaCanzoneDueVolteNonFaGirareInTondo()
    {
        var lettore = new Lettore { Adesso = () => new DateTimeOffset(2026, 11, 27, 21, 0, 0, TimeSpan.Zero) };
        Track a = Brano("a"), b = Brano("b"), c = Brano("c");
        lettore.Suona(a, [a, b, a, c]);
        var suonati = new List<string> { lettore.Corrente!.Key };
        for (var i = 0; i < 3; i++) { lettore.Avanti(); suonati.Add(lettore.Corrente!.Key); }
        Assert.Equal(["a", "b", "a", "c"], suonati);
        Assert.Empty(lettore.Prossimi);
    }

    [Fact]
    public void MaiDueVolteLaStessaCanzone()
    {
        // la stessa canzone in un'altra edizione (rimasterizzata, con un'altra chiave) conta come già suonata
        var (lettore, _) = ConAltri(Brano("isrc:2", "Artista", "A (2011 Remaster)"), Brano("z", "Altro"), Brano("z2", "Altro", "Z"));
        lettore.Suona(Brano("a"));
        Assert.Equal(["z"], lettore.Prossimi.Select(b => b.Key).ToList());
    }

    [Fact]
    public void UnBranoToltoAManoNonTorna()
    {
        var (lettore, domande) = ConAltri(Brano("x", "Altro"));
        lettore.Suona(Brano("a"));
        lettore.TogliDaiProssimi(0);
        Assert.Empty(lettore.Prossimi);
        // in fondo alla coda «avanti» non ricomincia da capo: aspetta brani nuovi e li chiede, ma «x» non torna
        lettore.Avanti();
        Assert.Equal("a", lettore.Corrente!.Key);
        Assert.Contains(SongIdentity.Key(Brano("x", "Altro")), domande[^1].Evitando);
        Assert.Empty(lettore.Prossimi);
    }

    [Fact]
    public void ConLaRipetizioneNienteBraniNuovi()
    {
        var (lettore, domande) = ConAltri(Brano("x", "Altro"));
        lettore.Ripeti = Ripeti.Tutto;
        var a = Brano("a");
        var b = Brano("b");
        lettore.Suona(a, [a, b]);
        Assert.Empty(domande);
        lettore.Avanti();
        lettore.Avanti();
        Assert.Equal("a", lettore.Corrente!.Key);
        // spenta la ripetizione, la coda riprende a rifornirsi
        lettore.Ripeti = Ripeti.No;
        Assert.Single(domande);
    }

    [Fact]
    public void IndietroDopoTreSecondiTornaAllInizio()
    {
        var (lettore, _) = ConAltri();
        var a = Brano("a");
        var b = Brano("b");
        lettore.Suona(a, [a, b]);
        lettore.Avanti();
        lettore.Cerca(10);
        lettore.Indietro();
        Assert.Equal("b", lettore.Corrente!.Key);
        Assert.Equal(0, lettore.Posizione, 6);
        lettore.Indietro();
        Assert.Equal("a", lettore.Corrente!.Key);
        // al primo brano con la riproduzione automatica non si salta in fondo
        lettore.Indietro();
        Assert.Equal("a", lettore.Corrente!.Key);
    }

    [Fact]
    public void LaCronologiaIgnoraLoStessoBranoEntroUnMinuto()
    {
        var cronologia = new Cronologia();
        var adesso = DateTimeOffset.Now;
        var a = Brano("a");
        cronologia.Registra(a, adesso);
        cronologia.Registra(a, adesso.AddSeconds(30));
        Assert.Single(cronologia.Voci);
        cronologia.Registra(a, adesso.AddSeconds(90));
        Assert.Equal(2, cronologia.Voci.Count);
        Assert.Equal([a], cronologia.PiuAscoltate(5));
        Assert.Contains(SongIdentity.Key(a), cronologia.Recenti());
    }

    [Fact]
    public void LaCronologiaStaSuDiscoPerAccount()
    {
        var cartella = Path.Combine(Path.GetTempPath(), "cronologia-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(cartella);
        try
        {
            var prima = new Cronologia(cartella);
            prima.Usa("u-1");
            prima.Registra(Brano("a"), DateTimeOffset.FromUnixTimeSeconds(1_800_000_000));
            prima.Usa(null);
            // il cambio di account scrive subito quello di prima; la scrittura è fuori dal filo, la si aspetta
            var file = Path.Combine(cartella, "Cronologia-account-u-1.json");
            for (var i = 0; i < 100 && !File.Exists(file); i++) Thread.Sleep(20);
            Assert.True(File.Exists(file));
            Assert.Contains("\"quando\":1800000000", File.ReadAllText(file));

            var dopo = new Cronologia(cartella);
            dopo.Usa("u-1");
            Assert.Equal("a", Assert.Single(dopo.Voci).Brano.Key);

            // un file rotto non si butta: si mette da parte
            File.WriteAllText(Path.Combine(cartella, "Cronologia-account-u-2.json"), "{rotto");
            var rotta = new Cronologia(cartella);
            rotta.Usa("u-2");
            Assert.Empty(rotta.Voci);
            Assert.True(File.Exists(Path.Combine(cartella, "Cronologia-account-u-2.json.bak")));
        }
        finally { Directory.Delete(cartella, recursive: true); }
    }
}
