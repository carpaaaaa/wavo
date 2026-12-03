// Traduzione di apps/mac/Sources/App/Viste/VistaTesto.swift.
using Avalonia;
using Avalonia.Animation;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using App.Design;
using App.Stato;
using static App.Design.Ui;

namespace App.Viste;

/// <summary>
/// Il brano in corso a tutta pagina: copertina grande a sinistra, testo che si accende parola per parola a destra.
/// Si apre dalla copertina del lettore, che diventa quella grande: parte dal suo posto nella barra e ci torna quando si
/// chiude, con la molla del Mac (<c>matchedGeometryEffect</c>); intanto sfondo, titolo e testo entrano in dissolvenza.
/// </summary>
/// <remarks>
/// Sta sopra la barra del lettore ma finisce dove la barra comincia: la copertina che vola ci passa sopra, i clic sulla
/// barra arrivano alla barra. Le parti si costruiscono una volta: un brano nuovo, il testo che arriva o che manca le
/// cambiano sul posto, senza rifare la pagina.
/// </remarks>
public sealed class VistaTesto : UserControl
{
    /// <summary>Il posto della copertina nella barra del lettore: da lì parte la copertina grande e lì torna.</summary>
    public static WeakReference<Control>? PostoNellaBarra { get; set; }

    const double RaggioGrande = 24, RaggioBarra = 8;

    readonly AppModel app;
    readonly Panel sfondo = new() { ClipToBounds = true, IsHitTestVisible = false };
    readonly Panel posto = new();
    readonly Canvas tela = new();
    readonly Panel disco = new();
    readonly Panel copertine = new();
    readonly Ombra ombra = new(RaggioGrande, "0 18 60 0 #59000000", 100);
    readonly StackPanel titoli;
    readonly TextBlock titolo, artista;
    readonly Panel righe = new();

    /// <summary>Dove sta la copertina adesso (anche a metà di un movimento) e il suo raggio.</summary>
    Rect discoOra;
    double raggioOra = RaggioGrande;
    Point titoliOra;
    IDisposable? corsa;
    /// <summary>Vero mentre la copertina vola: le misure nuove della finestra non la spostano di colpo.</summary>
    bool inVolo;
    bool aperta;
    string? branoFatto;
    bool? senzaTestoFatto;
    object? righeFatte;

    public bool Chiudendo { get; private set; }

    public VistaTesto(AppModel app)
    {
        this.app = app;
        ClipToBounds = false;
        disco.Children.Add(ombra);
        disco.Children.Add(copertine);
        disco.Cursor = new Cursor(StandardCursorType.Hand);
        disco.Background = Brushes.Transparent;
        disco.PointerPressed += (_, e) => { if (!Chiudendo) { app.TestoAperto = false; e.Handled = true; } };
        Avalonia.Automation.AutomationProperties.SetName(disco, "Close the current song");
        titolo = Testo("", 24, Peso.Grassetto, stretto: -0.02, righe: 2);
        artista = Testo("", 15, Peso.Medio, "Inchiostro2");
        titoli = Pila(3, titolo, artista);
        tela.Children.Add(disco);
        tela.Children.Add(titoli);
        posto.Children.Add(righe);
        posto.Children.Add(tela);
        Content = new Panel { Children = { sfondo, posto } };
        // finché la copertina non è partita tutto è trasparente: niente lampo della pagina piena prima del movimento
        sfondo.Opacity = 0;
        righe.Opacity = 0;
        titoli.Opacity = 0;
        disco.Opacity = 0;
        CambiaBrano();
        CambiaRighe(dissolvi: false);
        this.Osserva(app.Lettore, () => { CambiaBrano(); CambiaRighe(dissolvi: true); },
                     nameof(Lettore.Corrente), nameof(Lettore.SenzaTesto), nameof(Lettore.Righe), nameof(Lettore.TestoSemplice));
    }

    protected override void OnSizeChanged(SizeChangedEventArgs e)
    {
        base.OnSizeChanged(e);
        // a finestra che cambia misura la copertina segue subito; durante un volo arriva al posto nuovo da sola
        if (!inVolo) Disponi(anima: false);
    }

    // MARK: Aprire e chiudere

