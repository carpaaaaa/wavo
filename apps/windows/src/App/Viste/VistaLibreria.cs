// Traduzione di apps/mac/Sources/App/Viste/VistaLibreria.swift.
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Shapes;
using Avalonia.Layout;
using Avalonia.Media;
using App.Design;
using App.Stato;
using PlayerModels;
using static App.Design.Pezzi;
using static App.Design.Ui;

namespace App.Viste;

/// <summary>La libreria: le playlist, i brani col cuore, gli album salvati, gli artisti seguiti.</summary>
public sealed class VistaLibreria : PaginaCheScorre
{
    IReadOnlyList<Raccolta> playlist = [];
    IReadOnlyList<Track> brani = [];
    IReadOnlyList<Album> album = [];
    IReadOnlyList<Artist> artisti = [];
    bool letta;
    readonly SelezioneBrani selezione = new();

    Scaffale Scaffale => App.Scaffale;

    public VistaLibreria(AppModel app) : base(app)
    {
        this.Osserva(app.Scaffale, () => Lavori.Avvia(Leggi), nameof(Scaffale.Versione), nameof(Scaffale.Cuori));
        this.Osserva(app.Scaffale, Ricostruisci, nameof(Scaffale.SchedaAperta));
        selezione.EscDa(this);
        Lavori.Avvia(Leggi);
    }

    async Task Leggi()
    {
        await Scaffale.Prepara();
        var libreria = App.Servizi.Libreria;
        playlist = Scaffale.Ordina(await Prova(libreria.Playlist()));
        brani = await Prova(libreria.Preferiti());
        album = await Prova(libreria.AlbumSalvati());
        artisti = await Prova(libreria.ArtistiSeguiti());
        letta = true;
        Ricostruisci();
    }

    static async Task<IReadOnlyList<T>> Prova<T>(Task<IReadOnlyList<T>> compito)
    {
        try { return await compito; } catch (Exception) { return []; }
    }

    protected override Control Costruisci()
    {
        var titolo = Testo("Library", 30, Peso.Extra, stretto: -0.03);
        var segmenti = new Segmenti<Scaffale.Scheda>(
            [(Scaffale.Scheda.Playlist, "Playlists"), (Scaffale.Scheda.Brani, "Songs"), (Scaffale.Scheda.Album, "Albums"), (Scaffale.Scheda.Artisti, "Artists")],
            Scaffale.SchedaAperta, s => Scaffale.SchedaAperta = s)
        { Width = 372 };
        // il fondo dei segmenti è quello della pagina: un filo lo fa leggere come un comando
        segmenti.BorderThickness = new Thickness(1);
        segmenti.Colore(Border.BorderBrushProperty, "Filo");
        var destra = Fila(8);
        if (Scaffale.SchedaAperta == Scaffale.Scheda.Brani && brani.Count > 0)
        {
            destra.Children.Add(new Pillola("Shuffle", () => Scaffale.Suona(brani, casuale: true), quieta: true));
            destra.Children.Add(new Pillola("Play", () => Scaffale.Suona(brani)));
        }
        var comandi = FilaLarga(8, segmenti, new Panel().Allarga(), destra);
        comandi.Height = 34;
        comandi.Margin = new Thickness(0, 14, 0, 0);
        var scheda = Scaffale.SchedaAperta switch
        {
            Scaffale.Scheda.Playlist => SchedaPlaylist(),
            Scaffale.Scheda.Brani => SchedaBrani(),
            Scaffale.Scheda.Album => SchedaAlbum(),
            _ => SchedaArtisti(),
        };
        scheda.Margin = new Thickness(0, 22, 0, 0);
        scheda.Opacity = letta ? 1 : 0;
        return Pila(0, titolo, comandi, scheda);
    }

