// Traduzione di apps/mac/Sources/App/Viste/VistaArtista.swift e VistaGenere.swift.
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

/// <summary>Le liste che le pagine di artista e genere hanno in comune: brani numerati, griglie di dischi e di artisti.</summary>
static class ElenchiCatalogo
{
    public static Control Brani(AppModel app, string titolo, IReadOnlyList<Track> brani, int primi, bool tutti, Action alterna, SelezioneBrani? selezione = null)
    {
        var testa = TitoloConAzione(titolo, brani.Count > primi ? (tutti ? "Show less" : "Show all") : null, alterna);
        var inVista = (tutti ? brani : brani.Take(primi)).ToList();
        // le righe si conoscono per posto: una classifica può avere lo stesso brano due volte
        if (selezione is not null) selezione.Elenco = inVista.Select((b, i) => new SelezioneBrani.Voce($"{i}", b)).ToList();
        var righe = RigaBrano.Colonna(inVista.Select((b, i) => (Control)new RigaBrano(app, b, brani, i + 1, selezione: selezione, idRiga: $"{i}")));
        return Pila(8, testa, righe);
    }

    public static GrigliaSchede Artisti(AppModel app, IReadOnlyList<Artist> artisti, int? righe = 1)
    {
        var griglia = new GrigliaSchede { Minimo = Griglia.Tondi, Spazio = Griglia.SpazioTondi, Righe = righe };
        foreach (var a in artisti) griglia.Children.Add(new SchedaRaccolta(app, a.Image, a.Name, () => app.Vai(Pagina.Artista(a.Id)), tonda: true));
        return griglia;
    }

    public static Control Comandi(AppModel app, IReadOnlyList<Track> brani)
    {
        var suonaDaQui = brani.Any(b => b.Key == app.Lettore.Corrente?.Key);
        var ascolta = PulsanteAscolta(suonaDaQui && app.Lettore.Suonando, () => { if (suonaDaQui) app.Lettore.Alterna(); else app.Scaffale.Suona(brani); });
        ascolta.Margin = new Thickness(0, 0, 8, 0);
        var fila = Fila(4, ascolta, new PulsanteIcona("shuffle", "Shuffle", () => app.Scaffale.Suona(brani, casuale: true), 15, 36));
        foreach (var c in fila.Children) c.VerticalAlignment = VerticalAlignment.Center;
        fila.IsEnabled = brani.Count > 0;
        return fila;
    }
}

/// <summary>La pagina di un artista: la foto e il nome, i brani più ascoltati, i dischi, chi gli somiglia.</summary>
public sealed class VistaArtista : PaginaCheScorre
{
    readonly string id;
    PaginaArtista? pagina;
    string? mancante;
    bool seguito, tuttiIBrani, tuttiIDischi;
    readonly SelezioneBrani selezione = new();

    public VistaArtista(AppModel app, string id) : base(app)
    {
        this.id = id;
        this.Osserva(app.Lettore, Ricostruisci, nameof(Lettore.Corrente), nameof(Lettore.Suonando));
        selezione.EscDa(this);
        Lavori.Avvia(Leggi);
    }

    protected override Thickness Margini => new(Tema.Margine, 14, Tema.Margine, Tema.SottoLettore);

    async Task Leggi()
    {
        await App.Scaffale.Prepara();
        try
        {
            pagina = await App.Servizi.Catalogo.Artista(id);
            seguito = (await App.Servizi.Libreria.ArtistiSeguiti()).Any(a => a.Id == id);
        }
        catch (Avviso a) { mancante = a.Testo; }
        catch (Exception) { mancante = "Can't open this page"; }
        Ricostruisci();
    }

    protected override Control Costruisci()
    {
        if (mancante is not null) return RigaSola(mancante).Misura(altezza: Math.Max(300, Bounds.Height - 120));
        if (pagina is not { } p) return new Panel();
        var segui = Premi(Gettone(seguito ? "Following" : "Follow", seguito ? "checkmark" : "plus"), () => Segui(p.Artista));
        segui.HorizontalAlignment = HorizontalAlignment.Left;
        segui.Margin = new Thickness(0, 14, 0, 0);
        var testa = Intestazione("Artist", p.Artista.Name, new Copertina(App.Rete, p.Artista.Image?.Ridotta(500), 0, tonda: true), segui);
        var comandi = ElenchiCatalogo.Comandi(App, p.Brani);
        comandi.Margin = new Thickness(0, 22, 0, 0);
        var sezioni = Pila(26);
        sezioni.Margin = new Thickness(0, 24, 0, 0);
        if (p.Brani.Count > 0) sezioni.Children.Add(ElenchiCatalogo.Brani(App, "Popular", p.Brani, 5, tuttiIBrani, () => { tuttiIBrani = !tuttiIBrani; Ricostruisci(); }, selezione));
        if (p.Album.Count > 0) sezioni.Children.Add(Dischi(p.Album));
        if (p.Simili.Count > 0) sezioni.Children.Add(Pila(14, TitoloSezione("Similar"), ElenchiCatalogo.Artisti(App, p.Simili)));
        return Pila(0, testa, comandi, sezioni);
    }