    /// <summary>Il posto della copertina della barra, in coordinate di questa vista; null se la barra non c'è.</summary>
    Rect? DallaBarra()
    {
        if (PostoNellaBarra?.TryGetTarget(out var posto) != true || posto is null || TopLevel.GetTopLevel(posto) is null) return null;
        if (posto.TranslatePoint(new Point(0, 0), this) is not { } p) return null;
        return new Rect(p, posto.Bounds.Size);
    }

    /// <summary>
    /// La copertina parte dalla barra e diventa grande; sfondo, titolo e testo entrano insieme. Va chiamato con la vista
    /// già nella finestra. Se si stava chiudendo, torna indietro da dov'è.
    /// </summary>
    public void Apri()
    {
        Chiudendo = false;
        IsHitTestVisible = true;
        // aspetta il primo giro di misure: senza, la vista non sa ancora quanto è grande né dove sta la barra
        Dispatcher.UIThread.Post(() =>
        {
            if (Chiudendo) return;
            var (arrivo, raggio, titoliArrivo) = Bersaglio();
            var partenza = aperta ? discoOra : DallaBarra() ?? Riduci(arrivo);
            var raggioPartenza = aperta ? raggioOra : RaggioBarra;
            var opacitaPartenza = aperta ? sfondo.Opacity : 0;
            aperta = true;
            disco.Opacity = 1;
            titoliOra = titoliArrivo;
            Vola(partenza, arrivo, raggioPartenza, raggio, t =>
            {
                var o = Math.Clamp(Movimento.Fra(opacitaPartenza, 1, t), 0, 1);
                sfondo.Opacity = righe.Opacity = titoli.Opacity = o;
                ombra.Opacity = o;
            });
        }, DispatcherPriority.Loaded);
    }

    /// <summary>
    /// La copertina torna nella barra e il resto sfuma; alla fine <paramref name="fatto"/> (la vista si può togliere).
    /// Senza la barra (non dovrebbe succedere) sfuma tutto sul posto.
    /// </summary>
    public void Chiudi(Action fatto)
    {
        if (Chiudendo) return;
        Chiudendo = true;
        IsHitTestVisible = false;
        var partenza = discoOra;
        var raggioPartenza = raggioOra;
        var opacitaPartenza = sfondo.Opacity;
        var barra = DallaBarra();
        var arrivo = barra ?? Riduci(discoOra);
        Vola(partenza, arrivo, raggioPartenza, barra is null ? raggioOra : RaggioBarra, t =>
        {
            var o = Math.Clamp(Movimento.Fra(opacitaPartenza, 0, t), 0, 1);
            sfondo.Opacity = righe.Opacity = titoli.Opacity = ombra.Opacity = o;
            if (barra is null) disco.Opacity = o;
        }, fatto);
    }

    /// <summary>Un posto poco più piccolo di quello dato, al centro: da dove parte la copertina se la barra non c'è.</summary>
    static Rect Riduci(Rect r) => new(r.Center.X - r.Width * 0.45, r.Center.Y - r.Height * 0.45, r.Width * 0.9, r.Height * 0.9);

    void Vola(Rect da, Rect a, double raggioDa, double raggioA, Action<double> insieme, Action? fine = null)
    {
        corsa?.Dispose();
        inVolo = true;
        corsa = Movimento.Corri(this, Movimento.TempoMolla, Movimento.Molla, t =>
        {
            Metti(Movimento.Fra(da, a, t), Math.Max(0, Movimento.Fra(raggioDa, raggioA, t)));
            insieme(t);
        }, () =>
        {
            inVolo = false;
            fine?.Invoke();
        });
    }

    void Metti(Rect r, double raggio)
    {
        discoOra = r;
        raggioOra = raggio;
        Canvas.SetLeft(disco, r.X);
        Canvas.SetTop(disco, r.Y);
        disco.Width = r.Width;
        disco.Height = r.Height;
        // le copertine stanno a coppie (piccola sotto, grande sopra) e durante un cambio di brano due coppie insieme
        foreach (var coppia in copertine.Children.OfType<Panel>())
            foreach (var c in coppia.Children.OfType<Copertina>()) c.CornerRadius = new CornerRadius(raggio);
        Canvas.SetLeft(titoli, titoliOra.X);
        Canvas.SetTop(titoli, titoliOra.Y);
    }

    // MARK: Le misure

