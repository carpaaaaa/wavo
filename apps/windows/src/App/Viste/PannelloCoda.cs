// Traduzione di apps/mac/Sources/App/Viste/PannelloCoda.swift e PannelloVersioni.swift (il trascinamento arriva dopo).
using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using App.Design;
using App.Stato;
using PlayerModels;
using static App.Design.Pezzi;
using static App.Design.Ui;

namespace App.Viste;

/// <summary>
/// Una riga della coda. La copertina ha raggio 6: sta a 4 dal bordo di una riga di raggio 10, che a sua volta sta a 12
/// dal bordo della lastra di raggio 22.
/// </summary>
sealed class RigaCoda : Border
{
    public RigaCoda(AppModel app, Track brano, Action? premi = null, Action? togli = null, Control? coda = null, Uri? figura = null, string? sotto = null,
                    double alto = 44)
    {
        Padding = new Thickness(4);
        Height = alto;
        CornerRadius = new CornerRadius(10);
        Background = Brushes.Transparent;
        this.FondoMorbido();
        var righe = DueRighe(brano.Title, sotto ?? brano.ArtistLine);
        righe.VerticalAlignment = VerticalAlignment.Center;
        PulsanteIcona? croce = null;
        if (togli is not null)
        {
            // l'area da premere sporge un poco: la crocetta finisce sulla stessa linea di «Clear»
            croce = new PulsanteIcona("xmark", "Remove from queue", togli, 10, 26) { Margin = new Thickness(0, 0, -8, 0), IsVisible = false, VerticalAlignment = VerticalAlignment.Center };
        }
        if (coda is not null) coda.VerticalAlignment = VerticalAlignment.Center;
        // in coda il brano c'è già: qui solo «Add to playlist», col suo posto fisso
        var playlist = new PulsantePlaylist(app, brano, misura: 12, lato: 26) { Visibile = false, VerticalAlignment = VerticalAlignment.Center };
        Child = FilaLarga(10, new Copertina(app.Rete, (figura ?? brano.Artwork)?.Ridotta(250), 6, nota: true, pixel: 120) { Width = 36, Height = 36 }, righe.Allarga(), playlist, croce, coda);
        var piano = premi is not null;
        var sopra = false;
        void Accendi()
        {
            // col selettore aperto la riga resta com'è sotto il puntatore: il tasto da cui parte non si sposta
            var acceso = sopra || playlist.Aperto;
            if (acceso && piano) { this.Fondo("Piano"); Opacity = 1; } else if (!acceso) Background = Brushes.Transparent;
            if (croce is not null) croce.IsVisible = acceso;
            playlist.Visibile = acceso;
        }
        PointerEntered += (_, _) => { sopra = true; Accendi(); };
        PointerExited += (_, _) => { sopra = false; Accendi(); };
        playlist.ApertoCambiato += _ => Accendi();
        if (premi is not null) { Cursor = new Avalonia.Input.Cursor(Avalonia.Input.StandardCursorType.Hand); PointerReleased += (_, _) => premi(); }
        Avalonia.Automation.AutomationProperties.SetName(this, $"{brano.Title}, {brano.ArtistLine}");
    }
}

/// <summary>La coda: il brano in ascolto e quelli che vengono dopo. Si apre dalla barra del lettore, sopra i contenuti.</summary>
public sealed class PannelloCoda : Decorator
{
    const double AltoRiga = 44;
    const double Spazio = 2;
    /// <summary>Il titolo «Autoplay» sopra il primo brano arrivato da solo, con il suo respiro.</summary>
    const double AltoTitoloAutomatici = 30;
    /// <summary>Quante righe si vedono prima di scorrere: mezza in più dice che sotto ce ne sono altre.</summary>
    const double RigheInVista = 6.5;

    readonly AppModel app;

    public PannelloCoda(AppModel app)
    {
        this.app = app;
        Disegna();
        this.Osserva(app.Lettore, Disegna, nameof(Lettore.Corrente), nameof(Lettore.Coda), nameof(Lettore.Continua), nameof(Lettore.Suonando));
        Lavori.Avvia(app.Scaffale.Prepara);
    }

    static Control Titolo(string testo)
    {
        var t = Testo(testo, 14, Peso.Grassetto);
        t.Margin = new Thickness(4, 0, 4, 6);
        return t;
    }

