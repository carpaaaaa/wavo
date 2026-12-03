// Traduzione di apps/mac/Sources/App/Viste/VistaHome.swift.
using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using App.Design;
using App.Stato;
using static App.Design.Pezzi;
using static App.Design.Ui;

namespace App.Viste;

/// <summary>
/// La Home: dall'alto, cosa hai ascoltato da poco, i consigli fatti sui tuoi gusti, poi i generi che ascolti di più con
/// quello che ci gira adesso, le classifiche e tutti i generi. Le sezioni arrivano una per volta, appena pronte.
/// </summary>
public sealed class VistaHome : PaginaCheScorre
{
    /// <summary>L'ora per il saluto: le prove la fissano.</summary>
    public static Func<DateTime> Ora { get; set; } = () => DateTime.Now;

    public VistaHome(AppModel app) : base(app)
    {
        this.Osserva(app.Scoperta, Ricostruisci);
        this.Osserva(app, Ricostruisci, nameof(AppModel.Profilo), nameof(AppModel.AmiciAperti));
        // si legge a ogni ritorno sulla Home e dopo l'accesso; una Home fatta da poco si lascia com'è
        Lavori.Avvia(() => app.Scoperta.Carica(app));
        // le stanze pubbliche: al massimo ogni 30 secondi
        Lavori.Avvia(() => app.Scoperta.CaricaStanze(app));
    }

    // la lastra degli amici sta sopra a destra, come una colonna fissa: i contenuti le lasciano il posto
    protected override Thickness Margini => new(Tema.Margine, 8, App.AmiciAperti ? 286 : Tema.Margine, Tema.SottoLettore);

    /// <summary>Quante schede stanno nella larghezza: da due a sei, mai più strette di 160.</summary>
    int Colonne => Math.Min(6, Griglia.Colonne(Largo, 160, 16));

    protected override Control Costruisci()
    {
        var pila = Pila(34);
        var saluto = Testo(Saluto, 30, Peso.Extra, stretto: -0.03);
        saluto.Margin = new Thickness(0, 0, 0, -6);
        pila.Children.Add(saluto);
        // «Rooms for you»: le stanze pubbliche aperte adesso, in cima; «See all» porta alla pagina Rooms
        if (App.Scoperta.Stanze is { Count: > 0 } stanze)
            pila.Children.Add(new Carosello("Rooms for you", stanze.Count, Colonne, i => new SchedaStanza(App, stanze[i]), ("See all", () => App.Vai(Pagina.Stanze))));
        var sezioni = App.Scoperta.Sezioni;
        foreach (var sezione in sezioni) pila.Children.Add(Sezione(sezione));
        if (sezioni.Count == 0)
        {
            if (App.Scoperta.Caricando || !App.Scoperta.Provato)
                pila.Children.Add(new Rotella("Inchiostro3") { HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 60, 0, 0) });
            else pila.Children.Add(RigaSola("Can't load recommendations right now").Margine(0, 60, 0, 0));
        }
        return pila;
    }

    string Saluto
    {
        get
        {
            var ora = Ora().Hour;
            var parte = ora < 5 ? "Good night" : ora < 12 ? "Good morning" : ora < 18 ? "Good afternoon" : "Good evening";
            var nome = App.Profilo?.Nome.Split(' ').FirstOrDefault();
            return string.IsNullOrEmpty(nome) ? parte : $"{parte}, {nome}";
        }
    }

    /// <summary>Una sezione della Home: il titolo e una fila che scorre, o la griglia dei generi.</summary>
    Control Sezione(SezioneHome sezione)
    {
        (string, Action)? vaiAlGenere = sezione.Genere is { } g ? ("See all", () => App.Vai(Pagina.DelGenere(g))) : null;
        switch (sezione.Dentro)
        {
            case SezioneHome.Brani(var brani):
                return new Carosello(sezione.Titolo, brani.Count, Colonne, i => new SchedaBrano(App, brani[i], () => App.Lettore.Suona(brani[i], brani)), vaiAlGenere);
            case SezioneHome.Dischi(var album):
                return new Carosello(sezione.Titolo, album.Count, Colonne, i => new SchedaRaccolta(App, album[i].Artwork, album[i].Title,
                    () => App.Vai(Pagina.Album(album[i].Id)), album[i].ArtistLine, suona: () => App.Scaffale.SuonaAlbum(album[i].Id)), vaiAlGenere);
            case SezioneHome.Artisti(var artisti):
                return new Carosello(sezione.Titolo, artisti.Count, Colonne, i => new SchedaRaccolta(App, artisti[i].Image, artisti[i].Name,
                    () => App.Vai(Pagina.Artista(artisti[i].Id)), tonda: true));
            case SezioneHome.Playlist(var liste):
                return new Carosello(sezione.Titolo, liste.Count, Colonne, i => new SchedaRaccolta(App, liste[i].Copertina, liste[i].Titolo,
                    () => App.Vai(Pagina.Playlist(liste[i].Id)), liste[i].Sottotitolo, suona: () => App.Scaffale.SuonaPlaylist(liste[i].Id)));
            case SezioneHome.Generi(var generi):
                var griglia = new GrigliaSchede { Colonne = Math.Max(2, Math.Min(4, Colonne)), Spazio = 12, SpazioRighe = 12, Allineamento = VerticalAlignment.Stretch };
                foreach (var genere in generi) griglia.Children.Add(TesseraGenere.Nuova(App, genere));
                return Pila(12, TitoloSezione(sezione.Titolo), griglia);
            default:
                return new Panel();
        }
    }
}

