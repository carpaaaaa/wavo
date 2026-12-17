using Avalonia;
using Avalonia.Controls;
using Avalonia.Headless;
using Avalonia.Headless.XUnit;
using Avalonia.Input;
using Avalonia.Interactivity;
using Avalonia.Media;
using Avalonia.VisualTree;
using App.Design;
using App.Stato;
using App.Viste;
using PlayerModels;

namespace App.Tests;

/// <summary>
/// Più brani scelti con Ctrl-clic e Maiusc-clic, il menu che vale per tutti, «Play radio», e la riga sotto il puntatore
/// (il fondo intero, senza il lampo chiaro all'inizio).
/// </summary>
public class SceltaERadio
{
    /// <summary>Un brano inventato, col disco che ha un identificativo (così il suo nome nella riga è un link).</summary>
    static Track Inventato(string gruppo, int n) => new()
    {
        Key = $"prova:{gruppo}{n}", Title = $"{gruppo} {n}", Artists = [new ArtistRef($"Artista {n % 5}")],
        Album = new AlbumRef($"Disco {n % 4}", $"disco{n % 4}"), DurationMs = 180_000 + n * 1_000,
    };

    /// <summary>
    /// La finestra di <see cref="Scatti.Prepara"/> con dati tutti inventati, uguali ovunque: «Per te» di 32 brani e,
    /// se chiesta, aperta una playlist nuova di 8. Le classifiche del mondo di prova arrivano dalle registrazioni, che
    /// stanno solo sul Mac di chi le ha fatte: su GitHub mancano, «Per te» e le playlist restano vuote e le prove
    /// cadevano alla prima riga cercata.
    /// </summary>
    static (Finestra Finestra, AppModel App) Prepara(bool playlist) => Scatti.Prepara("home", true, async app =>
    {
        app.PerTe = [.. Enumerable.Range(0, 32).Select(n => Inventato("Per te", n))];
        // l'autoplay non pesca dalle registrazioni: le prove che lo vogliono gli danno i loro brani
        app.Lettore.TrovaAltri = (s, evitare, recenti, quanti) => Task.FromResult<IReadOnlyList<Track>>([]);
        app.Lettore.Suona(app.PerTe[0], app.PerTe);
        if (!playlist) return;
        var lista = await app.Servizi.Libreria.Crea("buonumore");
        await app.Servizi.Libreria.Aggiungi([.. Enumerable.Range(0, 8).Select(n => Inventato("In lista", n))], lista.Id);
        app.Vai(Pagina.Playlist(lista.Id));
    });

    static List<RigaBrano> Righe(Window finestra) => finestra.GetVisualDescendants().OfType<RigaBrano>().ToList();

    static Point Centro(Window finestra, Control c) => c.TranslatePoint(new Point(c.Bounds.Width / 2, c.Bounds.Height / 2), finestra)!.Value;

    /// <summary>Sul titolo della riga: al centro c'è il nome del disco, che è un link e porta alla sua pagina.</summary>
    static Point SulTitolo(Window finestra, Control riga) => riga.TranslatePoint(new Point(110, riga.Bounds.Height / 2), finestra)!.Value;

    static void Clic(Window finestra, Control riga, RawInputModifiers tasti = RawInputModifiers.None)
    {
        var punto = SulTitolo(finestra, riga);
        finestra.MouseMove(punto, tasti);
        finestra.MouseDown(punto, MouseButton.Left, tasti);
        finestra.MouseUp(punto, MouseButton.Left, tasti);
        Scatti.Aspetta();
    }

    /// <summary>Il nome del disco nella riga: un link alla sua pagina.</summary>
    static Button LinkDelDisco(RigaBrano riga) => riga.GetVisualDescendants().OfType<Button>()
        .First(b => Avalonia.Automation.AutomationProperties.GetName(b)?.StartsWith("Go to album") == true);

    static Color Risorsa(string nome) => ((ISolidColorBrush)Application.Current!.FindResource(Application.Current.ActualThemeVariant, nome)!).Color;