    Control SchedaPlaylist()
    {
        var griglia = new GrigliaSchede();
        griglia.Children.Add(NuovaPlaylist());
        foreach (var lista in playlist)
            griglia.Children.Add(new SchedaRaccolta(App, lista.Figura, lista.Titolo, () => App.Vai(Pagina.Playlist(lista.Id)), lista.Sottotitolo,
                                                    suona: lista.Voci.Count == 0 ? null : () => Scaffale.Suona(lista.Voci.Select(v => v.Brano).ToList()),
                                                    // le mie si possono fissare in cima, fino a tre
                                                    fissa: lista.Mia ? () => Scaffale.Fissa(lista, !lista.Fissata) : null,
                                                    fissata: lista.Fissata, puoFissare: Scaffale.PuoFissare(lista)));
        return griglia;
    }

    Control SchedaBrani()
    {
        selezione.Elenco = brani.Select(b => new SelezioneBrani.Voce(b.Key, b)).ToList();
        return brani.Count == 0 ? Vuota("Songs you like show up here") : RigaBrano.Colonna(brani.Select(b => (Control)new RigaBrano(App, b, brani, selezione: selezione)));
    }

    Control SchedaAlbum()
    {
        if (album.Count == 0) return Vuota("Albums you add to your library show up here");
        var griglia = new GrigliaSchede();
        foreach (var disco in album)
            griglia.Children.Add(new SchedaRaccolta(App, disco.Artwork, disco.Title, () => App.Vai(Pagina.Album(disco.Id)), disco.ArtistLine,
                                                    suona: () => Scaffale.SuonaAlbum(disco.Id)));
        return griglia;
    }

    Control SchedaArtisti()
    {
        if (artisti.Count == 0) return Vuota("Artists you follow show up here");
        var griglia = new GrigliaSchede { Minimo = Griglia.Tondi, Spazio = Griglia.SpazioTondi, SpazioRighe = 22 };
        foreach (var artista in artisti)
            griglia.Children.Add(new SchedaRaccolta(App, artista.Image, artista.Name, () => App.Vai(Pagina.Artista(artista.Id)), tonda: true));
        return griglia;
    }

    static Control Vuota(string testo)
    {
        var t = Testo(testo, 13, Peso.Medio, "Inchiostro2");
        t.HorizontalAlignment = HorizontalAlignment.Center;
        t.Margin = new Thickness(0, 150, 0, 0);
        return t;
    }

    /// <summary>La prima tessera delle playlist: un posto vuoto, tratteggiato, che ne apre una nuova.</summary>
    Control NuovaPlaylist()
    {
        var bordo = new Rectangle { RadiusX = Tema.RaggioCopertina, RadiusY = Tema.RaggioCopertina, StrokeThickness = 1, StrokeDashArray = [5, 5], Opacity = 0.7 }
            .Colore(Shape.StrokeProperty, "Inchiostro3").Morbido();
        var piano = new Border { CornerRadius = new CornerRadius(Tema.RaggioCopertina), Opacity = 0 }.Fondo("Piano").Morbido();
        var piu = new Icona { Nome = "plus", Misura = 15 }.Colore(Icona.ColoreProperty, "Inchiostro2").ColoreIconaMorbido();
        var figura = new Quadrato(new Panel { Children = { piano, bordo, piu } });
        var b = Premi(Pila(8, figura, Testo("New playlist", 13, Peso.Semi)), () => App.Foglio = Foglio.NuovaPlaylist, "New playlist");
        b.HorizontalContentAlignment = HorizontalAlignment.Stretch;
        b.VerticalAlignment = VerticalAlignment.Top;
        b.PointerEntered += (_, _) => { piano.Opacity = 1; bordo.Opacity = 0; piu.Colore(Icona.ColoreProperty, "Inchiostro"); };
        b.PointerExited += (_, _) => { piano.Opacity = 0; bordo.Opacity = 0.7; piu.Colore(Icona.ColoreProperty, "Inchiostro2"); };
        return b;
    }
}