    void Disegna()
    {
        var lettore = app.Lettore;
        var pila = Pila(0);
        if (lettore.Corrente is { } corrente)
        {
            pila.Children.Add(Titolo("Now playing"));
            pila.Children.Add(new RigaCoda(app, corrente, coda: new Barre(lettore.Suonando, "AccentoTesto")));
            // la riproduzione automatica: finita la coda ne arrivano di nuove, mai una già sentita. In una jam non c'è:
            // la stanza continua sempre da sola (la guida chi ospita)
            Control? autoplay = null;
            if (lettore.Stanza is null)
            {
                autoplay = AzioneScritta(lettore.Continua ? "Autoplay on" : "Autoplay off", () => lettore.Continua = !lettore.Continua);
                autoplay.Margin = new Thickness(0, 0, lettore.Prossimi.Count == 0 ? 4 : 10, 0);
            }
            Control? svuota = null;
            if (lettore.Prossimi.Count > 0) { svuota = AzioneScritta("Clear", lettore.SvuotaProssimi); svuota.Margin = new Thickness(0, 0, 4, 0); }
            var testa = FilaLarga(8, Titolo("Up next").Allarga(), autoplay, svuota);
            foreach (var c in testa.Children) c.VerticalAlignment = VerticalAlignment.Top;
            testa.Margin = new Thickness(0, 12, 0, 0);
            pila.Children.Add(testa);
            pila.Children.Add(Prossimi(lettore));
        }
        else
        {
            var a = Testo("The queue is empty", 13, Peso.Semi);
            var b = Testo("Play a song and you'll find what's next here", 12, Peso.Medio, "Inchiostro2");
            a.HorizontalAlignment = b.HorizontalAlignment = HorizontalAlignment.Center;
            pila.Children.Add(Pila(2, a, b).Margine(0, 26, 0, 26));
        }
        pila.Margin = new Thickness(12);
        pila.Width = 340 - 24;
        // un decoratore e non un controllo con modello: quello ritaglierebbe l'ombra della lastra
        Child = new Lastra(pila, 22, galleggia: true);
    }

    Control Prossimi(Lettore lettore)
    {
        var righe = ConNome(lettore.Prossimi);
        if (righe.Count == 0)
        {
            var t = Testo("Nothing after this song", 12, Peso.Medio, "Inchiostro2");
            t.Margin = new Thickness(4, 2, 4, 6);
            return t;
        }
        // dove cominciano i brani arrivati da soli: lì sta il titolo «Autoplay»
        var primoAutomatico = righe.FindIndex(r => lettore.Automatici.Contains(r.Brano.Key));
        var alto = righe.Count * (AltoRiga + Spazio) - Spazio + (primoAutomatico < 0 ? 0 : AltoTitoloAutomatici);
        var inVista = RigheInVista * (AltoRiga + Spazio);
        var colonna = Pila(Spazio);
        for (var posto = 0; posto < righe.Count; posto++)
        {
            var (_, brano) = righe[posto];
            if (posto == primoAutomatico)
            {
                var t = Testo("Autoplay", 12, Peso.Semi, "Inchiostro2");
                t.VerticalAlignment = VerticalAlignment.Bottom;
                colonna.Children.Add(new Panel { Height = AltoTitoloAutomatici - Spazio, Margin = new Thickness(4, 0, 4, 2), Children = { t } });
            }
            var qui = posto;
            colonna.Children.Add(new RigaCoda(app, brano, () => lettore.Salta(brano), () => lettore.TogliDaiProssimi(qui)));
        }
        var scorre = new ScrollViewer { Content = colonna, Height = Math.Min(alto, inVista), VerticalScrollBarVisibility = Avalonia.Controls.Primitives.ScrollBarVisibility.Hidden };
        // quando la lista continua sotto, l'ultima riga sfuma invece di essere tagliata di netto
        if (alto > inVista)
            scorre.OpacityMask = new LinearGradientBrush
            {
                StartPoint = new RelativePoint(0, 0, RelativeUnit.Relative), EndPoint = new RelativePoint(0, 1, RelativeUnit.Relative),
                GradientStops = { new GradientStop(Colors.Black, 0), new GradientStop(Colors.Black, 0.88), new GradientStop(Colors.Transparent, 1) },
            };
        return scorre;
    }

    /// <summary>Lo stesso brano può stare in coda più volte: a ogni riga un nome suo, che la segue quando cambia posto.</summary>
    public static List<(string Nome, Track Brano)> ConNome(IReadOnlyList<Track> brani)
    {
        var visti = new Dictionary<string, int>();
        return brani.Select(b =>
        {
            var volta = visti.GetValueOrDefault(b.Key);
            visti[b.Key] = volta + 1;
            return ($"{b.Key}#{volta}", b);
        }).ToList();
    }
}

/// <summary>
/// Le altre versioni del brano che suona solo come anteprima: quelle che ha il sito, anche caricate da altri. Si sceglie
/// quella giusta e suona intera; la scelta si ricorda per quel brano. Si può sempre riaprire e cambiarla: quella che
/// suona adesso ha la spunta.
/// </summary>
public sealed class PannelloVersioni : Decorator
{
    const double AltoRiga = 48;
    const double RigheInVista = 5.5;

    readonly AppModel app;
    /// <summary>Nullo mentre si cerca.</summary>
    IReadOnlyList<VersioneWeb>? versioni;
    bool nonRiuscita;
    /// <summary>La versione appena scelta, finché parte.</summary>
    string? inCorso;
    /// <summary>Il brano di cui si sono cercate le versioni, e la versione che aveva la spunta all'ultimo disegno.</summary>
    string? branoCercato, segnata;
    int giro;