    /// <summary>Quali righe hanno il fondo della scelta.</summary>
    static List<int> Scelte(Window finestra)
    {
        var scelta = Risorsa("Scelta");
        return Righe(finestra).Select((r, i) => (r, i)).Where(x => x.r.Background is ISolidColorBrush b && b.Color == scelta).Select(x => x.i).ToList();
    }

    static List<string> Voci(ContextMenu menu) => menu.Items.OfType<MenuItem>().Select(v => v.Header as string ?? "").ToList();

    static void Premi(MenuItem voce) => voce.RaiseEvent(new RoutedEventArgs(MenuItem.ClickEvent));

    /// <summary>Il tasto destro su una riga, come lo apre chi usa l'app: il menu si riempie mentre si apre.</summary>
    static ContextMenu Destro(Window finestra, Control riga)
    {
        var punto = SulTitolo(finestra, riga);
        finestra.MouseMove(punto);
        finestra.MouseDown(punto, MouseButton.Right);
        finestra.MouseUp(punto, MouseButton.Right);
        Scatti.Aspetta();
        Assert.True(riga.ContextMenu!.IsOpen);
        return riga.ContextMenu;
    }

    [AvaloniaFact]
    public void CtrlClicSceglieMaiuscPrendeQuelleInMezzoClicSempliceEdEscLasciano()
    {
        var (finestra, _) = Prepara(playlist: true);
        Assert.True(Righe(finestra).Count >= 6);
        Assert.Empty(Scelte(finestra));
        Clic(finestra, Righe(finestra)[1], RawInputModifiers.Control);
        Clic(finestra, Righe(finestra)[3], RawInputModifiers.Control);
        Assert.Equal([1, 3], Scelte(finestra));
        // Ctrl-clic su una scelta la toglie
        Clic(finestra, Righe(finestra)[1], RawInputModifiers.Control);
        Assert.Equal([3], Scelte(finestra));
        // Maiusc-clic: dall'ultima toccata (la seconda riga) a questa
        Clic(finestra, Righe(finestra)[1], RawInputModifiers.Control);
        Clic(finestra, Righe(finestra)[4], RawInputModifiers.Shift);
        Assert.Equal([1, 2, 3, 4], Scelte(finestra));
        // il clic semplice lascia la scelta
        Clic(finestra, Righe(finestra)[5]);
        Assert.Empty(Scelte(finestra));
        // Esc pure
        Clic(finestra, Righe(finestra)[0], RawInputModifiers.Control);
        Clic(finestra, Righe(finestra)[2], RawInputModifiers.Control);
        Assert.Equal([0, 2], Scelte(finestra));
        finestra.KeyPress(Key.Escape, RawInputModifiers.None, PhysicalKey.Escape, null);
        Scatti.Aspetta();
        Assert.Empty(Scelte(finestra));
        finestra.Close();
    }

    [AvaloniaFact]
    public void CtrlEMaiuscSulNomeDelDiscoScelgonoLaRigaENonApronoIlDisco()
    {
        var (finestra, app) = Prepara(playlist: true);
        var pagina = app.PaginaAperta;
        // al centro della riga c'è il nome del disco, che col clic semplice porta alla sua pagina
        var link = LinkDelDisco(Righe(finestra)[4]);
        Assert.True(link.IsEnabled);
        var punto = Centro(finestra, link);
        Clic(finestra, Righe(finestra)[1], RawInputModifiers.Control);
        finestra.MouseMove(punto, RawInputModifiers.Shift);
        finestra.MouseDown(punto, MouseButton.Left, RawInputModifiers.Shift);
        finestra.MouseUp(punto, MouseButton.Left, RawInputModifiers.Shift);
        Scatti.Aspetta();
        Assert.Equal(pagina, app.PaginaAperta);
        Assert.Equal([1, 2, 3, 4], Scelte(finestra));
        finestra.MouseMove(punto, RawInputModifiers.Control);
        finestra.MouseDown(punto, MouseButton.Left, RawInputModifiers.Control);
        finestra.MouseUp(punto, MouseButton.Left, RawInputModifiers.Control);
        Scatti.Aspetta();
        Assert.Equal(pagina, app.PaginaAperta);
        Assert.Equal([1, 2, 3], Scelte(finestra));
        // senza tasti il link fa il suo lavoro
        finestra.MouseDown(punto, MouseButton.Left);
        finestra.MouseUp(punto, MouseButton.Left);
        Scatti.Aspetta();
        Assert.NotEqual(pagina, app.PaginaAperta);
        finestra.Close();
    }

