// Traduzione di apps/mac/Sources/App/Viste/Finestra.swift.
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Chrome;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using App.Design;
using App.Stato;
using PlayerModels;
using static App.Design.Pezzi;
using static App.Design.Ui;

namespace App.Viste;

/// <summary>
/// La finestra. Su Windows restano i tre pulsanti di sistema in alto a destra (il contenuto arriva fin sotto di loro);
/// tutto il resto è nostro.
/// </summary>
public sealed class Finestra : Window
{
    public AppModel Modello { get; }

    public Finestra(AppModel modello)
    {
        Modello = modello;
        Title = global::App.Marchio.Nome;
        Width = 1280; Height = 800;
        MinWidth = 1080; MinHeight = 680;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
#if WINDOWS
        // l'icona di Assets/AppIcon.ico (Scripts/icona.swift) anche per la finestra: Alt+Tab e barra delle applicazioni.
        // Senza, Avalonia non ne mette nessuna e Windows mostra quella generica.
        try
        {
            var assembly = typeof(Finestra).Assembly.GetName().Name;
            Icon = new WindowIcon(Avalonia.Platform.AssetLoader.Open(new Uri($"avares://{assembly}/Assets/AppIcon.ico")));
        }
        catch (Exception) { }
#endif
        Opened += (_, _) => StaNelloSchermo();
        ExtendClientAreaToDecorationsHint = true;
        // della barra del titolo disegnata restano solo i tre pulsanti di Windows: niente titolo scritto in alto a
        // sinistra né tasto dello schermo intero (sul Mac non ci sono; visti nella prova dell'app vera su Windows)
        Avalonia.Controls.Chrome.WindowDrawnDecorations.SetTitleBarDecorations(this,
            Avalonia.Controls.Chrome.TitleBarDecorations.MinimizeButton | Avalonia.Controls.Chrome.TitleBarDecorations.MaximizeButton |
            Avalonia.Controls.Chrome.TitleBarDecorations.CloseButton);
        FontFamily = Tema.Jakarta;
        this.Colore(BackgroundProperty, "Fondo");
        Content = new Ingresso(modello);
        RequestedThemeVariant = modello.Aspetto.Variante;
        modello.Aspetto.PropertyChanged += (_, _) => RequestedThemeVariant = modello.Aspetto.Variante;
        // Dall'alto verso il basso (Tunnel): dopo un clic il pulsante tiene il fuoco e gestisce lo spazio da sé, e il
        // KeyDown che sale dal basso non arriva mai alla finestra. Si sentiva così: si accende un interruttore, si preme
        // spazio per la pausa, e l'interruttore si rispegne mentre la musica continua.
        AddHandler(KeyDownEvent, (_, e) =>
        {
            // i comandi del menu Playback del Mac: spazio, ctrl+frecce, ctrl+L
            // Esc chiude il foglio o la domanda aperti
            if (e.Key == Key.Escape && (modello.Foglio is not null || modello.Domanda is not null)) { modello.Foglio = null; modello.Domanda = null; e.Handled = true; return; }
            if (e.Source is TextBox) return;
            // con un foglio o una domanda aperti lo spazio resta al pulsante che ha il fuoco (Cancel, Create…)
            if (modello.Foglio is not null || modello.Domanda is not null) return;
            if (e.Key == Key.Space && e.KeyModifiers == KeyModifiers.None) { modello.Lettore.Alterna(); e.Handled = true; }
            else if (e.KeyModifiers == KeyModifiers.Control && e.Key == Key.Right) modello.Lettore.Avanti();
            else if (e.KeyModifiers == KeyModifiers.Control && e.Key == Key.Left) modello.Lettore.Indietro();
            else if (e.KeyModifiers == KeyModifiers.Control && e.Key == Key.L && modello.Lettore.HaBrano) modello.TestoAperto = !modello.TestoAperto;
        }, Avalonia.Interactivity.RoutingStrategies.Tunnel);
    }

