// Traduzione di apps/mac/Sources/App/Viste/VistaCerca.swift.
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
/// La ricerca: segue quello che si scrive nel campo in alto. Brani, album, artisti, playlist pubbliche e persone,
/// ognuno solo se c'è.
/// </summary>
public sealed class VistaCerca : PaginaCheScorre
{
    // Si parte dall'ultima ricerca fatta: tornando indietro da un album i risultati sono già lì.
    RisultatiRicerca? risultati;
    /// <summary>Il testo a cui appartengono i risultati in pagina.</summary>
    string cercato;
    bool inCorso;
    bool tuttiIBrani;
    CancellationTokenSource? ricerca;
    readonly SelezioneBrani selezione = new();

    string TestoCercato => App.Ricerca.Trim();

    public VistaCerca(AppModel app) : base(app)
    {
        risultati = app.Scaffale.UltimaRicerca?.Risultati;
        cercato = app.Scaffale.UltimaRicerca?.Testo ?? "";
        this.Osserva(app, () => Cerca(TestoCercato), nameof(AppModel.Ricerca));
        Lavori.Avvia(app.Scaffale.Prepara);
        selezione.EscDa(this);
        Cerca(TestoCercato);
    }

    protected override Thickness Margini => new(Tema.Margine, 8, Tema.Margine, Tema.SottoLettore);

    protected override Control Costruisci()
    {
        // mentre arriva la ricerca nuova, quella di prima resta lì, attenuata
        Opacity = inCorso && risultati is not null ? 0.45 : 1;
        if (TestoCercato.Length == 0) return Centrata(RigaSola("Search for a song, an album, an artist or a playlist. Use @ to find friends"));
        if (risultati is null) return InArrivoRighe();
        if (risultati.Vuoti) return Centrata(RigaSola($"No results for “{cercato}”"));
        var pila = Pila(26);
        if (risultati.Brani.Count > 0) pila.Children.Add(Brani(risultati.Brani));
        if (risultati.Album.Count > 0) pila.Children.Add(Dischi(risultati.Album));
        if (risultati.Artisti.Count > 0) pila.Children.Add(Artisti(risultati.Artisti));
        if (risultati.Playlist.Count > 0) pila.Children.Add(Playlist(risultati.Playlist));
        if (risultati.Persone.Count > 0) pila.Children.Add(Persone(risultati.Persone));
        return pila;
    }

    /// <summary>Una riga sola al centro della parte che si vede: la pagina non scorre.</summary>
    Control Centrata(Control riga)
    {
        riga.Height = Math.Max(200, Bounds.Height - Margini.Top - Margini.Bottom + Tema.LettoreAltezza);
        return riga;
    }

    /// <summary>Aspetta che si smetta di scrivere, poi cerca. Se nel frattempo il testo cambia, questa ricerca si ferma da sola.</summary>
    void Cerca(string testo)
    {
        ricerca?.Cancel();
        if (testo.Length == 0) { risultati = null; inCorso = false; Ricostruisci(); return; }
        // gli stessi risultati di prima: niente da chiedere di nuovo
        if (testo == cercato && risultati is not null) { inCorso = false; Ricostruisci(); return; }
        inCorso = true;
        Ricostruisci();
        var annulla = (ricerca = new CancellationTokenSource()).Token;
        Lavori.Avvia(async () =>
        {
            await Task.Delay(260, annulla);
            // la musica dal catalogo e le playlist pubbliche dalla libreria, insieme
            var liste = testo.StartsWith('@') ? Task.FromResult<IReadOnlyList<Raccolta>>([]) : App.Servizi.Libreria.CercaPlaylist(testo);
            RisultatiRicerca trovati;
            try { trovati = await App.Servizi.Catalogo.Cerca(testo, annulla); }
            catch (OperationCanceledException) { throw; }
            catch (Exception) { trovati = new RisultatiRicerca(); }
            try { trovati = trovati with { Playlist = await liste }; } catch (Exception) { }
            annulla.ThrowIfCancellationRequested();
            if (testo != cercato) tuttiIBrani = false;
            risultati = trovati;
            cercato = testo;
            inCorso = false;
            App.Scaffale.UltimaRicerca = (testo, trovati);
            Ricostruisci();
        });
    }

    Control Brani(IReadOnlyList<Track> brani)
    {
        var titolo = TitoloConAzione("Songs", brani.Count > 6 ? (tuttiIBrani ? "Show less" : "Show all") : null, () => { tuttiIBrani = !tuttiIBrani; Ricostruisci(); });
        // senza coda: dopo il brano scelto parte la sua radio (canzoni simili), non il resto dei risultati
        var inVista = (tuttiIBrani ? brani : brani.Take(6)).ToList();
        selezione.Elenco = inVista.Select(b => new SelezioneBrani.Voce(b.Key, b)).ToList();
        var righe = RigaBrano.Colonna(inVista.Select(b => (Control)new RigaBrano(App, b, selezione: selezione)));
        return Pila(8, titolo, righe);
    }