    [AvaloniaFact]
    public void UnClicSubitoDopoUnCtrlClicSulNomeDelDiscoApreIlDisco()
    {
        var (finestra, app) = Prepara(playlist: true);
        var punto = Centro(finestra, LinkDelDisco(Righe(finestra)[4]));
        // senza pause in mezzo per il sistema è un doppio clic: sul nome del disco resta al link, non fa partire il brano
        // (prima il brano partiva, la riga si rifaceva fra pressione e rilascio e il link perdeva il clic)
        finestra.MouseMove(punto, RawInputModifiers.Control);
        finestra.MouseDown(punto, MouseButton.Left, RawInputModifiers.Control);
        finestra.MouseUp(punto, MouseButton.Left, RawInputModifiers.Control);
        finestra.MouseDown(punto, MouseButton.Left);
        finestra.MouseUp(punto, MouseButton.Left);
        Scatti.Aspetta();
        Assert.Equal(Pagina.Album("disco0"), app.PaginaAperta);
        Assert.Equal("Per te 0", app.Lettore.Corrente?.Title);
        finestra.Close();
    }

    [AvaloniaFact]
    public void ColDestroSuUnaRigaSceltaIlMenuValePerTutteSuUnaNonSceltaPerIlBranoSolo()
    {
        var (finestra, app) = Prepara(playlist: true);
        // in corso un brano fuori dalla playlist, da solo: i prossimi sono solo quelli messi in coda da qui
        app.Lettore.Suona(new Track { Key = "prova:solo", Title = "Da solo", Artists = [new ArtistRef("Artista")], DurationMs = 180_000 });
        Scatti.Aspetta();
        foreach (var i in new[] { 0, 1, 2 }) Clic(finestra, Righe(finestra)[i], RawInputModifiers.Control);
        var brani = Righe(finestra).Take(3).Select(r => Avalonia.Automation.AutomationProperties.GetName(r)).ToList();

        var menu = Destro(finestra, Righe(finestra)[1]);
        Assert.Equal(["Play 3 songs", "Play next", "Add to queue", "Add to playlist", "Like"], Voci(menu).Take(5));
        menu.Close();

        // una riga fuori dalla scelta: il menu del brano solo, con la radio
        var altro = Destro(finestra, Righe(finestra)[4]);
        Assert.Equal("Play", Voci(altro)[0]);
        Assert.Contains("Play radio", Voci(altro));
        altro.Close();

        // in coda vanno tutti e tre, nell'ordine della lista
        var prima = app.Lettore.Coda.Count;
        menu = Destro(finestra, Righe(finestra)[1]);
        Premi(menu.Items.OfType<MenuItem>().First(v => (string?)v.Header == "Add to queue"));
        Scatti.Aspetta();
        Assert.Equal(prima + 3, app.Lettore.Coda.Count);
        // dopo quello in corso, nell'ordine della lista
        Assert.Equal(brani, app.Lettore.Prossimi.Select(b => $"{b.Title}, {b.ArtistLine}"));
        menu.Close();
        finestra.Close();
    }

