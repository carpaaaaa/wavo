using Avalonia.Controls;
using Avalonia.Headless.XUnit;
using Avalonia.Interactivity;
using Avalonia.VisualTree;
using App.Design;
using App.Stato;
using App.Viste;
using PlayerCloud;
using PlayerModels;

namespace App.Tests;

/// <summary>
/// Il profilo vivo (Stato/ProfiloVivo.cs) e la scheda dell'ascolto sul profilo (Design/SchedaVivo.cs). L'app Mac non ha
/// prove sue per questi: queste sono nuove.
/// </summary>
public class ProfiloVivo
{
    static readonly DateTimeOffset Allora = new(2026, 12, 3, 20, 0, 0, TimeSpan.Zero);

    static Track Brano(int? durataMs = 180_000) => new()
    {
        Key = "isrc:TEST00000001", Title = "A track", Artists = [new ArtistRef("Someone")], Album = new AlbumRef("An album"), DurationMs = durataMs,
    };

    [Fact]
    public void LaPosizioneAvanzaSoloSeSuonaENonOltreLaFine()
    {
        var ascolto = new AscoltoVivo(Brano(), true, 42, Allora);
        Assert.Equal(52, ascolto.PosizioneOra(Allora.AddSeconds(10)), 6);
        // un orologio sfasato non porta indietro
        Assert.Equal(42, ascolto.PosizioneOra(Allora.AddSeconds(-30)), 6);
        Assert.Equal(180, ascolto.PosizioneOra(Allora.AddSeconds(500)), 6);
        Assert.False(ascolto.Finito(Allora.AddSeconds(10)));
        Assert.True(ascolto.Finito(Allora.AddSeconds(500)));
        var ferma = ascolto with { Suona = false };
        Assert.Equal(42, ferma.PosizioneOra(Allora.AddHours(1)), 6);
        Assert.False(ferma.Finito(Allora.AddHours(1)));
        // senza durata si va avanti e basta
        Assert.Equal(6, new AscoltoVivo(Brano(null), true, 1, Allora).PosizioneOra(Allora.AddSeconds(5)), 6);
    }

    [Fact]
    public void LEtichettaDiceQuandoComeSulMac()
    {
        Assert.Equal("Listening now", new AscoltoVivo(Brano(), true, 0, Allora).Etichetta(Allora.AddHours(9)));
        var ferma = new AscoltoVivo(Brano(), false, 0, Allora);
        Assert.Equal("Paused", ferma.Etichetta(Allora.AddMinutes(29)));
        Assert.Equal("Last played 30 minutes ago", ferma.Etichetta(Allora.AddMinutes(30)));
        Assert.Equal("Last played 1 hour ago", ferma.Etichetta(Allora.AddMinutes(119)));
        Assert.Equal("Last played 7 hours ago", ferma.Etichetta(Allora.AddHours(7).AddMinutes(40)));
        Assert.Equal("Last played 1 day ago", ferma.Etichetta(Allora.AddHours(30)));
        Assert.Equal("Last played 6 days ago", ferma.Etichetta(Allora.AddDays(6.5)));
        Assert.Equal("Last played 2 weeks ago", ferma.Etichetta(Allora.AddDays(15)));
        Assert.Equal("Last played 1 month ago", ferma.Etichetta(Allora.AddDays(40)));
        Assert.Equal("Last played 1 year ago", ferma.Etichetta(Allora.AddDays(400)));
    }