    /// <summary>
    /// Dove va la copertina, col suo raggio, e dove va il titolo. Col testo la copertina prende l'altezza che c'è e il
    /// testo sta a destra; senza, sta al centro e più grande (le misure del Mac, che contano anche la barra del lettore).
    /// </summary>
    (Rect Disco, double Raggio, Point Titoli) Bersaglio()
    {
        var w = Bounds.Width;
        var h = Bounds.Height;
        var senzaTesto = app.Lettore.SenzaTesto;
        var lato = senzaTesto
            ? Math.Max(160, Math.Min(Math.Min(h - 120, w * 0.62), 720))
            : Math.Max(120, Math.Min(Math.Min(h - 186, w * 0.40), 520));
        titoli.Width = lato;
        titolo.TextAlignment = artista.TextAlignment = senzaTesto ? TextAlignment.Center : TextAlignment.Left;
        titoli.Measure(new Size(lato, double.PositiveInfinity));
        var spazio = senzaTesto ? 22 : 18;
        var alto = lato + spazio + titoli.DesiredSize.Height;
        var x = senzaTesto ? (w - lato) / 2 : 56;
        var y = Math.Max(0, (h - alto) / 2);
        righe.Margin = new Thickness(56 + lato + 72, 60, 48, 20);
        return (new Rect(x, y, lato, lato), RaggioGrande, new Point(x, y + lato + spazio));
    }

    void Disponi(bool anima)
    {
        if (!aperta || Chiudendo || Bounds.Width <= 0) return;
        var (arrivo, raggio, titoliArrivo) = Bersaglio();
        if (!anima)
        {
            corsa?.Dispose();
            inVolo = false;
            titoliOra = titoliArrivo;
            Metti(arrivo, raggio);
            return;
        }
        var titoliDa = titoliOra;
        var da = discoOra;
        Vola(da, arrivo, raggioOra, raggio, t =>
        {
            titoliOra = new Point(Movimento.Fra(titoliDa.X, titoliArrivo.X, t), Movimento.Fra(titoliDa.Y, titoliArrivo.Y, t));
            Canvas.SetLeft(titoli, titoliOra.X);
            Canvas.SetTop(titoli, titoliOra.Y);
        });
    }

    // MARK: Le parti

    void CambiaBrano()
    {
        var brano = app.Lettore.Corrente;
        if (brano?.Key == branoFatto && copertine.Children.Count > 0) return;
        branoFatto = brano?.Key;
        titolo.Text = brano?.Title ?? "";
        artista.Text = brano?.ArtistLine ?? "";
        // la copertina piccola della barra (già letta) sotto, quella grande sopra appena arriva: nel volo non c'è mai il buco
        var nuova = new Panel();
        if (brano?.Artwork is { } figura && app.Rete.ImmaginePronta(figura, 160) is not null)
            nuova.Children.Add(new Copertina(app.Rete, figura, raggioOra, pixel: 160));
        nuova.Children.Add(new Copertina(app.Rete, brano?.Artwork, raggioOra, pixel: 1100));
        Movimento.Dissolvi(copertine, nuova);
        RifaiSfondo(brano?.Artwork);
        // il titolo nuovo può avere un'altra altezza: copertina e titolo vanno al loro posto
        if (aperta) Disponi(anima: true);
    }

    void RifaiSfondo(Uri? figura)
    {
        // il colore del disco, sfocato, dietro a tutto. La sfocatura (grande) si calcola una volta e resta in memoria come
        // immagine: le righe che scorrono sopra e le dissolvenze non la fanno rifare a ogni fotogramma
        var strato = new Panel { IsHitTestVisible = false, CacheMode = new BitmapCache() };
        strato.Children.Add(new Border().Fondo("Fondo"));
        if (figura is not null)
        {
            var scuro = ActualThemeVariant == Avalonia.Styling.ThemeVariant.Dark;
            strato.Children.Add(new Copertina(app.Rete, figura, 0, pixel: 400)
            {
                RenderTransform = new ScaleTransform(1.4, 1.4), Opacity = scuro ? 0.5 : 0.42, Effect = new BlurEffect { Radius = 140 },
            });
        }
        Movimento.Dissolvi(sfondo, strato, 0.35);
    }