    /// <summary>
    /// Su uno schermo piccolo (1024x768, o un portatile al 125-150%) la finestra deve stare tutta dentro, barra del
    /// lettore e pulsanti di sistema compresi: si stringe all'area libera, minimo compreso, e si rimette al centro.
    /// Trovato con la prova dell'app vera sui server Windows di GitHub, dove la finestra usciva dallo schermo.
    /// </summary>
    void StaNelloSchermo()
    {
        Avalonia.Platform.Screen? schermo;
        try { schermo = Screens.ScreenFromWindow(this) ?? Screens.Primary; }
        catch (Exception) { return; }
        if (schermo is null || schermo.Scaling <= 0) return;
        const double margine = 16;
        var area = schermo.WorkingArea;
        var larga = area.Width / schermo.Scaling - margine;
        var alta = area.Height / schermo.Scaling - margine;
        if (larga <= 0 || alta <= 0) return;
        MinWidth = Math.Min(MinWidth, larga);
        MinHeight = Math.Min(MinHeight, alta);
        if (Width <= larga && Height <= alta) return;
        Width = Math.Min(Width, larga);
        Height = Math.Min(Height, alta);
        Position = new PixelPoint(
            area.X + (int)Math.Round((area.Width - Width * schermo.Scaling) / 2),
            area.Y + (int)Math.Round((area.Height - Height * schermo.Scaling) / 2));
    }
}

/// <summary>
/// Chi entra: senza account la pagina d'accesso, con un @nome ancora da scegliere (Google, Discord) quella della scelta,
/// altrimenti l'app. Segue il servizio dell'account quando questo avvisa dei cambi (quello di prova sì).
/// </summary>
public sealed class Ingresso : UserControl
{
    readonly AppModel app;
    Guscio? guscio;
    string? mostrato;

    public Ingresso(AppModel app)
    {
        this.app = app;
        Mostra();
        if (app.Servizi.Account is System.ComponentModel.INotifyPropertyChanged conto) this.Osserva(conto, Mostra, nameof(IServizioAccount.Account));
    }

    void Mostra()
    {
        var account = app.Servizi.Account.Account;
        var quale = account is null ? "accesso" : account.ScegliHandle ? "scelta" : "app";
        if (quale == mostrato) return;
        mostrato = quale;
        Content = quale switch
        {
            "accesso" => ConPresa(new VistaAccesso(app)),
            "scelta" => ConPresa(new VistaSceltaHandle(app)),
            _ => guscio ??= new Guscio(app),
        };
    }

    /// <summary>Una striscia trasparente in cima da cui si sposta la finestra: le pagine d'accesso non hanno la barra in alto.</summary>
    static Control ConPresa(Control pagina) => Guscio.ConPresa(pagina);
}

/// <summary>
/// Il contenuto della finestra: una fila di icone a sinistra, i contenuti su un piano unico, la barra del lettore in
/// basso, larga quanto la finestra e piena: i contenuti finiscono sopra di lei.
/// </summary>
public sealed class Guscio : UserControl
{
    readonly AppModel app;
    readonly Panel posto = new();
    readonly Panel lastraAmici = new() { HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(0, 70, 16, 0) };
    /// <summary>
    /// La vista del testo: sopra la barra del lettore (la copertina che vola dalla barra le passa sopra) ma finisce dove
    /// la barra comincia, così i clic sulla barra arrivano alla barra.
    /// </summary>
    readonly Panel testo = new() { Margin = new Thickness(Tema.Binario, 0, 0, Tema.LettoreAltezza) };
    readonly Panel pannello = new() { HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Bottom, Margin = new Thickness(0, 0, 16, Tema.LettoreAltezza + 12) };
    /// <summary>Sopra a tutto: i fogli e le domande.</summary>
    readonly Panel sopra = new();
    /// <summary>Il velo sotto un foglio: sfuma dentro e fuori, ferma i clic solo quando c'è un foglio.</summary>
    readonly Border velo = new() { Background = new SolidColorBrush(Color.FromArgb(0x4D, 0, 0, 0)), Opacity = 0, IsHitTestVisible = false };
    readonly Panel schede = new();
    Pagina? mostrata;
    LastraAmici? amiciMostrati;
    VistaTesto? vistaTesto;
    Control? vistaTestoConPresa;
    Pannello? pannelloMostrato;
    object? sopraMostrato;

