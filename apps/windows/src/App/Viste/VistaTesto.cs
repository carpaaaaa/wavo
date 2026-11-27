// Traduzione di apps/mac/Sources/App/Viste/VistaTesto.swift.
using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using App.Design;
using App.Stato;
using static App.Design.Ui;

namespace App.Viste;

/// <summary>
/// Il brano in corso a tutta pagina: copertina grande a sinistra, testo che si accende parola per parola a destra.
/// Si apre dalla copertina del lettore.
/// </summary>
public sealed class VistaTesto : UserControl
{
    readonly AppModel app;
    readonly Panel sfondo = new() { ClipToBounds = true };
    readonly Panel posto = new();
    Size misura;

    public VistaTesto(AppModel app)
    {
        this.app = app;
        ClipToBounds = true;
        Content = new Panel { Children = { sfondo, posto } };
        Disegna();
        this.Osserva(app.Lettore, Disegna, nameof(Lettore.Corrente), nameof(Lettore.SenzaTesto), nameof(Lettore.Righe), nameof(Lettore.TestoSemplice));
    }

    protected override void OnSizeChanged(SizeChangedEventArgs e)
    {
        base.OnSizeChanged(e);
        misura = e.NewSize;
        Disegna();
    }

    void Disegna()
    {
        var lettore = app.Lettore;
        var brano = lettore.Corrente;
        // il colore del disco, sfocato, dietro a tutto
        sfondo.Children.Clear();
        sfondo.Children.Add(new Border().Fondo("Fondo"));
        if (brano?.Artwork is { } figura)
        {
            var scuro = ActualThemeVariant == Avalonia.Styling.ThemeVariant.Dark;
            var copertina = new Copertina(app.Rete, figura, 0, pixel: 400)
            {
                RenderTransform = new ScaleTransform(1.4, 1.4), Opacity = scuro ? 0.5 : 0.42, Effect = new BlurEffect { Radius = 140 },
            };
            sfondo.Children.Add(copertina);
        }
        if (misura.Width <= 0) return;

        // senza testo (a ricerca finita) la copertina sta al centro e più grande
        var senzaTesto = lettore.SenzaTesto;
        var lato = senzaTesto
            ? Math.Max(160, Math.Min(Math.Min(misura.Height - Tema.LettoreAltezza - 120, misura.Width * 0.62), 720))
            : Math.Min(Math.Min(misura.Height - 250 - 8, misura.Width * 0.40), 520);
        var disco = new Copertina(app.Rete, brano?.Artwork, 24, pixel: 1100) { Cursor = new Avalonia.Input.Cursor(Avalonia.Input.StandardCursorType.Hand) };
        disco.PointerPressed += (_, _) => app.TestoAperto = false;
        // l'ombra sta sotto, a parte: la copertina ritaglia i suoi angoli e taglierebbe anche l'ombra
        var copertinaGrande = new Panel { Width = lato, Height = lato, Children = { new Ombra(24, "0 18 60 0 #59000000", 100), disco } };
        var titolo = Testo(brano?.Title ?? "", 24, Peso.Grassetto, stretto: -0.02, righe: 2);
        var artista = Testo(brano?.ArtistLine ?? "", 15, Peso.Medio, "Inchiostro2");
        if (senzaTesto) { titolo.TextAlignment = artista.TextAlignment = TextAlignment.Center; }
        var righeTitolo = Pila(3, titolo, artista);
        righeTitolo.Width = lato;
        var colonna = Pila(senzaTesto ? 22 : 18, copertinaGrande, righeTitolo);
        colonna.VerticalAlignment = VerticalAlignment.Center;
        colonna.Margin = new Thickness(senzaTesto ? 0 : 56, 0, 0, Tema.LettoreAltezza);
        colonna.HorizontalAlignment = senzaTesto ? HorizontalAlignment.Center : HorizontalAlignment.Left;

        posto.Children.Clear();
        if (senzaTesto) { posto.Children.Add(colonna); return; }
        var righe = new RigheTesto(lettore) { Margin = new Thickness(72, 60, 48, Tema.LettoreAltezza + 20) };
        var griglia = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*") };
        griglia.Children.Add(colonna);
        Grid.SetColumn(righe, 1);
        griglia.Children.Add(righe);
        posto.Children.Add(griglia);
    }
}