    public PannelloVersioni(AppModel app)
    {
        this.app = app;
        branoCercato = app.Lettore.Corrente?.Key;
        segnata = app.Lettore.VideoCorrente;
        Disegna();
        Lavori.Avvia(Cerca);
        this.Osserva(app.Lettore, Controlla, nameof(Lettore.PuoCercareVersioni), nameof(Lettore.VideoCorrente), nameof(Lettore.Suonando),
                     nameof(Lettore.InCaricamento), nameof(Lettore.SoloAnteprima), nameof(Lettore.Corrente));
    }

    void Controlla()
    {
        var lettore = app.Lettore;
        // il brano suona intero da solo: il pannello ha fatto il suo
        if (!lettore.PuoCercareVersioni) { app.Pannello = null; return; }
        // un altro brano: le versioni di prima non valgono più
        if (lettore.Corrente?.Key != branoCercato)
        {
            branoCercato = lettore.Corrente?.Key;
            versioni = null; nonRiuscita = false; inCorso = null;
            Disegna();
            Lavori.Avvia(Cerca);
            return;
        }
        // la versione appena scelta suona, intera: anche così ha fatto il suo (e si riapre quando si vuole)
        if (inCorso is not null && lettore.VideoCorrente == inCorso && lettore.Suonando && !lettore.InCaricamento && !lettore.SoloAnteprima)
        {
            app.Pannello = null;
            return;
        }
        if (lettore.VideoCorrente != segnata) Disegna();
    }

    async Task Cerca()
    {
        var questo = ++giro;
        var trovate = await app.Lettore.CercaVersioni();
        if (questo != giro) return;
        if (trovate is null) nonRiuscita = true; else versioni = trovate;
        Disegna();
    }

    void Scegli(VersioneWeb versione)
    {
        // è già quella che suona: niente da rifare
        if (versione.Id == app.Lettore.VideoCorrente && !app.Lettore.SoloAnteprima) { app.Pannello = null; return; }
        inCorso = versione.Id;
        app.Lettore.SuonaVersione(versione);
        Disegna();
    }

    void Disegna()
    {
        var titolo = Testo("Other versions", 14, Peso.Grassetto);
        titolo.Margin = new Thickness(4, 0, 4, 6);
        var pila = Pila(0, titolo);
        segnata = app.Lettore.VideoCorrente;
        if (nonRiuscita) pila.Children.Add(Nota("Can't look for versions right now"));
        else if (versioni is null) pila.Children.Add(new Rotella("Inchiostro3", 18) { HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 26) });
        else if (versioni.Count == 0) pila.Children.Add(Nota("No other versions found"));
        else
        {
            var colonna = Pila(0);
            foreach (var v in versioni)
            {
                var durata = v.DurationMs is int ms ? $"{v.ArtistLine}, {ms / 1000 / 60}:{ms / 1000 % 60:00}" : v.ArtistLine;
                var brano = new Track { Key = v.VideoId, Title = v.Title, Artists = [new ArtistRef(v.ArtistLine)] };
                var scelta = v;
                Control? segno = inCorso == v.Id ? new Rotella("Inchiostro2", 14)
                    : inCorso is null && segnata == v.Id ? new Icona { Nome = "checkmark", Misura = 12, Peso = PesoIcona.Semi }.Colore(Icona.ColoreProperty, "AccentoTesto")
                    : null;
                colonna.Children.Add(new RigaCoda(app, brano, () => Scegli(scelta), figura: v.Artwork, sotto: durata, coda: segno, alto: AltoRiga));
            }
            pila.Children.Add(new ScrollViewer
            {
                Content = colonna, Height = Math.Min(versioni.Count * AltoRiga, RigheInVista * AltoRiga),
                VerticalScrollBarVisibility = Avalonia.Controls.Primitives.ScrollBarVisibility.Hidden,
            });
            // chi le ha caricate non è per forza chi ha fatto il brano: lo si dice dove si sceglie
            if (versioni.Any(v => !v.IsOfficial))
            {
                var t = Testo("Uploads by other people can differ from the original", 12, Peso.Medio, "Inchiostro2", righe: 3);
                t.Margin = new Thickness(4, 8, 4, 0);
                pila.Children.Add(t);
            }
        }
        pila.Margin = new Thickness(12);
        pila.Width = 340 - 24;
        // un decoratore e non un controllo con modello: quello ritaglierebbe l'ombra della lastra
        Child = new Lastra(pila, 22, galleggia: true);
    }

    static Control Nota(string testo)
    {
        var t = Testo(testo, 13, Peso.Medio, "Inchiostro2");
        t.HorizontalAlignment = HorizontalAlignment.Center;
        t.Margin = new Thickness(0, 24);
        return t;
    }
}