    public Guscio(AppModel app)
    {
        this.app = app;
        var barraAlta = new BarraAlta(app);
        var contenuti = new Grid { RowDefinitions = new RowDefinitions("Auto,*") };
        contenuti.Children.Add(barraAlta);
        Grid.SetRow(posto, 1);
        contenuti.Children.Add(posto);
        var colonna = new Panel { Children = { contenuti, lastraAmici } };
        var fila = new Grid { ColumnDefinitions = new ColumnDefinitions($"{Tema.Binario},*") };
        fila.Children.Add(new Binario(app));
        Grid.SetColumn(colonna, 1);
        fila.Children.Add(colonna);
        var barra = new LettoreBarra(app) { VerticalAlignment = VerticalAlignment.Bottom };
        // dal basso: le pagine, la barra del lettore, il testo (sopra la barra per il volo della copertina), le lastre
        // della barra, i fogli
        Content = new Panel { Children = { fila, barra, testo, pannello, sopra } };
        // come i fogli del Mac: il velo ferma i clic ma non chiude, si chiude con Cancel o Esc (una modifica non va persa per sbaglio)
        velo.PointerPressed += (_, e) => e.Handled = true;
        velo.Morbido(0.22);
        sopra.Children.Add(velo);
        sopra.Children.Add(schede);
        this.Fondo("Fondo");

        Mostra();
        this.Osserva(app, Mostra, nameof(AppModel.PaginaAperta), nameof(AppModel.TestoAperto), nameof(AppModel.AmiciAperti), nameof(AppModel.Pannello));
        this.Osserva(app, MostraSopra, nameof(AppModel.Foglio), nameof(AppModel.Domanda));
    }

    void Mostra()
    {
        if (mostrata != app.PaginaAperta)
        {
            mostrata = app.PaginaAperta;
            posto.Children.Clear();
            posto.Children.Add(PaginaPer(app.PaginaAperta));
        }
        // una lastra alla volta: con la coda o la jam aperte, quella degli amici si fa da parte. Entra ed esce con la
        // molla dal suo angolo in alto a destra, e resta la stessa finché resta (prima si rifaceva a ogni cambio)
        var conAmici = app.PaginaAperta.Tipo == TipoPagina.Home && app.AmiciAperti && !app.TestoAperto && app.Pannello is null;
        if (conAmici != (amiciMostrati is not null))
        {
            amiciMostrati = conAmici ? new LastraAmici(app) : null;
            Movimento.Metti(lastraAmici, amiciMostrati, 0.97, new RelativePoint(1, 0, RelativeUnit.Relative));
        }
        MostraTesto();
        // le lastre della barra (coda, jam, versioni): dall'angolo in basso a destra, sopra la barra
        if (app.Pannello != pannelloMostrato)
        {
            pannelloMostrato = app.Pannello;
            Control? nuovo = app.Pannello switch
            {
                Pannello.Coda => new PannelloCoda(app),
                Pannello.Versioni => new PannelloVersioni(app),
                Pannello.Jam => new PannelloJam(app),
                _ => null,
            };
            Movimento.Metti(pannello, nuovo, 0.97, new RelativePoint(1, 1, RelativeUnit.Relative));
        }
    }

    /// <summary>
    /// Apre e chiude la vista del testo. Si apre una volta: la copertina vola dalla barra; chiusa, la copertina torna
    /// nella barra e solo allora la vista se ne va. Riaperta mentre si chiude, torna indietro da dov'è.
    /// </summary>
    void MostraTesto()
    {
        if (app.TestoAperto)
        {
            if (vistaTesto is { Chiudendo: true }) { vistaTesto.Apri(); return; }
            if (vistaTesto is not null) return;
            vistaTesto = new VistaTesto(app);
            // il testo copre anche la barra in alto: senza una presa sopra di lui la finestra non si sposta e il doppio
            // clic non la ingrandisce finché è aperto
            vistaTestoConPresa = ConPresa(vistaTesto);
            testo.Children.Add(vistaTestoConPresa);
            app.TestoInVista = true;
            vistaTesto.Apri();
            return;
        }
        if (vistaTesto is not { Chiudendo: false } aperta) return;
        var conPresa = vistaTestoConPresa;
        aperta.Chiudi(() =>
        {
            if (vistaTesto != aperta) return;
            vistaTesto = null;
            vistaTestoConPresa = null;
            // la barra rimette la sua copertina; quella che è volata le resta sopra un attimo, ferma nello stesso posto,
            // così fra le due non c'è un fotogramma vuoto
            app.TestoInVista = false;
            DispatcherTimer.RunOnce(() => { if (conPresa is not null) testo.Children.Remove(conPresa); }, TimeSpan.FromMilliseconds(80));
        });
    }