    void CambiaRighe(bool dissolvi)
    {
        var lettore = app.Lettore;
        // la stessa lista di righe (o lo stesso testo semplice) non si rifà: il testo che arriva o cambia sì
        object chiave = lettore.Righe.Count > 0 ? lettore.Righe : (object?)lettore.TestoSemplice ?? lettore.SenzaTesto;
        var senzaTesto = lettore.SenzaTesto;
        var cambiaForma = senzaTestoFatto is { } prima && prima != senzaTesto;
        if (ReferenceEquals(chiave, righeFatte) && senzaTestoFatto == senzaTesto) return;
        righeFatte = chiave;
        senzaTestoFatto = senzaTesto;
        Control nuove = senzaTesto ? new Panel() : new RigheTesto(lettore);
        if (dissolvi) Movimento.Dissolvi(righe, nuove, 0.3);
        else { righe.Children.Clear(); righe.Children.Add(nuove); }
        // senza testo la copertina va al centro e cresce, col testo torna a sinistra: con la molla, come sul Mac
        if (cambiaForma) Disponi(anima: true);
    }
}

/// <summary>Le righe del testo. Quella in corso è piena e le sue parole si riempiono da sinistra a tempo; le altre sono tenui.</summary>
public sealed class RigheTesto : UserControl
{
    readonly Lettore lettore;
    readonly StackPanel colonna = new() { Spacing = 18 };
    readonly TranslateTransform spostamento = new();
    readonly List<(RigaATempo Riga, RigaTesto Vista)> viste = [];
    /// <summary>Lo scorrimento delle righe: la molla del Mac per il testo (<c>spring(response: 0.7, dampingFraction: 0.9)</c>).</summary>
    static readonly Molla MollaTesto = new(0.7, 0.9);
    bool attaccata;
    double? bersaglioY;

    public RigheTesto(Lettore lettore)
    {
        this.lettore = lettore;
        ClipToBounds = true;
        if (lettore.Righe.Count == 0 && lettore.TestoSemplice is { } semplice)
        {
            // il testo c'è ma senza tempi: si legge e si scorre a mano
            var t = Testo(semplice, 20, Peso.Semi, stretto: -0.01, righe: int.MaxValue);
            t.LineHeight = 20 * 1.26 + 8;
            t.Opacity = 0.8;
            Content = new ScrollViewer { Content = t.Margine(0, 60, 0, 60), VerticalScrollBarVisibility = Avalonia.Controls.Primitives.ScrollBarVisibility.Hidden };
            return;
        }
        if (lettore.Righe.Count == 0)
        {
            var t = Testo("No lyrics for this song yet", 15, Peso.Medio, "Inchiostro2");
            t.HorizontalAlignment = HorizontalAlignment.Center;
            t.VerticalAlignment = VerticalAlignment.Center;
            Content = t;
            return;
        }
        foreach (var riga in lettore.Righe)
        {
            var vista = new RigaTesto(riga);
            vista.PointerPressed += (_, _) => lettore.CercaRigaChe(riga.Inizio);
            viste.Add((riga, vista));
            colonna.Children.Add(vista);
        }
        colonna.RenderTransform = spostamento;
        colonna.VerticalAlignment = VerticalAlignment.Top;
        var maschera = new LinearGradientBrush
        {
            StartPoint = new RelativePoint(0, 0, RelativeUnit.Relative), EndPoint = new RelativePoint(0, 1, RelativeUnit.Relative),
            GradientStops = { new GradientStop(Colors.Transparent, 0), new GradientStop(Colors.Black, 0.2), new GradientStop(Colors.Black, 0.78), new GradientStop(Colors.Transparent, 1) },
        };
        // la correzione del tempo del testo: in basso a sinistra, compare passando sopra il testo o quando è già spostato
        var regola = new RegolaTempo(lettore) { HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Bottom, Margin = new Thickness(0, 0, 0, 8) };
        var testo = new Panel { Children = { colonna }, OpacityMask = maschera, Background = Brushes.Transparent };
        var tutto = new Panel { Background = Brushes.Transparent, Children = { testo, regola } };
        tutto.PointerEntered += (_, _) => regola.Sopra = true;
        tutto.PointerExited += (_, _) => regola.Sopra = false;
        Content = tutto;
        // le parole si riempiono a ogni fotogramma dello schermo (TimelineView(.animation) sul Mac), non a scatti di un timer
        AttachedToVisualTree += (_, _) => { attaccata = true; TopLevel.GetTopLevel(this)?.RequestAnimationFrame(Fotogramma); };
        DetachedFromVisualTree += (_, _) => attaccata = false;
    }

    void Fotogramma(TimeSpan _)
    {
        if (!attaccata) return;
        Aggiorna();
        TopLevel.GetTopLevel(this)?.RequestAnimationFrame(Fotogramma);
    }