    Control Dischi(IReadOnlyList<Album> album)
    {
        // due file, poi il resto a richiesta
        var quanti = Griglia.Colonne(Largo, Griglia.Schede, Griglia.SpazioSchede) * 2;
        var testa = TitoloConAzione("Albums", album.Count > quanti ? (tuttiIDischi ? "Show less" : "Show all") : null, () => { tuttiIDischi = !tuttiIDischi; Ricostruisci(); });
        var griglia = new GrigliaSchede { Righe = tuttiIDischi ? null : 2 };
        foreach (var disco in album)
            // l'artista è quello della pagina: sotto il titolo dice di più l'anno
            griglia.Children.Add(new SchedaRaccolta(App, disco.Artwork, disco.Title, () => App.Vai(Pagina.Album(disco.Id)), disco.Year?.ToString() ?? "",
                                                    suona: () => App.Scaffale.SuonaAlbum(disco.Id)));
        return Pila(14, testa, griglia);
    }

    void Segui(Artist artista)
    {
        seguito = !seguito;
        var ora = seguito;
        Ricostruisci();
        Lavori.Avvia(async () =>
        {
            await App.Servizi.Libreria.ImpostaSeguito(ora, artista);
            await App.Scaffale.Cambiata();
        });
    }
}

/// <summary>La pagina di un genere: i brani, i dischi e gli artisti più ascoltati adesso in quel genere.</summary>
public sealed class VistaGenere : PaginaCheScorre
{
    readonly Genre genere;
    Charts? letto;
    string? mancante;
    bool tuttiIBrani;
    readonly SelezioneBrani selezione = new();

    public VistaGenere(AppModel app, Genre genere) : base(app)
    {
        this.genere = genere;
        this.Osserva(app.Lettore, Ricostruisci, nameof(Lettore.Corrente), nameof(Lettore.Suonando));
        selezione.EscDa(this);
        Lavori.Avvia(Leggi);
    }

    protected override Thickness Margini => new(Tema.Margine, 14, Tema.Margine, Tema.SottoLettore);

    async Task Leggi()
    {
        try { letto = await App.Servizi.Scoperta.GenreCharts(genere.Id, 50) ?? throw new Avviso("Can't open this genre right now"); }
        catch (Exception) { mancante = "Can't open this genre right now"; }
        Ricostruisci();
    }

    protected override Control Costruisci()
    {
        var pila = Pila(0, Intestazione());
        if (letto is { } l)
        {
            var comandi = ElenchiCatalogo.Comandi(App, l.Tracks);
            comandi.Margin = new Thickness(0, 20, 0, 0);
            var sezioni = Pila(26);
            sezioni.Margin = new Thickness(0, 24, 0, 0);
            if (l.Tracks.Count > 0) sezioni.Children.Add(ElenchiCatalogo.Brani(App, "Top songs", l.Tracks, 10, tuttiIBrani, () => { tuttiIBrani = !tuttiIBrani; Ricostruisci(); }, selezione));
            if (l.Albums.Count > 0)
            {
                var griglia = new GrigliaSchede { Righe = 2 };
                foreach (var disco in l.Albums)
                    griglia.Children.Add(new SchedaRaccolta(App, disco.Artwork, disco.Title, () => App.Vai(Pagina.Album(disco.Id)), disco.ArtistLine,
                                                            suona: () => App.Scaffale.SuonaAlbum(disco.Id)));
                sezioni.Children.Add(Pila(14, TitoloSezione("Top albums"), griglia));
            }
            if (l.Artists.Count > 0) sezioni.Children.Add(Pila(14, TitoloSezione("Top artists"), ElenchiCatalogo.Artisti(App, l.Artists)));
            pila.Children.Add(comandi);
            pila.Children.Add(sezioni);
        }
        else if (mancante is not null) pila.Children.Add(RigaSola(mancante).Margine(0, 60, 0, 0));
        else pila.Children.Add(new Rotella("Inchiostro3") { HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 60, 0, 0) });
        return pila;
    }

    /// <summary>Un riquadro pieno col nome al centro, come la tessera da cui si arriva.</summary>
    Control Intestazione()
    {
        var t = Testo(genere.Name, 34, Peso.Extra, stretto: -0.03, righe: 2);
        t.Foreground = Brushes.White;
        t.TextAlignment = TextAlignment.Center;
        t.HorizontalAlignment = HorizontalAlignment.Center;
        t.VerticalAlignment = VerticalAlignment.Center;
        return new Border
        {
            MinHeight = 140, Padding = new Thickness(24, 0), CornerRadius = new CornerRadius(22), Child = t,
            Background = new SolidColorBrush(Tema.Colore(ColoreGenere.Colore(genere))),
        };
    }
}