/// <summary>La lastra degli amici: chi ascolta cosa, e gli inviti alle jam.</summary>
public sealed class LastraAmici : UserControl
{
    readonly AppModel app;

    public LastraAmici(AppModel app)
    {
        this.app = app;
        Disegna();
        this.Osserva(app, Disegna, nameof(AppModel.Amici));
        // l'invito a una jam arriva e se ne va da solo; e quando si entra nella stanza si toglie
        if (app.ServerInUso is { } server) this.Osserva(server, Disegna, nameof(Server.InvitoJam));
        if (app.Servizi.Jam is System.ComponentModel.INotifyPropertyChanged jam) this.Osserva(jam, Disegna, nameof(IServizioJam.Stato));
    }

    void Disegna()
    {
        var pila = Pila(6);
        // il titolo al centro della lastra, con lo stesso respiro sopra e sotto
        var titolo = Testo("Friends listening", 14, Peso.Grassetto, stretto: -0.01);
        titolo.HorizontalAlignment = HorizontalAlignment.Center;
        titolo.Margin = new Thickness(0, 4, 0, 8);
        pila.Children.Add(titolo);
        if (app.Amici.Count == 0)
        {
            // nessuno in ascolto: lo si dice, al centro, invece di una lastra vuota
            var spiega = Testo("When your friends play something, it shows up here.", 12, Peso.Medio, "Inchiostro3", righe: 3);
            spiega.TextAlignment = TextAlignment.Center;
            var vuota = Pila(8, new Icona { Nome = "headphones", Misura = 18 }.Colore(Icona.ColoreProperty, "Inchiostro3"),
                             Testo("No one is listening right now", 13, Peso.Semi, "Inchiostro2"), spiega);
            foreach (var c in vuota.Children) c.HorizontalAlignment = HorizontalAlignment.Center;
            vuota.Margin = new Thickness(8, 0, 8, 10);
            pila.Children.Add(vuota);
        }
        foreach (var amico in app.Amici)
        {
            var righe = DueRighe(amico.Nome, amico.Brano is { } b ? $"{b.Title}, {b.ArtistLine}" : "Paused");
            righe.VerticalAlignment = VerticalAlignment.Center;
            var riga = FilaLarga(10, new Avatar(app.Rete, amico.Foto, amico.Nome, 34, amico.Colore), righe.Allarga(),
                                 amico.Suona ? new Barre(true, "AccentoTesto") { VerticalAlignment = VerticalAlignment.Center } : null);
            riga.Margin = new Thickness(4, 5);
            pila.Children.Add(ApriProfilo(amico, riga));
        }
        // l'invito vero arriva dal server (una notifica): «Join» entra nella stanza. Con i dati di prova se ne mostra uno d'esempio
        if (app.ServerInUso?.InvitoJam is { } invito && app.Servizi.Jam.Stato?.Codice != invito.Codice)
            pila.Children.Add(InvitoVero(invito).Margine(0, 8, 0, 0));
        else if (app.Servizi.Jam is ProvaJam) pila.Children.Add(Invito().Margine(0, 8, 0, 0));
        pila.Margin = new Thickness(12);
        // 250 in tutto, margini compresi, come `.padding(12).frame(width: 250)`
        pila.Width = 250 - 24;
        Content = new Lastra(pila);
    }