    int ultima = int.MinValue;

    void Aggiorna()
    {
        if (viste.Count == 0) return;
        var adesso = lettore.PosizioneTesto();
        var corrente = Indice(lettore.Righe, adesso);
        for (var i = 0; i < viste.Count; i++)
        {
            var (riga, vista) = viste[i];
            var fase = riga.Id == corrente ? RigaTesto.Fase.Accesa : riga.Id < corrente ? RigaTesto.Fase.Passata : RigaTesto.Fase.Futura;
            // la sfocatura leggera delle righe che verranno solo su quelle in vista: decine di sfocature costano a ogni fotogramma
            vista.Stato(fase, adesso, vicina: riga.Id - corrente <= 8);
        }
        // la riga in corso sta a poco più di un terzo dell'altezza, come `scrollPosition(anchor: 0.36)`
        var inVista = Math.Max(0, corrente);
        var bersaglio = viste.FirstOrDefault(v => v.Riga.Id == inVista).Vista;
        if (bersaglio is null || Bounds.Height <= 0 || bersaglio.Bounds.Height <= 0) return;
        var y = Math.Round(0.36 * Bounds.Height - (bersaglio.Bounds.Y + 0.36 * bersaglio.Bounds.Height));
        // il bersaglio, non il valore di adesso: durante la molla il valore corre, e ridarlo ogni fotogramma la ripartiva
        if (bersaglioY is { } prima && Math.Abs(prima - y) < 0.5) return;
        bersaglioY = y;
        if (ultima == int.MinValue || Movimento.Fermo)
        {
            // la prima volta si va lì e basta
            spostamento.Y = y;
            ultima = inVista;
            colonna.Transitions = null;
            spostamento.Transitions = [new DoubleTransition { Property = TranslateTransform.YProperty, Duration = MollaTesto.Durata, Easing = MollaTesto }];
            if (Movimento.Fermo) spostamento.Transitions = null;
            return;
        }
        spostamento.Y = y;
        ultima = inVista;
    }

    /// <summary>La riga in corso a un certo istante (-1 prima di tutto); parte un filo prima, come si legge cantando.</summary>
    public static int Indice(IReadOnlyList<RigaATempo> righe, double tempo, double anticipo = 0.12)
    {
        var trovato = -1;
        foreach (var riga in righe)
        {
            if (tempo >= riga.Inizio - anticipo) trovato = riga.Id; else break;
        }
        return trovato;
    }
}

/// <summary>Una riga del testo: le parole una dopo l'altra, a capo quando non c'è più posto.</summary>
public sealed class RigaTesto : WrapPanel
{
    public enum Fase { Passata, Futura, Accesa }

    readonly RigaATempo riga;
    readonly List<ParolaTesto> parole = [];

    public RigaTesto(RigaATempo riga)
    {
        this.riga = riga;
        ItemSpacing = 9;
        LineSpacing = 2;
        Background = Brushes.Transparent;
        Cursor = new Cursor(StandardCursorType.Hand);
        foreach (var p in riga.Parole) { var v = new ParolaTesto(p.Testo); parole.Add(v); Children.Add(v); }
        // `.animation(.easeOut(duration: 0.45), value: opacita)`
        Transitions = [new DoubleTransition { Property = OpacityProperty, Duration = TimeSpan.FromSeconds(0.45), Easing = Movimento.CurvaBreve }];
        Opacity = 0.22;
        Avalonia.Automation.AutomationProperties.SetName(this, string.Join(" ", riga.Parole.Select(p => p.Testo)));
    }

    Fase? fatta;
    bool? sfocata;

    public void Stato(Fase fase, double adesso, bool vicina = true)
    {
        if (fatta != fase)
        {
            fatta = fase;
            Opacity = fase switch { Fase.Accesa => 1, Fase.Passata => 0.36, _ => 0.22 };
        }
        var sfoca = fase == Fase.Futura && vicina;
        if (sfocata != sfoca)
        {
            sfocata = sfoca;
            Effect = sfoca ? new BlurEffect { Radius = 0.8 } : null;
            // sfocata scorre con le altre senza cambiare: resta un'immagine, la sfocatura non si rifà a ogni fotogramma
            CacheMode = sfoca ? new BitmapCache() : null;
        }
        for (var i = 0; i < parole.Count; i++)
        {
            var p = riga.Parole[i];
            double pieno = 1;
            if (fase == Fase.Accesa)
                pieno = p.Fine > p.Inizio ? Math.Clamp((adesso - p.Inizio) / (p.Fine - p.Inizio), 0, 1) : adesso >= p.Inizio ? 1 : 0;
            parole[i].Pieno = pieno;
        }
    }
}

