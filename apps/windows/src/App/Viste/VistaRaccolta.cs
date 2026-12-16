// Traduzione di apps/mac/Sources/App/Viste/VistaRaccolta.swift (il trascinamento per riordinare arriva dopo).
using System.Globalization;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Input.Platform;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using App.Design;
using App.Stato;
using PlayerCore;
using PlayerModels;
using static App.Design.Pezzi;
using static App.Design.Ui;

namespace App.Viste;

/// <summary>La pagina di una playlist o di un album: in alto la figura, il titolo e i comandi, sotto i brani.</summary>
public sealed class VistaRaccolta : PaginaCheScorre
{
    readonly TipoRaccolta tipo;
    readonly string id;
    Raccolta? raccolta;
    List<VoceRaccolta> voci = [];
    string? mancante;
    string filtro = "";
    /// <summary>Per un album: se sta nella libreria.</summary>
    bool salvato;
    ContentControl elenco = new();
    /// <summary>I brani scelti con Ctrl-clic e Maiusc-clic, per aggiungerli o toglierli tutti insieme.</summary>
    readonly SelezioneBrani selezione = new();
    /// <summary>I brani consigliati in fondo a una mia playlist, quelli già mostrati (il ricaricamento non li ripete) e se se ne cercano.</summary>
    IReadOnlyList<Track> consigliati = [];
    readonly HashSet<string> consigliatiVisti = [];
    bool cercoConsigli;
    /// <summary>La ricerca in corso è un «Refresh»: solo allora le righe di prima si velano (dopo un «+» restano piene).</summary>
    bool ricaricoConsigli;
    int richiestaConsigli;
    /// <summary>Quanti brani consigliati si mostrano.</summary>
    public const int QuantiConsigliati = 5;

    IReadOnlyList<Track> Brani => voci.Select(v => v.Brano).ToList();
    bool SuonaDaQui => voci.Any(v => v.Brano.Key == App.Lettore.Corrente?.Key);