    [AvaloniaFact]
    public void AggiuntiInsiemeAUnaPlaylistEntranoSoloQuelliCheMancano()
    {
        var (finestra, app) = Scatti.Prepara("libreria", true);
        var lista = app.Scaffale.PlaylistLette.First(p => p.Mia);
        Track Brano(int n) => new() { Key = $"prova:s{n}", Title = $"Scelto {n}", Artists = [new ArtistRef("Artista")], DurationMs = 180_000 };
        // uno dei tre c'è già
        app.Scaffale.Aggiungi([Brano(1)], lista.Id);
        Scatti.Aspetta();
        var prima = app.Scaffale.PlaylistLette.First(p => p.Id == lista.Id).Voci.Count;
        var selezione = new SelezioneBrani { Elenco = [.. Enumerable.Range(0, 3).Select(i => new SelezioneBrani.Voce($"{i}", Brano(i)))] };
        foreach (var i in new[] { "0", "1", "2" }) selezione.Alterna(i);
        var menu = new ContextMenu();
        MenuBrani.Riempi(menu, app, selezione);
        var aggiungi = menu.Items.OfType<MenuItem>().First(v => (string?)v.Header == "Add to playlist");
        Premi(aggiungi.Items.OfType<MenuItem>().First(v => (string?)v.Header == lista.Titolo));
        Scatti.Aspetta();
        var dopo = app.Scaffale.PlaylistLette.First(p => p.Id == lista.Id);
        Assert.Equal(prima + 2, dopo.Voci.Count);
        Assert.Single(dopo.Voci, v => v.Brano.Key == "prova:s1");
        // adesso ci sono tutti: la playlist è segnata e non si sceglie
        MenuBrani.Riempi(menu, app, selezione);
        aggiungi = menu.Items.OfType<MenuItem>().First(v => (string?)v.Header == "Add to playlist");
        Assert.Contains(aggiungi.Items.OfType<MenuItem>(), v => (string?)v.Header == $"{lista.Titolo}  ✓" && !v.IsEnabled);
        finestra.Close();
    }

    [AvaloniaFact]
    public void PlayRadioApreLaPaginaEMetteDopoIlBranoLeCanzoniSimili()
    {
        var (finestra, app) = Prepara(playlist: false);
        var seme = app.PerTe[3];
        var simili = app.PerTe.Where(b => b.Key != seme.Key).Take(12).ToList();
        var chieste = 0;
        app.TrovaRadio = (s, quanti) => { chieste++; return Task.FromResult<IReadOnlyList<Track>>(simili); };
        // l'autoplay, che con un brano solo in coda cerca subito altri brani da sé: la radio deve prendere il suo posto
        app.Lettore.TrovaAltri = (s, evitare, recenti, quanti) => Task.FromResult<IReadOnlyList<Track>>(app.PerTe.Skip(20).Take(quanti).ToList());
        app.SuonaRadio(seme);
        Scatti.Aspetta();
        Assert.Equal(Pagina.Radio(seme), app.PaginaAperta);
        Assert.Equal(seme.Key, app.Lettore.Corrente?.Key);
        // dopo il brano: le simili, tutte, e nessuna di quelle che l'autoplay avrebbe aggiunto da sé
        Assert.Equal(simili.Select(b => b.Key), app.Lettore.Prossimi.Select(b => b.Key));
        Assert.Empty(app.Lettore.Automatici);
        // la pagina mostra il brano e le simili
        Assert.Equal(simili.Count + 1, Righe(finestra).Count);
        // la seconda volta la radio è già pronta: non si richiede
        app.SuonaRadio(seme);
        Scatti.Aspetta();
        Assert.Equal(1, chieste);
        finestra.Close();
    }