    [Fact]
    public void DalServerAlVivo()
    {
        var detto = new ServerTime(1_800_000_000_000);
        var ora = DateTimeOffset.UtcNow;
        var vivo = Converti.Vivo(new ProfileNote("slow records", new ServerTime(ora.AddHours(1))),
                                 new NowPlaying { Track = Brano(), Playing = true, PositionMs = 42_500, UpdatedAt = detto }, new JamHint("K7RM2X"));
        Assert.Equal("slow records", vivo.Nota?.Testo);
        Assert.Equal(42.5, vivo.Ascolto?.Posizione);
        Assert.Equal(detto.Date, vivo.Ascolto?.Aggiornato);
        Assert.True(vivo.Ascolto?.Suona);
        Assert.Equal("K7RM2X", vivo.Stanza);
        // una nota scaduta non c'è; senza niente dal server non c'è niente
        Assert.Null(Converti.Nota(new ProfileNote("old", new ServerTime(ora.AddHours(-1)))));
        Assert.Equal(new Vivo(), Converti.Vivo(note: null));
    }

    [Fact]
    public void IlProfiloApertoSegueGliAmici()
    {
        var prima = new AscoltoVivo(Brano(), true, 10, Allora);
        var profilo = new Profilo
        {
            Nome = "Giulia", Handle = "giuli", Id = "giuli", Amicizia = StatoAmicizia.Amico, Ascolta = prima.Brano, Suona = true,
            Vivo = new Vivo { Nota = new NotaVeloce("hello"), Ascolto = prima, Stanza = "K7RM2X" },
        };
        var dopo = new AscoltoVivo(Brano() with { Key = "isrc:TEST00000002", Title = "Another" }, false, 99, Allora.AddMinutes(1));
        var voce = new AmicoInAscolto("giuli", "Giulia", "giuli", null, 0, dopo.Brano, false) { Vivo = new Vivo { Ascolto = dopo, Nota = new NotaVeloce("new") } };
        var aggiornato = profilo.Aggiorna([voce]);
        Assert.Equal(dopo, aggiornato.Vivo.Ascolto);
        Assert.Equal("new", aggiornato.Vivo.Nota?.Testo);
        // la stanza non arriva con le voci degli amici: resta quella del profilo
        Assert.Equal("K7RM2X", aggiornato.Vivo.Stanza);
        Assert.Equal(dopo.Brano, aggiornato.Ascolta);
        Assert.False(aggiornato.Suona);
        // se non compare più ha smesso di condividere: l'ascolto sparisce, la nota resta
        var sparito = profilo.Aggiorna([]);
        Assert.Null(sparito.Vivo.Ascolto);
        Assert.Null(sparito.Ascolta);
        Assert.Equal("hello", sparito.Vivo.Nota?.Testo);
        // il mio profilo non cambia
        var mio = profilo with { Amicizia = StatoAmicizia.Io };
        Assert.Same(mio, mio.Aggiorna([voce]));
    }

    static List<string?> Testi(Control dove) => dove.GetVisualDescendants().OfType<TextBlock>().Select(t => t.Text).ToList();

    static bool Fino(Func<bool> condizione)
    {
        var limite = DateTime.UtcNow.AddSeconds(10);
        while (DateTime.UtcNow < limite)
        {
            Scatti.Aspetta();
            if (condizione()) return true;
        }
        return condizione();
    }

    [AvaloniaFact]
    public void SulProfiloDiUnAmicoCheSuonaSiInvitaInJamSenzaToccareLaCoda()
    {
        var (finestra, app) = Scatti.Prepara("persona:giuli", scuro: false);
        var scheda = finestra.GetVisualDescendants().OfType<SchedaAscolto>().Single();
        Assert.True(scheda.IsVisible);
        Assert.Contains("Listening now", Testi(scheda));
        Assert.Contains("Listen along", Testi(scheda));
        var tasto = scheda.GetVisualDescendants().OfType<TextBlock>().Single(t => t.Text == "Invite to jam").FindAncestorOfType<Button>()!;
        tasto.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
        Scatti.Aspetta();
        // la jam si apre accanto con l'invito partito, e senza il brano dell'amica: invitare non sceglie la musica
        Assert.Equal(Pannello.Jam, app.Pannello);
        Assert.Contains("giuli", app.Servizi.Jam.Stato!.Invitati);
        Assert.Empty(app.Servizi.Jam.Stato.Coda);
        Assert.Contains("Invited", Testi(scheda));
        finestra.Close();
    }