    /// <summary>
    /// I fogli (sul Mac finestre che scendono sopra la finestra) e le domande: un velo sopra tutto e una scheda al centro.
    /// </summary>
    void MostraSopra()
    {
        var aperto = app.Foglio is not null || app.Domanda is not null;
        // il velo sfuma, la scheda entra ed esce con la molla (un filo più piccola) al centro
        velo.IsHitTestVisible = aperto;
        velo.Opacity = aperto ? 1 : 0;
        var chiave = (object?)app.Foglio ?? app.Domanda;
        if (Equals(chiave, sopraMostrato)) return;
        sopraMostrato = chiave;
        Movimento.Metti(schede, aperto ? Scheda() : null, 0.96);
    }

    Control Scheda()
    {
        Control contenuto;
        if (app.Foglio is { } foglio) contenuto = Fogli.Per(app, foglio);
        else
        {
            var d = app.Domanda!;
            var testo = Testo(d.Testo, 12, Peso.Medio, "Inchiostro2", righe: 4);
            testo.TextAlignment = TextAlignment.Center;
            var titolo = Testo(d.Titolo, 14, Peso.Grassetto, righe: 2);
            titolo.TextAlignment = TextAlignment.Center;
            var annulla = new Pillola("Cancel", () => app.Domanda = null, quieta: true);
            var fai = new Pillola(d.Conferma, () => { app.Domanda = null; d.Fai(); });
            var tasti = new Grid { ColumnDefinitions = new ColumnDefinitions("*,*"), ColumnSpacing = 8, Margin = new Thickness(0, 12, 0, 0) };
            annulla.HorizontalAlignment = fai.HorizontalAlignment = HorizontalAlignment.Stretch;
            ((Border)annulla.Content!).HorizontalAlignment = ((Border)fai.Content!).HorizontalAlignment = HorizontalAlignment.Stretch;
            ((TextBlock)((Border)annulla.Content!).Child!).HorizontalAlignment = HorizontalAlignment.Center;
            ((TextBlock)((Border)fai.Content!).Child!).HorizontalAlignment = HorizontalAlignment.Center;
            tasti.Children.Add(annulla);
            Grid.SetColumn(fai, 1);
            tasti.Children.Add(fai);
            contenuto = Pila(6, titolo, testo, tasti);
            contenuto.Width = 260 - 40;
            contenuto.Margin = new Thickness(20);
        }
        // la scheda: angoli tondi e un filo, come il foglio del Mac; il contenuto la riempie
        var scheda = new Border
        {
            // il ritaglio sta dentro: quello della scheda taglierebbe anche l'ombra
            Child = new Border { CornerRadius = new CornerRadius(15), ClipToBounds = true, Child = contenuto },
            CornerRadius = new CornerRadius(16), BorderThickness = new Thickness(1),
            HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
            BoxShadow = BoxShadows.Parse("0 18 40 0 #33000000"),
        }.Fondo("Fondo").Colore(Border.BorderBrushProperty, "Filo");
        return scheda;
    }

    /// <summary>Una pagina con sopra una striscia trasparente di 44 px da cui si sposta la finestra (ruolo TitleBar di Avalonia).</summary>
    internal static Control ConPresa(Control pagina)
    {
        var presa = new Border { Height = 44, Background = Brushes.Transparent, VerticalAlignment = VerticalAlignment.Top };
        WindowDecorationProperties.SetElementRole(presa, WindowDecorationsElementRole.TitleBar);
        return new Panel { Children = { pagina, presa } };
    }