/// <summary>Le righe del testo. Quella in corso è piena e le sue parole si riempiono da sinistra a tempo; le altre sono tenui.</summary>
public sealed class RigheTesto : UserControl
{
    readonly Lettore lettore;
    readonly StackPanel colonna = new() { Spacing = 18 };
    readonly TranslateTransform spostamento = new();
    readonly List<(RigaATempo Riga, RigaTesto Vista)> viste = [];
    readonly DispatcherTimer orologio;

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
            orologio = new DispatcherTimer();
            return;
        }
        if (lettore.Righe.Count == 0)
        {
            var t = Testo("No lyrics for this song yet", 15, Peso.Medio, "Inchiostro2");
            t.HorizontalAlignment = HorizontalAlignment.Center;
            t.VerticalAlignment = VerticalAlignment.Center;
            Content = t;
            orologio = new DispatcherTimer();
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
        colonna.Transitions = [new Avalonia.Animation.DoubleTransition { Property = TranslateTransform.YProperty, Duration = TimeSpan.FromSeconds(0.6), Easing = new Avalonia.Animation.Easings.CubicEaseOut() }];
        var maschera = new LinearGradientBrush
        {
            StartPoint = new RelativePoint(0, 0, RelativeUnit.Relative), EndPoint = new RelativePoint(0, 1, RelativeUnit.Relative),
            GradientStops = { new GradientStop(Colors.Transparent, 0), new GradientStop(Colors.Black, 0.2), new GradientStop(Colors.Black, 0.78), new GradientStop(Colors.Transparent, 1) },
        };
        Content = new Panel { Children = { colonna }, OpacityMask = maschera, Background = Brushes.Transparent };
        orologio = new DispatcherTimer(TimeSpan.FromMilliseconds(1000 / 30.0), DispatcherPriority.Render, (_, _) => Aggiorna());
        AttachedToVisualTree += (_, _) => orologio.Start();
        DetachedFromVisualTree += (_, _) => orologio.Stop();
        colonna.LayoutUpdated += (_, _) => Aggiorna();
    }

    int ultima = int.MinValue;

    void Aggiorna()
    {
        if (viste.Count == 0) return;
        var adesso = lettore.PosizioneTesto();
        var corrente = Indice(lettore.Righe, adesso);
        foreach (var (riga, vista) in viste)
            vista.Stato(riga.Id == corrente ? RigaTesto.Fase.Accesa : riga.Id < corrente ? RigaTesto.Fase.Passata : RigaTesto.Fase.Futura, adesso);
        // la riga in corso sta a poco più di un terzo dell'altezza, come `scrollPosition(anchor: 0.36)`
        var inVista = Math.Max(0, corrente);
        var bersaglio = viste.FirstOrDefault(v => v.Riga.Id == inVista).Vista;
        if (bersaglio is null || Bounds.Height <= 0) return;
        var y = 0.36 * Bounds.Height - (bersaglio.Bounds.Y + 0.36 * bersaglio.Bounds.Height);
        if (ultima == int.MinValue) colonna.Transitions = null;
        if (Math.Abs(spostamento.Y - y) > 0.5) spostamento.Y = y;
        if (ultima == int.MinValue) Dispatcher.UIThread.Post(() => colonna.Transitions = [new Avalonia.Animation.DoubleTransition { Property = TranslateTransform.YProperty, Duration = TimeSpan.FromSeconds(0.6), Easing = new Avalonia.Animation.Easings.CubicEaseOut() }]);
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
        Cursor = new Avalonia.Input.Cursor(Avalonia.Input.StandardCursorType.Hand);
        foreach (var p in riga.Parole) { var v = new ParolaTesto(p.Testo); parole.Add(v); Children.Add(v); }
        Transitions = [new Avalonia.Animation.DoubleTransition { Property = OpacityProperty, Duration = TimeSpan.FromSeconds(0.45) }];
        Avalonia.Automation.AutomationProperties.SetName(this, string.Join(" ", riga.Parole.Select(p => p.Testo)));
    }

    Fase? fatta;

    public void Stato(Fase fase, double adesso)
    {
        if (fatta != fase)
        {
            fatta = fase;
            Opacity = fase switch { Fase.Accesa => 1, Fase.Passata => 0.36, _ => 0.22 };
            Effect = fase == Fase.Futura ? new BlurEffect { Radius = 0.8 } : null;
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
            InvalidateArrange();
        }
    }

    protected override Size ArrangeOverride(Size finale)
    {
        var r = base.ArrangeOverride(finale);
        sopra.Clip = new RectangleGeometry(new Rect(0, 0, finale.Width * pieno, finale.Height));
        return r;
    }
}