    /// <summary>
    /// La riga di un amico che apre il suo profilo: lì si vede bene cosa ascolta e com'è fatto il suo profilo. Al passaggio
    /// il fondo si alza appena, come nelle altre liste; il fondo sporge di 4 per tenere il testo dov'era.
    /// </summary>
    Control ApriProfilo(AmicoInAscolto amico, Control riga)
    {
        var fondo = new Border { CornerRadius = new CornerRadius(12), Opacity = 0, Margin = new Thickness(-4, 0) }.Fondo("Piano").Morbido();
        var b = Premi(new Panel { Background = Brushes.Transparent, Children = { fondo, riga } },
                      () => app.Vai(Pagina.Persona(amico.Handle)), $"{amico.Nome}, @{amico.Handle}");
        b.HorizontalAlignment = HorizontalAlignment.Stretch;
        b.HorizontalContentAlignment = HorizontalAlignment.Stretch;
        ToolTip.SetTip(b, null);
        b.PointerEntered += (_, _) => fondo.Opacity = 1;
        b.PointerExited += (_, _) => fondo.Opacity = 0;
        return b;
    }

    /// <summary>Un invito a una jam. Raggio 10: è a 12 dal bordo di una lastra di raggio 22.</summary>
    /// <summary>
    /// L'invito di un amico a una jam, com'è arrivato dal server: «Join» entra nella stanza e apre il pannello. Se la stanza
    /// non c'è più l'invito si toglie e lo si dice; «Not now» lo toglie e basta.
    /// </summary>
    Control InvitoVero(InvitoJam invito)
    {
        var faccia = new Avatar(app.Rete, invito.Da.Foto, invito.Da.Nome, 28, invito.Da.Colore) { HorizontalAlignment = HorizontalAlignment.Center };
        var a = Testo($"{invito.Da.Nome} invites you to a jam", 13, Peso.Semi, righe: 2);
        var b = Testo("Join and listen together", 12, Peso.Medio, "Inchiostro2", righe: 2);
        a.TextAlignment = b.TextAlignment = TextAlignment.Center;
        a.HorizontalAlignment = b.HorizontalAlignment = HorizontalAlignment.Center;
        var stato = Testo("", 12, Peso.Medio, "Inchiostro2", righe: 2);
        stato.TextAlignment = TextAlignment.Center;
        stato.HorizontalAlignment = HorizontalAlignment.Center;
        stato.IsVisible = false;
        var entra = new Pillola("Join", () => Lavori.Avvia(async () =>
        {
            try
            {
                await app.Servizi.Jam.Entra(invito.Codice);
                await Avalonia.Threading.Dispatcher.UIThread.InvokeAsync(() =>
                {
                    if (app.ServerInUso is { } s && s.InvitoJam == invito) s.InvitoJam = null;
                    app.Pannello = Pannello.Jam;
                });
            }
            catch (Exception e)
            {
                await Avalonia.Threading.Dispatcher.UIThread.InvokeAsync(() =>
                {
                    // la stanza non c'è più: l'invito non serve
                    if (e is StanzaChiusa && app.ServerInUso is { } s && s.InvitoJam == invito) s.InvitoJam = null;
                    stato.Text = e is Avviso or StanzaChiusa ? e.Message : TestiJam.Frase(e);
                    stato.IsVisible = true;
                });
            }
        }));
        var dopo = Premi(Testo("Not now", 12, Peso.Semi, "Inchiostro2"), () => { if (app.ServerInUso is { } s && s.InvitoJam == invito) s.InvitoJam = null; }, "Dismiss the invite");
        dopo.HorizontalAlignment = HorizontalAlignment.Center;
        var pila = Pila(10, faccia, Pila(1, a, b), entra, dopo, stato);
        return new Border { Padding = new Thickness(12), CornerRadius = new CornerRadius(10), BorderThickness = new Thickness(1), Child = pila }
            .Colore(Border.BorderBrushProperty, "Filo");
    }

    Control Invito()
    {
        var facce = Fila(-7, app.Amici.Take(2).Select(a => (Control?)new Avatar(app.Rete, a.Foto, a.Nome, 28, a.Colore)).ToArray());
        facce.HorizontalAlignment = HorizontalAlignment.Center;
        var chi = app.Amici.FirstOrDefault()?.Nome ?? "A friend";
        var a = Testo($"{chi} invites you to a jam", 13, Peso.Semi, righe: 2);
        var b = Testo("Join and listen together", 12, Peso.Medio, "Inchiostro2", righe: 2);
        a.TextAlignment = b.TextAlignment = TextAlignment.Center;
        a.HorizontalAlignment = b.HorizontalAlignment = HorizontalAlignment.Center;
        var pila = Pila(10, facce, Pila(1, a, b), new Pillola("Join", () => app.Pannello = Pannello.Jam));
        return new Border { Padding = new Thickness(12), CornerRadius = new CornerRadius(10), BorderThickness = new Thickness(1), Child = pila }
            .Colore(Border.BorderBrushProperty, "Filo");
    }
}