    Control PaginaPer(Pagina pagina) => pagina.Tipo switch
    {
        TipoPagina.Home => new VistaHome(app),
        TipoPagina.Cerca => new VistaCerca(app),
        TipoPagina.Libreria => new VistaLibreria(app),
        TipoPagina.Suono => new VistaSuono(app),
        TipoPagina.Playlist => new VistaRaccolta(app, TipoRaccolta.Playlist, pagina.Id!),
        TipoPagina.Album => new VistaRaccolta(app, TipoRaccolta.Album, pagina.Id!),
        TipoPagina.Artista => new VistaArtista(app, pagina.Id!),
        TipoPagina.Genere => new VistaGenere(app, pagina.Genere!),
        TipoPagina.Radio => new VistaRadio(app, pagina.Brano!),
        TipoPagina.Impostazioni => new VistaImpostazioni(app),
        TipoPagina.Amici => new VistaAmici(app),
        TipoPagina.Classifica => new VistaClassifica(app),
        TipoPagina.Profilo => new VistaProfilo(app),
        TipoPagina.Persona => new VistaPersona(app, pagina.Id!),
        TipoPagina.Stanze => new VistaStanze(app),
        TipoPagina.Stazioni => new VistaStazioni(app),
        _ => new InArrivo("Settings"),
    };
}

/// <summary>Una pagina non ancora costruita: dice cosa ci sarà.</summary>
public class InArrivo : UserControl
{
    public InArrivo(string titolo)
    {
        var pila = Pila(6, Testo(titolo, 21, Peso.Grassetto, stretto: -0.02), Testo("In the works", 13, Peso.Medio, "Inchiostro2"));
        foreach (var c in pila.Children) c.HorizontalAlignment = HorizontalAlignment.Center;
        pila.HorizontalAlignment = HorizontalAlignment.Center;
        pila.VerticalAlignment = VerticalAlignment.Center;
        Content = pila;
    }
}

/// <summary>La fila di icone a sinistra: le pagine, poi le playlist come copertine.</summary>
public sealed class Binario : UserControl
{
    readonly AppModel app;
    static readonly (Pagina Pagina, string Icona, string Etichetta)[] Voci =
    [
        (Pagina.Home, "house", "Home"), (Pagina.Cerca, "magnifyingglass", "Search"), (Pagina.Libreria, "rectangle.stack", "Library"),
        (Pagina.Amici, "person.2", "Friends"),
        // le stazioni: una radio vera, non le onde (quelle sono delle stanze)
        (Pagina.Stazioni, "radio", "Radio"),
        (Pagina.Classifica, "trophy", "Leaderboard"),
    ];

    public Binario(AppModel app)
    {
        this.app = app;
        Width = Tema.Binario;
        Disegna();
        this.Osserva(app, Disegna, nameof(AppModel.PaginaAperta), nameof(AppModel.TestoAperto), nameof(AppModel.Playlist));
    }

    void Disegna()
    {
        var alto = Pila(6);
        alto.HorizontalAlignment = HorizontalAlignment.Center;
        // lo spazio dei tre pulsanti della finestra
        alto.Children.Add(new Panel { Height = 44 });
        foreach (var (pagina, icona, etichetta) in Voci)
            alto.Children.Add(Voce(icona, etichetta, app.PaginaAperta == pagina && !app.TestoAperto, () => app.Vai(pagina)));
        alto.Children.Add(Filo(24).Margine(0, 6, 0, 6));

        // il fondo di ognuna sta dentro i suoi 44 punti: lo scorrimento non taglia niente
        var liste = Pila(0);
        foreach (var lista in app.Playlist)
            liste.Children.Add(PlaylistBinario(lista, app.PaginaAperta == Pagina.Playlist(lista.Id) && !app.TestoAperto));
        var scorre = new ScrollViewer { Content = liste, VerticalScrollBarVisibility = Avalonia.Controls.Primitives.ScrollBarVisibility.Hidden, Margin = new Thickness(0, 6, 0, 0) };
        var impostazioni = Voce("gearshape", "Settings", app.PaginaAperta == Pagina.Impostazioni && !app.TestoAperto, () => app.Vai(Pagina.Impostazioni));
        // sopra la barra del lettore
        impostazioni.Margin = new Thickness(0, 6, 0, Tema.LettoreAltezza + 12);
        var griglia = new Grid { RowDefinitions = new RowDefinitions("Auto,*,Auto"), HorizontalAlignment = HorizontalAlignment.Center };
        griglia.Children.Add(alto);
        Grid.SetRow(scorre, 1);
        griglia.Children.Add(scorre);
        Grid.SetRow(impostazioni, 2);
        griglia.Children.Add(impostazioni);
        Content = griglia;
    }