    [AvaloniaFact]
    public void SulProfiloDiUnAmicoCheSuonaSiAscoltaInsieme()
    {
        var (finestra, app) = Scatti.Prepara("persona:giuli", scuro: false);
        var scheda = finestra.GetVisualDescendants().OfType<SchedaAscolto>().Single();
        var suo = finestra.GetVisualDescendants().OfType<CartaAscolto>().Single().Brano.Key;
        var tasto = scheda.GetVisualDescendants().OfType<TextBlock>().Single(t => t.Text == "Listen along").FindAncestorOfType<Button>()!;
        tasto.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
        Assert.True(Fino(() => app.Ascolto.Attivo), "Listen along non comincia a seguire");
        // si sente il suo brano, nessuna jam, e il tasto diventa «Stop listening»
        Assert.Equal(suo, app.Lettore.Corrente?.Key);
        Assert.Null(app.Servizi.Jam.Stato);
        Assert.True(Fino(() => Testi(scheda).Contains("Stop listening")));
        app.Ascolto.Ferma();
        finestra.Close();
    }

    [AvaloniaFact]
    public void ChiOspitaUnaStanzaInvitaAEntrare()
    {
        var (finestra, _) = Scatti.Prepara("persona:sarabanda", scuro: false);
        var scheda = finestra.GetVisualDescendants().OfType<SchedaAscolto>().Single();
        Assert.Contains("Join their jam", Testi(scheda));
        finestra.Close();
    }

    [AvaloniaFact]
    public void ChiNonEAmicoNonHaLaScheda()
    {
        var (finestra, _) = Scatti.Prepara("persona:violavinile", scuro: false);
        Assert.False(finestra.GetVisualDescendants().OfType<SchedaAscolto>().Single().IsVisible);
        finestra.Close();
    }

    [AvaloniaFact]
    public void SulMioProfiloLaSchedaSegueIlLettoreSoloSeCondivido()
    {
        // senza rete «per te» resta vuoto: il brano si fa suonare qui (il lettore per finta, con l'orologio fermo)
        static Task Suona(AppModel app)
        {
            app.Lettore.Suona(Brano(), [Brano()]);
            app.Lettore.Cerca(4.6);
            return Task.CompletedTask;
        }
        var (finestra, app) = Scatti.Prepara("profilo", scuro: false, Suona);
        var scheda = finestra.GetVisualDescendants().OfType<SchedaAscolto>().Single();
        Assert.True(scheda.IsVisible);
        var testi = Testi(scheda);
        Assert.Contains("A track", testi);
        Assert.Contains("Listening now", testi);
        Assert.Contains("0:04", testi);
        Assert.Contains("3:00", testi);
        // sul mio profilo niente tasto
        Assert.Empty(scheda.GetVisualDescendants().OfType<TastoAscolto>());
        // segue il lettore: in pausa lo dice, con un brano nuovo cambia (la pagina intorno può rifarsi: la scheda si ricerca)
        app.Lettore.Alterna();
        Scatti.Aspetta();
        Assert.Contains("Paused", Testi(finestra.GetVisualDescendants().OfType<SchedaAscolto>().Single()));
        app.Lettore.Suona(Brano() with { Key = "isrc:TEST00000002", Title = "Another" });
        Scatti.Aspetta();
        Assert.Contains("Another", Testi(finestra.GetVisualDescendants().OfType<SchedaAscolto>().Single()));
        finestra.Close();

        var (spenta, _) = Scatti.Prepara("profilo", scuro: false, app =>
        {
            app.Servizi.Mondo!.Riservatezza = app.Servizi.Mondo.Riservatezza with { CondividiAscolto = false };
            return Suona(app);
        });
        Assert.False(spenta.GetVisualDescendants().OfType<SchedaAscolto>().Single().IsVisible);
        spenta.Close();
    }
}