    [AvaloniaFact]
    public void IBraniMessiInCodaMentreLaRadioArrivaLeRestanoDavanti()
    {
        var (finestra, app) = Prepara(playlist: false);
        var seme = app.PerTe[3];
        var amano = app.PerTe[10];
        var simili = app.PerTe.Where(b => b.Key != seme.Key && b.Key != amano.Key).Take(5).ToList();
        // il catalogo ci mette un po': intanto si mette un brano in coda
        var risposta = new TaskCompletionSource<IReadOnlyList<Track>>();
        app.TrovaRadio = (s, quanti) => risposta.Task;
        app.SuonaRadio(seme);
        Scatti.Aspetta();
        Assert.Equal(seme.Key, app.Lettore.Corrente?.Key);
        app.Lettore.Accoda(amano);
        risposta.SetResult(simili);
        Scatti.Aspetta();
        Assert.Equal([amano.Key, .. simili.Select(b => b.Key)], app.Lettore.Prossimi.Select(b => b.Key));
        finestra.Close();
    }

    [Fact]
    public void LaDissolvenzaDalTrasparenteTieneIlColoreDArrivo()
    {
        var piano = new SolidColorBrush(Color.FromRgb(0x1C, 0x1C, 0x1B));
        foreach (var t in new[] { 0.25, 0.5, 0.75 })
        {
            var c = ((ISolidColorBrush)DissolvenzaColore.Mescola(t, Brushes.Transparent, piano)!).Color;
            Assert.Equal((0x1C, 0x1C, 0x1B), (c.R, c.G, c.B));
            Assert.Equal(Math.Round(t * 255), c.A);
        }
        // fra due colori pieni è la solita mescola
        var mezzo = ((ISolidColorBrush)DissolvenzaColore.Mescola(0.5, new SolidColorBrush(Colors.Black), new SolidColorBrush(Colors.White))!).Color;
        Assert.Equal((255, 128, 128, 128), ((int)mezzo.A, (int)mezzo.R, (int)mezzo.G, (int)mezzo.B));
    }

    [AvaloniaFact]
    public void LaRigaSottoIlPuntatoreSiAccendeSenzaLampoEConIlFondoIntero()
    {
        Movimento.Fermo = false;
        try
        {
            var (finestra, _) = Prepara(playlist: true);
            var riga = Righe(finestra)[1];
            Assert.Null(riga.Background is ISolidColorBrush { Color.A: > 0 } ? riga.Background : null);
            finestra.MouseMove(Centro(finestra, riga));
            var piano = Risorsa("Piano");
            var visti = new List<Color>();
            for (var i = 0; i < 30; i++)
            {
                Thread.Sleep(16);
                Avalonia.Threading.Dispatcher.UIThread.RunJobs();
                AvaloniaHeadlessPlatform.ForceRenderTimerTick();
                if (riga.Background is ISolidColorBrush b) visti.Add(Color.FromArgb((byte)Math.Round(b.Color.A * b.Opacity), b.Color.R, b.Color.G, b.Color.B));
            }
            // a metà del passaggio il fondo è lo stesso colore, solo più trasparente: mai più chiaro di dove arriva
            var inMezzo = visti.Where(c => c.A is > 8 and < 250).ToList();
            Assert.NotEmpty(inMezzo);
            Assert.All(inMezzo, c => Assert.True(Math.Abs(c.R - piano.R) <= 2 && Math.Abs(c.G - piano.G) <= 2 && Math.Abs(c.B - piano.B) <= 2, $"{c} invece di {piano}"));
            Assert.Equal(piano, visti[^1]);

            // e nessun contenitore fra la riga e la pagina che scorre la taglia
            var rettangolo = new Rect(riga.TranslatePoint(new Point(0, 0), finestra)!.Value, riga.Bounds.Size);
            foreach (var sopra in riga.GetVisualAncestors().OfType<Control>().TakeWhile(c => c is not ScrollViewer))
            {
                if (!sopra.ClipToBounds) continue;
                var suo = new Rect(sopra.TranslatePoint(new Point(0, 0), finestra)!.Value, sopra.Bounds.Size);
                Assert.True(suo.Contains(rettangolo), $"{sopra.GetType().Name} taglia la riga: {suo} non contiene {rettangolo}");
            }
            finestra.Close();
        }
        finally { Movimento.Fermo = true; }
    }
}