    /// <summary>
    /// Una playlist: la copertina, col piano dietro quando è aperta o sotto il puntatore, come le pagine sopra. Prima
    /// quella aperta aveva un filo chiaro attorno, bocciato da carpa.
    /// </summary>
    Button PlaylistBinario(PlaylistBreve lista, bool aperta)
    {
        // concentrico alla copertina: 10 + 4 di distanza
        var riquadro = new Border
        {
            Width = 44, Height = 44, CornerRadius = new CornerRadius(14), Padding = new Thickness(4), Background = Brushes.Transparent,
            Child = new Copertina(app.Rete, lista.Copertina, 10, pixel: 120),
        }.FondoMorbido();
        if (aperta) riquadro.Fondo("Piano");
        var b = Premi(riquadro, () => app.Vai(Pagina.Playlist(lista.Id)), lista.Nome);
        b.HorizontalAlignment = HorizontalAlignment.Center;
        if (!aperta)
        {
            b.PointerEntered += (_, _) => riquadro.Fondo("Piano");
            b.PointerExited += (_, _) => riquadro.Background = Brushes.Transparent;
        }
        return b;
    }

    static Button Voce(string icona, string etichetta, bool attiva, Action azione)
    {
        var simbolo = new Icona { Nome = icona, Misura = 15 }.Colore(Icona.ColoreProperty, attiva ? "Inchiostro" : "Inchiostro2");
        var riquadro = new Border { Width = 40, Height = 40, CornerRadius = new CornerRadius(12), Child = simbolo, Background = Brushes.Transparent }.FondoMorbido();
        if (attiva) riquadro.Fondo("Piano");
        var b = Premi(riquadro, azione, etichetta);
        b.HorizontalAlignment = HorizontalAlignment.Center;
        if (!attiva)
        {
            b.PointerEntered += (_, _) => riquadro.Fondo("Piano");
            b.PointerExited += (_, _) => riquadro.Background = Brushes.Transparent;
        }
        return b;
    }
}

/// <summary>In alto: indietro e avanti, il campo di ricerca al centro, il profilo a destra.</summary>
public sealed class BarraAlta : UserControl
{
    readonly AppModel app;
    readonly Panel sinistra = new();
    readonly Panel destra = new();
    readonly TextBox campo;