/// <summary>Una parola: sotto tenue, sopra piena, scoperta da sinistra quanto dice <see cref="Pieno"/>.</summary>
public sealed class ParolaTesto : Panel
{
    readonly TextBlock sotto, sopra;
    double pieno = 1;

    public ParolaTesto(string testo)
    {
        sotto = Testo(testo, 34, Peso.Grassetto, stretto: -0.025);
        sopra = Testo(testo, 34, Peso.Grassetto, stretto: -0.025);
        Children.Add(sotto);
        Children.Add(sopra);
        Pieno = 1;
    }

    public double Pieno
    {
        get => pieno;
        set
        {
            if (Math.Abs(pieno - value) < 0.001 && sopra.IsVisible == (value > 0 && value < 1)) return;
            pieno = value;
            sotto.Opacity = pieno >= 1 ? 1 : 0.5;
            sopra.IsVisible = pieno > 0 && pieno < 1;
            // solo il ritaglio cambia: niente nuove misure a ogni fotogramma
            if (Bounds.Width > 0) sopra.Clip = new RectangleGeometry(new Rect(0, 0, Bounds.Width * pieno, Bounds.Height));
            else InvalidateArrange();
        }
    }

    protected override Size ArrangeOverride(Size finale)
    {
        var r = base.ArrangeOverride(finale);
        sopra.Clip = new RectangleGeometry(new Rect(0, 0, finale.Width * pieno, finale.Height));
        return r;
    }
}

/// <summary>
/// La correzione del tempo del testo per il brano in corso (<c>RegolaTempo</c> del Mac): compare passando sopra il testo,
/// o quando è già spostato. Un decimo di secondo per volta; il valore resta ricordato per quel brano.
/// </summary>
public sealed class RegolaTempo : UserControl
{
    readonly Lettore lettore;
    readonly TextBlock etichetta;
    bool sopra;

    public RegolaTempo(Lettore lettore)
    {
        this.lettore = lettore;
        etichetta = Testo("", 12, Peso.Semi, "Inchiostro2").Cifre();
        etichetta.MinWidth = 86;
        etichetta.TextAlignment = TextAlignment.Center;
        etichetta.VerticalAlignment = VerticalAlignment.Center;
        var azzera = Premi(new Panel { Background = Brushes.Transparent, Children = { etichetta } }, () => lettore.SpostaTesto(0), "Lyrics timing");
        ToolTip.SetTip(azzera, "Click to reset");
        var fila = Fila(2,
            new PulsanteIcona("minus", "Lyrics later", () => lettore.SpostaTesto(-100), 11, 26),
            azzera,
            new PulsanteIcona("plus", "Lyrics earlier", () => lettore.SpostaTesto(100), 11, 26));
        foreach (var c in fila.Children) c.VerticalAlignment = VerticalAlignment.Center;
        var capsula = new Border { Height = 32, CornerRadius = new CornerRadius(16), Padding = new Thickness(4, 0), Child = fila };
        capsula.Bind(Border.BackgroundProperty, capsula.GetResourceObservable("Piano", v => v is ISolidColorBrush b ? new SolidColorBrush(b.Color, 0.9) : v));
        Content = capsula;
        this.Morbido();
        Aggiorna();
        this.Osserva(lettore, Aggiorna, nameof(Lettore.ScartoUtenteMs));
    }

    public bool Sopra
    {
        get => sopra;
        set { sopra = value; Aggiorna(); }
    }

    void Aggiorna()
    {
        var ms = lettore.ScartoUtenteMs;
        etichetta.Text = ms == 0 ? "Lyrics timing" : FormattableString.Invariant($"{(ms > 0 ? "+" : "−")}{Math.Abs(ms) / 1000.0:0.0} s");
        etichetta.Colore(TextBlock.ForegroundProperty, ms == 0 ? "Inchiostro2" : "Inchiostro");
        var visibile = sopra || ms != 0;
        Opacity = visibile ? 1 : 0;
        IsHitTestVisible = visibile;
    }
}