    Control Dischi(IReadOnlyList<Album> album)
    {
        var griglia = new GrigliaSchede { Righe = 1 };
        foreach (var disco in album)
            griglia.Children.Add(new SchedaRaccolta(App, disco.Artwork, disco.Title, () => App.Vai(Pagina.Album(disco.Id)), disco.ArtistLine,
                                                    suona: () => App.Scaffale.SuonaAlbum(disco.Id)));
        return Pila(14, TitoloSezione("Albums"), griglia);
    }

    Control Artisti(IReadOnlyList<Artist> artisti)
    {
        var griglia = new GrigliaSchede { Minimo = Griglia.Tondi, Spazio = Griglia.SpazioTondi, Righe = 1 };
        foreach (var artista in artisti)
            griglia.Children.Add(new SchedaRaccolta(App, artista.Image, artista.Name, () => App.Vai(Pagina.Artista(artista.Id)), tonda: true));
        return Pila(14, TitoloSezione("Artists"), griglia);
    }

    /// <summary>Le playlist pubbliche, anche degli altri: copertina, nome e chi l'ha fatta, come le schede degli album.</summary>
    Control Playlist(IReadOnlyList<Raccolta> liste)
    {
        var griglia = new GrigliaSchede { Righe = 1 };
        foreach (var lista in liste)
            griglia.Children.Add(new SchedaRaccolta(App, lista.Copertina, lista.Titolo, () => App.Vai(Pagina.Playlist(lista.Id)), lista.Sottotitolo,
                                                    suona: () => App.Scaffale.SuonaPlaylist(lista.Id)));
        return Pila(14, TitoloSezione("Playlists"), griglia);
    }

    Control Persone(IReadOnlyList<Persona> persone)
    {
        var griglia = new GrigliaSchede { Colonne = 3, Spazio = 8, SpazioRighe = 8 };
        foreach (var persona in persone) griglia.Children.Add(TesseraPersona(persona));
        return Pila(14, TitoloSezione("People"), griglia);
    }

    /// <summary>Una persona fra i risultati: foto, nome, handle e a che punto è l'amicizia. Tonda come la foto che contiene.</summary>
    Control TesseraPersona(Persona persona)
    {
        (string Testo, bool Pieno)? stato = persona.Amicizia switch
        {
            StatoAmicizia.Nessuno => ("Add friend", true),
            StatoAmicizia.RichiestaInviata => ("Request sent", false),
            StatoAmicizia.RichiestaRicevuta => ("Respond", true),
            StatoAmicizia.Amico => ("Friends", false),
            _ => null,
        };
        var righe = DueRighe(persona.Nome, "@" + persona.Handle);
        righe.VerticalAlignment = VerticalAlignment.Center;
        Control? gettone = null;
        if (stato is { } s)
        {
            var t = Testo(s.Testo, 11, Peso.Grassetto, s.Pieno ? "SopraAccento" : "Inchiostro2");
            t.VerticalAlignment = VerticalAlignment.Center;
            // a 15 dal bordo, come sopra e sotto: resta concentrica alla tessera
            gettone = new Border { Height = 26, Padding = new Thickness(11, 0), CornerRadius = new CornerRadius(13), Child = t, Margin = new Thickness(0, 0, 10, 0),
                                   VerticalAlignment = VerticalAlignment.Center }.Fondo(s.Pieno ? "Accento" : "Fondo");
        }
        var fila = FilaLarga(11, new Avatar(App.Rete, persona.Foto, persona.Nome, 46, persona.Colore), righe.Allarga(), gettone);
        var fondo = new Border { Padding = new Thickness(5), CornerRadius = new CornerRadius(28), Child = fila, Opacity = 1 };
        var piano = new Border { CornerRadius = new CornerRadius(28), Opacity = 0.86 }.Fondo("Piano").Morbido();
        var b = Premi(new Panel { Children = { piano, fondo } }, () => App.Vai(Pagina.Persona(persona.Handle)), $"{persona.Nome}, @{persona.Handle}");
        b.PointerEntered += (_, _) => piano.Opacity = 1;
        b.PointerExited += (_, _) => piano.Opacity = 0.86;
        return b;
    }

    /// <summary>La prima ricerca non ha niente da lasciare in pagina: al suo posto le forme di quello che arriverà.</summary>
    Control InArrivoRighe()
    {
        var titolo = new Border { Width = 74, Height = 16, CornerRadius = new CornerRadius(8), Margin = new Thickness(0, 5), HorizontalAlignment = HorizontalAlignment.Left }.Fondo("Piano");
        return Pila(8, titolo, RigaBrano.Colonna(Enumerable.Range(0, 6).Select(_ => RigaInArrivo.Nuova())));
    }
}