    public BarraAlta(AppModel app)
    {
        this.app = app;
        campo = new TextBox
        {
            Theme = Application.Current?.FindResource("CampoNudo") as Avalonia.Styling.ControlTheme,
            PlaceholderText = "Songs, artists, playlists, @friends", FontSize = 13, FontWeight = FontWeight.Medium, FontFamily = Tema.Jakarta,
            Text = app.Ricerca, VerticalAlignment = VerticalAlignment.Center,
            // il campo di testo del Mac ha un filo di margine suo prima del testo
            Margin = new Thickness(3, 0, 0, 0),
        };
        campo.Colore(TextBox.ForegroundProperty, "Inchiostro").Colore(TextBox.PlaceholderForegroundProperty, "Segnaposto").Colore(TextBox.CaretBrushProperty, "Inchiostro");
        campo.TextChanged += (_, _) => app.Ricerca = campo.Text ?? "";
        campo.KeyDown += (_, e) => { if (e.Key == Key.Enter) app.Vai(Pagina.Cerca); };
        var lente = new Icona { Nome = "magnifyingglass", Misura = 13, VerticalAlignment = VerticalAlignment.Center }.Colore(Icona.ColoreProperty, "Inchiostro3");
        var ricerca = new Border
        {
            Width = 420, Height = 38, CornerRadius = new CornerRadius(19), Padding = new Thickness(14, 0),
            HorizontalAlignment = HorizontalAlignment.Center, Child = FilaLarga(9, lente, campo.Allarga()),
        }.Fondo("Piano");
        sinistra.HorizontalAlignment = HorizontalAlignment.Left;
        destra.HorizontalAlignment = HorizontalAlignment.Right;
        // su Windows i tre pulsanti della finestra stanno in alto a destra: il profilo si sposta a sinistra di loro
        if (OperatingSystem.IsWindows()) destra.Margin = new Thickness(0, 0, 138, 0);
        var riga = new Panel { Children = { sinistra, ricerca, destra }, Margin = new Thickness(22, 14, 22, 8), Background = Brushes.Transparent };
        WindowDecorationProperties.SetElementRole(riga, WindowDecorationsElementRole.TitleBar);
        // la riga intera sposta la finestra, ma i controlli dentro devono restare cliccabili: senza il ruolo User Windows li
        // tratta come barra del titolo e il clic li salta (il profilo, indietro, avanti e la ricerca non rispondevano)
        foreach (var zona in new Control[] { sinistra, ricerca, destra })
            WindowDecorationProperties.SetElementRole(zona, WindowDecorationsElementRole.User);
        Content = riga;
        Disegna();
        this.Osserva(app, Disegna, nameof(AppModel.PuoIndietro), nameof(AppModel.PuoAvanti), nameof(AppModel.TestoAperto), nameof(AppModel.Profilo));
        this.Osserva(Aggiornamenti.Comune, Disegna, nameof(Aggiornamenti.Stato));
        this.Osserva(app, () => { if (campo.Text != app.Ricerca) campo.Text = app.Ricerca; }, nameof(AppModel.Ricerca));
    }

    void Disegna()
    {
        sinistra.Children.Clear();
        sinistra.Children.Add(Fila(8, Tondo("chevron.left", "Back", app.PuoIndietro || app.TestoAperto, app.Indietro),
                                      Tondo("chevron.right", "Forward", app.PuoAvanti, app.Avanti)).Allinea(v: VerticalAlignment.Center));
        var nome = Testo(app.Profilo?.Nome ?? "Profile", 13, Peso.Semi);
        nome.VerticalAlignment = VerticalAlignment.Center;
        var pillola = new Border
        {
            Height = 34, CornerRadius = new CornerRadius(17), Padding = new Thickness(3, 0, 12, 0),
            Child = Fila(8, new Avatar(app.Rete, app.Profilo?.Foto, app.Profilo?.Nome ?? "", 28, Tema.AccentoBase), nome),
        }.Fondo("Piano");
        destra.Children.Clear();
        var profilo = Premi(pillola, () => app.Vai(Pagina.Profilo), "Profile").Allinea(v: VerticalAlignment.Center);
        // la versione nuova è scaricata: si installa da sola al prossimo avvio, o subito da qui
        if (Aggiornamenti.Comune.Stato == Aggiornamenti.Fase.Pronto)
        {
            var aggiorna = new Pillola("Restart to update", Aggiornamenti.Comune.Riavvia) { VerticalAlignment = VerticalAlignment.Center };
            ToolTip.SetTip(aggiorna, $"{(global::App.Marchio.Nome)} {Aggiornamenti.Comune.VersioneNuova} is ready");
            destra.Children.Add(Fila(8, aggiorna, profilo));
        }
        else destra.Children.Add(profilo);
    }

    static Button Tondo(string icona, string etichetta, bool attivo, Action azione)
    {
        var simbolo = new Icona { Nome = icona, Misura = 12, Peso = PesoIcona.Semi, Opacity = attivo ? 1 : 0.6 }
            .Colore(Icona.ColoreProperty, attivo ? "Inchiostro2" : "Inchiostro3");
        var cerchio = new Border { Width = 28, Height = 28, CornerRadius = new CornerRadius(14), Child = simbolo }.Fondo("Piano");
        var b = Premi(cerchio, azione, etichetta);
        b.IsEnabled = attivo;
        return b;
    }
}