    public VistaRaccolta(AppModel app, TipoRaccolta tipo, string id) : base(app)
    {
        this.tipo = tipo;
        this.id = id;
        // una playlist si rilegge quando la libreria cambia; un album resta quello
        if (tipo == TipoRaccolta.Playlist) this.Osserva(app.Scaffale, () => Lavori.Avvia(Leggi), nameof(Scaffale.Versione));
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
            var letta = tipo == TipoRaccolta.Album ? await App.Servizi.Catalogo.Album(id) : await App.Servizi.Libreria.Playlist(id);
            raccolta = letta;
            voci = letta.Voci.ToList();
            mancante = null;
            if (tipo == TipoRaccolta.Album)
                salvato = (await App.Servizi.Libreria.AlbumSalvati()).Any(a => a.Id == id);
        }
        catch (Avviso a) { raccolta = null; mancante = a.Testo; }
        catch (Exception) { raccolta = null; mancante = "Can't open this page"; }
        Ricostruisci();
        // in fondo a una mia playlist, cinque brani da aggiungere: se ne mancano (la prima volta, o dopo averne aggiunto uno) si cercano
        if (PuoAvereConsigli) Lavori.Avvia(() => CercaConsigli(false));
    }

    /// <summary>I consigli ci sono per le mie playlist con almeno un brano da cui partire.</summary>
    bool PuoAvereConsigli => tipo == TipoRaccolta.Playlist && raccolta is { Mia: true } && voci.Count > 0 && App.Lettore.TrovaAltri is not null;

    protected override Control Costruisci()
    {
        if (mancante is not null) return RigaSola(mancante).Misura(altezza: Math.Max(300, Bounds.Height - 120));
        if (raccolta is not { } r) return new Panel();
        var comandi = Comandi(r);
        comandi.Margin = new Thickness(0, 22, 0, 0);
        // il ContentControl ritaglia ai suoi bordi: le righe sporgono di 10 ai lati e il fondo acceso restava tagliato
        elenco = new ContentControl { Content = Elenco(r), Margin = new Thickness(0, 14, 0, 0), ClipToBounds = false };
        return Pila(0, Intestazione(r), comandi, elenco, Consigli());
    }

    // MARK: Consigliati

    /// <summary>
    /// In fondo a una mia playlist: cinque brani da aggiungere, scelti su quello che c'è dentro. «Refresh» ne cerca altri
    /// cinque; il «+» aggiunge un brano e un altro prende il suo posto. Ascoltarne uno fa partire anche gli altri e poi i
    /// brani consigliati a partire da lì, senza fine (la riproduzione automatica di sempre).
    /// </summary>
    Control Consigli()
    {
        if (!PuoAvereConsigli || (consigliati.Count == 0 && !cercoConsigli)) return new Panel();
        var ricarica = new Pillola("Refresh", () => Lavori.Avvia(() => CercaConsigli(true)), quieta: true) { VerticalAlignment = VerticalAlignment.Center };
        ricarica.IsEnabled = !cercoConsigli;
        var testa = FilaLarga(12, Pila(2, TitoloSezione("Recommended"), Testo("Songs to add, picked from what's in this playlist", 12, Peso.Medio, "Inchiostro2")).Allarga(), ricarica);
        Control corpo = consigliati.Count == 0
            ? Testo("Looking for songs", 13, Peso.Medio, "Inchiostro2").Margine(0, 18, 0, 8)
            : RigaBrano.Colonna(consigliati.Select(b => (Control)new RigaBrano(App, b, consigliati, copertina: true, artista: true, album: true,
                                                                               aggiungiQui: () => AggiungiConsigliato(b))));
        // durante «Refresh» le righe di prima restano, velate, finché arrivano le nuove
        if (consigliati.Count > 0 && ricaricoConsigli) corpo.Opacity = 0.45;
        var pila = Pila(12, testa, corpo);
        pila.Margin = new Thickness(0, 36, 0, 0);
        return pila;
    }

    /// <summary>
    /// Cerca i brani consigliati, a partire da un brano della playlist scelto a caso. <paramref name="nuovi"/> li cambia tutti
    /// (il ricaricamento); se no si tengono quelli che ci sono ancora e si completano fino a cinque. Non si ripete mai un
    /// brano che è già nella playlist o che si è già visto qui.
    /// </summary>
    async Task CercaConsigli(bool nuovi)
    {
        if (!PuoAvereConsigli || App.Lettore.TrovaAltri is not { } trova) return;
        var mia = ++richiestaConsigli;
        var inPlaylist = voci.Select(v => SongIdentity.Key(v.Brano)).ToHashSet();
        var prima = consigliati.Where(b => !inPlaylist.Contains(SongIdentity.Key(b))).ToList();
        var tengo = nuovi ? [] : prima;
        // già al completo: una ricerca rimasta a metà non conta più, quindi si toglie anche l'attesa
        if (tengo.Count >= QuantiConsigliati) { await Dispatcher.UIThread.InvokeAsync(() => { consigliati = tengo.Take(QuantiConsigliati).ToList(); cercoConsigli = false; ricaricoConsigli = false; Ricostruisci(); }); return; }
        // Le righe di prima non si tolgono mentre si cerca: la sezione è in fondo alla pagina, e accorciarla faceva
        // scattare la pagina in su a ogni «Refresh».
        await Dispatcher.UIThread.InvokeAsync(() => { cercoConsigli = true; ricaricoConsigli = nuovi; Ricostruisci(); });
        var evitare = new HashSet<string>(inPlaylist);
        evitare.UnionWith(consigliatiVisti);
        evitare.UnionWith(tengo.Select(SongIdentity.Key));
        var seme = voci[Random.Shared.Next(voci.Count)].Brano;
        IReadOnlyList<Track> trovati = [];
        try { trovati = await trova(seme, evitare, new HashSet<string>(), QuantiConsigliati - tengo.Count); } catch (Exception) { }
        await Dispatcher.UIThread.InvokeAsync(() =>
        {
            // nel frattempo può essere partita un'altra ricerca, o la playlist può essere cambiata: vale solo l'ultima
            if (mia != richiestaConsigli) return;
            // se ne arrivano meno di cinque (o nessuno), quelli di prima completano il conto: la sezione non si accorcia
            var riserva = nuovi ? prima : [];
            var tutti = tengo.Concat(trovati).Concat(riserva).DistinctBy(SongIdentity.Key).Take(QuantiConsigliati).ToList();
            consigliati = tutti;
            foreach (var b in trovati) consigliatiVisti.Add(SongIdentity.Key(b));
            cercoConsigli = false;
            ricaricoConsigli = false;
            Ricostruisci();
        });
    }

    /// <summary>Il «+»: il brano entra nella playlist, sparisce dai consigliati e un altro prende il suo posto.</summary>
    void AggiungiConsigliato(Track brano)
    {
        consigliati = consigliati.Where(b => b.Key != brano.Key).ToList();
        Ricostruisci();
        App.Scaffale.Aggiungi([brano], id);
    }

    // MARK: Intestazione

    Control Intestazione(Raccolta r)
    {
        var sotto = new List<Control?> { Firma(r) };
        if (r.Descrizione.Length > 0)
        {
            var d = Testo(r.Descrizione, 13, Peso.Medio, "Inchiostro2", righe: 3);
            d.MaxWidth = 520;
            d.HorizontalAlignment = HorizontalAlignment.Left;
            d.Margin = new Thickness(0, 8, 0, 0);
            sotto.Add(d);
        }
        if (tipo == TipoRaccolta.Playlist) sotto.Add(Gettoni(r).Margine(0, 14, 0, 0));
        return Pezzi.Intestazione(tipo == TipoRaccolta.Album ? "Album" : "Playlist", r.Titolo,
                                  new Copertina(App.Rete, r.Figura?.Ridotta(500), 14, nota: true, pixel: 500), sotto.ToArray());
    }

    /// <summary>Di chi è: l'artista per un album, chi l'ha fatta per la playlist di un altro. Le mie non lo dicono.</summary>
    Control? Firma(Raccolta r)
    {
        if (tipo == TipoRaccolta.Album)
        {
            var artista = r.ArtistaId ?? (voci.FirstOrDefault(v => v.Brano.ArtistLine == r.Sottotitolo)?.Brano ?? voci.FirstOrDefault()?.Brano)?.Artists.FirstOrDefault()?.Id;
            var b = Premi(Testo(r.Sottotitolo, 15, Peso.Semi), () => { if (artista is not null) App.Vai(Pagina.Artista(artista)); }, $"Go to {r.Sottotitolo}");
            b.HorizontalAlignment = HorizontalAlignment.Left;
            b.Margin = new Thickness(0, 6, 0, 0);
            b.IsEnabled = artista is not null;
            return b;
        }
        if (r.Mia) return null;
        // chi l'ha fatta; i servizi di prova non lo dicono e allora vale il primo collaboratore
        var autore = r.Proprietario ?? r.Collaboratori.FirstOrDefault();
        var nome = Testo(r.Sottotitolo, 15, Peso.Semi);
        nome.VerticalAlignment = VerticalAlignment.Center;
        var fila = Fila(8, new Avatar(App.Rete, autore?.Foto, r.Sottotitolo, 22, autore?.Colore ?? Tema.AccentoBase), nome);
        var p = Premi(fila, () => { if (autore?.Handle is { } h) App.Vai(Pagina.Persona(h)); }, $"Go to {r.Sottotitolo}'s profile");
        p.HorizontalAlignment = HorizontalAlignment.Left;
        p.Margin = new Thickness(0, 8, 0, 0);
        return p;
    }

    Control Gettoni(Raccolta r)
    {
        var fila = Fila(8);
        if (r.Mia)
        {
            var visibilita = Premi(Gettone(r.Visibilita.Nome(), r.Visibilita.Icona(), freccia: true), () => { }, $"Who can see it: {r.Visibilita.Nome()}");
            var menu = new ContextMenu();
            foreach (var livello in Enum.GetValues<Visibilita>())
            {
                var voce = new MenuItem { Header = livello.Nome() };
                voce.Click += (_, _) => Cambia(x => x with { Visibilita = livello });
                menu.Items.Add(voce);
            }
            visibilita.Click += (_, _) => menu.Open(visibilita);
            // chi la segue, per chi l'ha fatta: al passaggio, senza un'altra riga in pagina
            ToolTip.SetTip(visibilita, Seguaci(r.Visibilita == Visibilita.Pubblica ? r.Seguaci : null));
            fila.Children.Add(visibilita);
            fila.Children.Add(Premi(Gettone("Collaborative", "person.2", acceso: r.Collaborativa), () => Cambia(x => x with { Collaborativa = !x.Collaborativa }), "Collaborative"));
            if (r.Collaborativa && r.Collaboratori.Count > 0)
            {
                var facce = Fila(-7, r.Collaboratori.Take(5).Select(p => (Control?)new Avatar(App.Rete, p.Foto, p.Nome, 28, p.Colore)).ToArray());
                facce.VerticalAlignment = VerticalAlignment.Center;
                fila.Children.Add(facce);
            }
            fila.Children.Add(Premi(Gettone("Cover", "photo"), () => App.Foglio = Foglio.ModificaPlaylist(id)));
        }
        else
        {
            // quante persone la seguono sta nel tasto stesso: è lì che si decide se seguirla
            fila.Children.Add(Premi(Gettone(r.Seguita ? "Following" : "Follow", r.Seguita ? "checkmark" : "plus", numero: Numero(r.Seguaci)),
                () => Cambia(x => x with { Seguita = !x.Seguita, Seguaci = x.Seguaci is int s ? Math.Max(0, s + (x.Seguita ? -1 : 1)) : null }),
                r.Seguita ? "Following" : "Follow"));
        }
        return fila;
    }

    // MARK: Comandi

    Control Comandi(Raccolta r)
    {
        var fila = Fila(4);
        // senza brani non c'è niente da far partire
        var ascolta = PulsanteAscolta(SuonaDaQui && App.Lettore.Suonando, () => { if (SuonaDaQui) App.Lettore.Alterna(); else App.Scaffale.Suona(Brani); });
        ascolta.Margin = new Thickness(0, 0, 8, 0);
        var mescola = new PulsanteIcona("shuffle", "Shuffle", () => App.Scaffale.Suona(Brani, casuale: true), 15, 36);
        foreach (var c in new Control[] { ascolta, mescola }) { c.IsEnabled = voci.Count > 0; c.Opacity = voci.Count > 0 ? 1 : 0.4; fila.Children.Add(c); }
        if (tipo == TipoRaccolta.Album)
            fila.Children.Add(new PulsanteIcona(salvato ? "checkmark.circle" : "plus.circle", salvato ? "Remove from library" : "Add to library", () => Salva(r), 15, 36,
                                                salvato ? "AccentoTesto" : "Inchiostro2"));
        var altro = new PulsanteIcona("ellipsis", "More", () => { }, 15, 36);
        var menu = new ContextMenu();
        void Voce(string testo, Action azione) { var v = new MenuItem { Header = testo }; v.Click += (_, _) => azione(); menu.Items.Add(v); }
        if (r.Mia) Voce("Edit", () => App.Foglio = Foglio.ModificaPlaylist(id));
        Voce("Copy link", CopiaLink);
        // come sul Mac: prima si chiede, perché una playlist cancellata non torna
        if (r.Mia) { menu.Items.Add(new Separator()); Voce("Delete", () => App.Domanda = new Domanda($"Delete “{r.Titolo}”?",
            "The playlist disappears from your library and can't be recovered.", "Delete", Elimina)); }
        altro.Click += (_, _) => menu.Open(altro);
        fila.Children.Add(altro);
        foreach (var c in fila.Children) c.VerticalAlignment = VerticalAlignment.Center;
        // cercare dentro serve solo quando la lista è lunga
        Control? cerca = null;
        if (voci.Count > 30)
        {
            var campo = new TextBox
            {
                Theme = Application.Current?.FindResource("CampoNudo") as Avalonia.Styling.ControlTheme, Text = filtro, FontSize = 12, FontFamily = Tema.Jakarta,
                FontWeight = FontWeight.Medium, PlaceholderText = tipo == TipoRaccolta.Album ? "Search in album" : "Search in playlist",
            };
            campo.Colore(TextBox.ForegroundProperty, "Inchiostro").Colore(TextBox.PlaceholderForegroundProperty, "Segnaposto");
            // solo l'elenco si rifà: il campo resta lo stesso, col cursore dove sta
            campo.TextChanged += (_, _) => { filtro = campo.Text ?? ""; if (raccolta is { } r) elenco.Content = Elenco(r); };
            var lente = new Icona { Nome = "magnifyingglass", Misura = 12, VerticalAlignment = VerticalAlignment.Center }.Colore(Icona.ColoreProperty, "Inchiostro3");
            cerca = new Border { Width = 220, Height = 32, CornerRadius = new CornerRadius(16), Padding = new Thickness(12, 0), Child = FilaLarga(8, lente, campo.Allarga()) }.Fondo("Piano");
        }
        return FilaLarga(12, fila, new Panel().Allarga(), cerca);
    }

    // MARK: Brani

    Control Elenco(Raccolta r)
    {
        // la colonna «aggiunto da» dice qualcosa solo se i brani li hanno messi persone diverse
        var persone = tipo == TipoRaccolta.Playlist && (r.Collaborativa || voci.Select(v => v.AggiuntoDa?.Id).OfType<string>().Distinct().Count() > 1);
        var cercato = filtro.Trim();
        var righe = voci.Select((v, i) => (v, i)).Where(x => cercato.Length == 0 || Corrisponde(x.v.Brano, cercato)).ToList();
        if (voci.Count == 0) return Nota(r.Mia ? "Still empty. Search for a song and add it from its menu" : "Nothing here yet");
        if (righe.Count == 0) return Nota($"Nothing matching “{cercato}”");
        var brani = Brani;
        // si sceglie fra le righe che si vedono, nel loro ordine
        selezione.Elenco = righe.Select(x => new SelezioneBrani.Voce(x.v.Id, x.v.Brano)).ToList();
        selezione.Togli = r.Mia ? Togli : null;
        return RigaBrano.Colonna(righe.Select(x => (Control)new RigaBrano(App, x.v.Brano, brani, x.i + 1, copertina: tipo == TipoRaccolta.Playlist,
            artista: tipo == TipoRaccolta.Playlist || x.v.Brano.ArtistLine != r.Sottotitolo, album: tipo == TipoRaccolta.Playlist, colonnaPersona: persone,
            persona: x.v.AggiuntoDa, quando: x.v.AggiuntoIl, togli: r.Mia ? () => Togli([x.v.Id]) : null, selezione: selezione, idRiga: x.v.Id)));
    }

    static Control Nota(string testo)
    {
        var t = Testo(testo, 13, Peso.Medio, "Inchiostro2");
        t.HorizontalAlignment = HorizontalAlignment.Center;
        t.Margin = new Thickness(0, 70, 0, 0);
        return t;
    }

    static bool Corrisponde(Track brano, string cercato) =>
        brano.Title.Contains(cercato, StringComparison.CurrentCultureIgnoreCase) || brano.ArtistLine.Contains(cercato, StringComparison.CurrentCultureIgnoreCase)
        || (brano.Album?.Title.Contains(cercato, StringComparison.CurrentCultureIgnoreCase) ?? false);

    // MARK: Azioni

    /// <summary>Il numero nel tasto «Follow»: «1,284», «12K» da diecimila in su, niente finché non la segue nessuno.</summary>
    public static string? Numero(int? seguaci)
    {
        if (seguaci is not int s || s <= 0) return null;
        var inglese = CultureInfo.GetCultureInfo("en-US");
        if (s < 10_000) return s.ToString("N0", inglese);
        if (s < 1_000_000) return (s / 1000.0).ToString("0", inglese) + "K";
        return (s / 1_000_000.0).ToString("0.#", inglese) + "M";
    }

    /// <summary>«1,284 followers», per il passaggio del puntatore.</summary>
    public static string? Seguaci(int? seguaci) => Numero(seguaci) is { } n ? $"{n} {(seguaci == 1 ? "follower" : "followers")}" : null;

    /// <summary>Cambia qualcosa della playlist: subito in pagina, poi nella libreria.</summary>
    void Cambia(Func<Raccolta, Raccolta> modifica)
    {
        if (raccolta is null) return;
        var nuova = modifica(raccolta);
        raccolta = nuova;
        Ricostruisci();
        Lavori.Avvia(async () =>
        {
            await App.Servizi.Libreria.Salva(nuova);
            await App.Scaffale.Cambiata();
        });
    }

    /// <summary>Toglie dalla playlist le voci con questi id: una dal menu del brano, più d'una dal menu dei brani scelti.</summary>
    void Togli(IReadOnlyList<string> ids)
    {
        var via = ids.ToHashSet();
        voci.RemoveAll(v => via.Contains(v.Id));
        Ricostruisci();
        Lavori.Avvia(async () =>
        {
            await App.Servizi.Libreria.Togli(ids, id);
            await App.Scaffale.Cambiata();
        });
    }

    void Salva(Raccolta r)
    {
        var artista = r.ArtistaId ?? voci.FirstOrDefault()?.Brano.Artists.FirstOrDefault()?.Id;
        var disco = new Album { Id = r.Id, Title = r.Titolo, Artists = [new ArtistRef(r.Sottotitolo, artista)], Artwork = r.Copertina };
        salvato = !salvato;
        var ora = salvato;
        Ricostruisci();
        Lavori.Avvia(async () =>
        {
            await App.Servizi.Libreria.ImpostaSalvato(ora, disco);
            await App.Scaffale.Cambiata();
        });
    }

    void Elimina() => Lavori.Avvia(async () =>
    {
        await App.Servizi.Libreria.Elimina(id);
        await App.Scaffale.Cambiata();
        if (App.PuoIndietro) App.Indietro(); else App.Vai(Pagina.Libreria);
    });

    void CopiaLink()
    {
        var schema = global::App.Marchio.Schema;
        var testo = $"{schema}://{(tipo == TipoRaccolta.Album ? "album" : "playlist")}/{id}";
        _ = TopLevel.GetTopLevel(this)?.Clipboard?.SetTextAsync(testo);
    }
}
