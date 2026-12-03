// Traduzione di apps/mac/Sources/App/Design/Componenti.swift e dei pezzi comuni di Viste/PezziCatalogo.swift.
using System.Text.RegularExpressions;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Shapes;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using App.Stato;
using static App.Design.Ui;

namespace App.Design;

public static class Indirizzi
{
    static readonly Regex Misura = new(@"/\d+x\d+-", RegexOptions.Compiled);

    /// <summary>
    /// Le copertine del catalogo esistono in più misure, scritte nell'indirizzo: a una riga basta quella piccola.
    /// Un indirizzo fatto in altro modo (o che non è https: un file scelto qui, per esempio) torna com'è; se si apre lo
    /// decide <see cref="Rete.SiApre"/>.
    /// </summary>
    public static Uri Ridotta(this Uri url, int lato)
    {
        if (!PlayerCore.RemoteAddress.IsAllowed(url)) return url;
        var testo = url.ToString();
        var m = Misura.Match(testo);
        return m.Success && Uri.TryCreate(testo.Remove(m.Index, m.Length).Insert(m.Index, $"/{lato}x{lato}-"), UriKind.Absolute, out var u) ? u : url;
    }
}

/// <summary>
/// Una copertina (o una foto) presa dalla rete, ritagliata con gli angoli del disegno. Finché non arriva c'è il piano;
/// senza immagine, con <c>nota</c>, una nota sul piano (<c>CopertinaViva</c> sul Mac).
/// </summary>
public sealed class Copertina : Border
{
    readonly Image figura = new() { Stretch = Stretch.UniformToFill, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
    readonly bool tonda;

    public Copertina(Rete rete, Uri? url, double raggio = Tema.RaggioCopertina, bool tonda = false, bool nota = false, int pixel = 500)
    {
        this.tonda = tonda;
        ClipToBounds = true;
        CornerRadius = new CornerRadius(raggio);
        this.Fondo("Piano");
        if (url is null)
        {
            if (nota) Child = new Icona { Nome = "music.note", Misura = 15 }.Colore(Icona.ColoreProperty, "Inchiostro3");
            return;
        }
        Child = figura;
        // già letta: subito, senza dissolvenza (la vista che si ridisegna non deve lampeggiare)
        if (rete.ImmaginePronta(url, pixel) is { } pronta)
        {
            figura.Source = pronta;
            return;
        }
        // appena arriva entra con la dissolvenza breve, come `AsyncImage(transaction: Tema.breve)` sul Mac
        figura.Opacity = 0;
        figura.Morbido();
        Lavori.Avvia(async () =>
        {
            var immagine = await rete.Immagine(url, pixel);
            if (immagine is not null) await Dispatcher.UIThread.InvokeAsync(() => { figura.Source = immagine; figura.Opacity = 1; });
        });
    }

    protected override void OnSizeChanged(SizeChangedEventArgs e)
    {
        base.OnSizeChanged(e);
        if (tonda) CornerRadius = new CornerRadius(Math.Min(e.NewSize.Width, e.NewSize.Height) / 2);
    }
}

/// <summary>Un quadrato: largo quanto lo spazio che gli danno, alto uguale (<c>aspectRatio(1)</c>).</summary>
public sealed class Quadrato : Decorator
{
    public Quadrato(Control figlio) { Child = figlio; }

    protected override Size MeasureOverride(Size disponibile)
    {
        var lato = double.IsFinite(disponibile.Width) ? disponibile.Width : double.IsFinite(disponibile.Height) ? disponibile.Height : 0;
        Child?.Measure(new Size(lato, lato));
        return new Size(lato, lato);
    }

    protected override Size ArrangeOverride(Size finale)
    {
        var lato = Math.Min(finale.Width, finale.Height);
        Child?.Arrange(new Rect((finale.Width - lato) / 2, 0, lato, lato));
        return new Size(finale.Width, lato);
    }
}

/// <summary>Un pulsante fatto di sola icona, con un'area comoda da premere e un'etichetta per chi non vede.</summary>
public sealed class PulsanteIcona : Button
{
    public Icona Simbolo { get; }

    public PulsanteIcona(string nome, string etichetta, Action azione, double misura = 14, double lato = 28, string colore = "Inchiostro2",
                         PesoIcona peso = PesoIcona.Medio)
    {
        Simbolo = new Icona { Nome = nome, Misura = misura, Peso = peso, Opacity = 0.86 }.Colore(Icona.ColoreProperty, colore).Morbido();
        Content = new Panel { Width = lato, Height = lato, Background = Brushes.Transparent, Children = { Simbolo } };
        Click += (_, _) => azione();
        Avalonia.Automation.AutomationProperties.SetName(this, etichetta);
        ToolTip.SetTip(this, etichetta);
        PointerEntered += (_, _) => Simbolo.Opacity = 1;
        PointerExited += (_, _) => Simbolo.Opacity = 0.86;
    }

    public void ColoreSimbolo(string chiave) => Simbolo.Colore(Icona.ColoreProperty, chiave);
}

/// <summary>Il pulsante pieno, a pillola: accento con il testo che gli sta sopra, oppure quieto sul piano rialzato.</summary>
public sealed class Pillola : Button
{
    public Pillola(string titolo, Action azione, bool quieta = false)
    {
        var testo = Testo(titolo, 12.5, Peso.Grassetto, quieta ? "Inchiostro" : "SopraAccento");
        testo.VerticalAlignment = VerticalAlignment.Center;
        var fondo = new Border { Height = 32, Padding = new Thickness(16, 0), CornerRadius = new CornerRadius(16), Child = testo }
            .Fondo(quieta ? "Piano" : "Accento");
        Content = fondo;
        HorizontalAlignment = HorizontalAlignment.Center;
        Click += (_, _) => azione();
    }
}

/// <summary>La rotellina d'attesa, disegnata da noi: un arco che gira.</summary>
public sealed class Rotella : Control
{
    readonly string colore;
    readonly double spessore;
    DispatcherTimer? orologio;
    double gradi;

    public Rotella(string colore, double lato = 16, double spessore = 2)
    {
        this.colore = colore;
        this.spessore = spessore;
        Width = lato; Height = lato;
        AttachedToVisualTree += (_, _) =>
        {
            orologio = new DispatcherTimer(TimeSpan.FromMilliseconds(1000 / 60.0), DispatcherPriority.Render, (_, _) =>
            {
                gradi = (gradi + 400 / 60.0) % 360;
                InvalidateVisual();
            });
            orologio.Start();
        };
        DetachedFromVisualTree += (_, _) => orologio?.Stop();
    }

    public override void Render(DrawingContext context)
    {
        var pennello = this.Pennello(colore) ?? Brushes.Gray;
        var r = Math.Min(Bounds.Width, Bounds.Height) / 2 - spessore / 2;
        var centro = new Point(Bounds.Width / 2, Bounds.Height / 2);
        // da 0,1 a 0,8 del giro, come `trim(from:to:)`
        var inizio = (gradi + 36) * Math.PI / 180;
        var fine = (gradi + 288) * Math.PI / 180;
        var g = new StreamGeometry();
        using (var c = g.Open())
        {
            c.BeginFigure(new Point(centro.X + r * Math.Cos(inizio), centro.Y + r * Math.Sin(inizio)), false);
            c.ArcTo(new Point(centro.X + r * Math.Cos(fine), centro.Y + r * Math.Sin(fine)), new Size(r, r), 0, true, SweepDirection.Clockwise);
            c.EndFigure(false);
        }
        context.DrawGeometry(null, new Pen(pennello, spessore, lineCap: PenLineCap.Round), g);
    }
}

/// <summary>Le tre barrette di «sta suonando». Ferme se la musica è in pausa.</summary>
public sealed class Barre : Control
{
    readonly bool attive;
    readonly string colore;
    DispatcherTimer? orologio;
    static readonly double[] Ferme = [0.5, 0.9, 0.65];

    public Barre(bool attive, string colore)
    {
        this.attive = attive;
        this.colore = colore;
        Width = 2.5 * 3 + 2 * 2;
        Height = 11;
        AttachedToVisualTree += (_, _) =>
        {
            if (!this.attive) return;
            orologio = new DispatcherTimer(TimeSpan.FromMilliseconds(1000 / 30.0), DispatcherPriority.Render, (_, _) => InvalidateVisual());
            orologio.Start();
        };
        DetachedFromVisualTree += (_, _) => orologio?.Stop();
    }

    /// <summary>Il tempo delle barrette: le prove lo fermano, così lo scatto è sempre uguale.</summary>
    public static Func<double> Orologio { get; set; } = () => Environment.TickCount64 / 1000.0;

    public override void Render(DrawingContext context)
    {
        var pennello = this.Pennello(colore) ?? Brushes.Gray;
        var t = Orologio();
        for (var i = 0; i < 3; i++)
        {
            var fase = attive ? 0.675 + 0.325 * Math.Sin(t * 5.7 + i * 2.2) : Ferme[i];
            var alto = 11 * fase;
            context.DrawRectangle(pennello, null, new RoundedRect(new Rect(i * 4.5, 11 - alto, 2.5, alto), 1));
        }
    }
}

/// <summary>La foto di una persona: tonda, con l'iniziale su un colore piatto quando la foto non c'è.</summary>
public sealed class Avatar : Panel
{
    public Avatar(Rete rete, Uri? url, string nome, double lato = 34, uint? colore = null)
    {
        Width = lato; Height = lato;
        var cerchio = new Border { CornerRadius = new CornerRadius(lato / 2) };
        if (colore is uint c) cerchio.Background = new SolidColorBrush(Tema.Colore(c)); else cerchio.Fondo("Piano");
        Children.Add(cerchio);
        if (url is not null) Children.Add(new Copertina(rete, url, lato / 2, pixel: (int)(lato * 3)));
        else
        {
            var iniziale = new TextBlock
            {
                Text = nome.Length > 0 ? nome[..1].ToUpperInvariant() : "", FontFamily = Tema.Jakarta, FontSize = lato * 0.38,
                FontWeight = FontWeight.Bold, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
                Foreground = new SolidColorBrush(Tema.Sopra(colore ?? Tema.Piano.Chiaro)),
            };
            Children.Add(iniziale);
        }
    }
}

/// <summary>
/// Una lastra piena sul piano rialzato, con un filo attorno. Quelle che galleggiano sopra i contenuti hanno un'ombra.
/// Il filo sta sopra il contenuto e dentro il bordo, come <c>strokeBorder</c>: non sposta niente.
/// </summary>
public sealed class Lastra : Panel
{
    public Lastra(Control contenuto, double raggio = 22, bool galleggia = false)
    {
        var fondo = new Border { CornerRadius = new CornerRadius(raggio) }.Fondo("Piano");
        if (galleggia) Children.Add(new Ombra(raggio));
        var filo = new Border { CornerRadius = new CornerRadius(raggio), BorderThickness = new Thickness(1), IsHitTestVisible = false }
            .Colore(Border.BorderBrushProperty, "Filo");
        Children.Add(fondo);
        Children.Add(contenuto);
        Children.Add(filo);
    }
}

/// <summary>
/// L'ombra morbida delle lastre che galleggiano (<c>shadow(radius: 24, y: 10)</c> al 16%). La disegna un controllo più
/// grande della lastra: un'ombra fatta dal bordo stesso verrebbe tagliata poco fuori dalla lastra.
/// </summary>
public sealed class Ombra(double raggio, string forma = "0 10 24 0 #29000000", double fuori = 48) : Control
{
    readonly double Fuori = fuori;
    readonly BoxShadows Forma = BoxShadows.Parse(forma);

    protected override Size MeasureOverride(Size disponibile) => default;

    protected override Size ArrangeOverride(Size finale) => finale;


    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e)
    {
        base.OnAttachedToVisualTree(e);
        Margin = new Thickness(-Fuori);
        IsHitTestVisible = false;
        // l'ombra non cambia: si disegna una volta e resta un'immagine, anche mentre la lastra entra con la molla o
        // dentro qualcosa si muove (le barrette degli amici)
        CacheMode ??= new BitmapCache();
    }

    public override void Render(DrawingContext context)
    {
        var dentro = new Rect(Fuori, Fuori, Math.Max(0, Bounds.Width - 2 * Fuori), Math.Max(0, Bounds.Height - 2 * Fuori));
        context.DrawRectangle(this.Pennello("Piano"), null, new RoundedRect(dentro, raggio), Forma);
    }
}

/// <summary>I pezzi piccoli, fatti come funzioni: titoli, due righe, gettoni, frecce.</summary>
public static class Pezzi
{
    /// <summary>Un titolo di sezione.</summary>
    public static TextBlock TitoloSezione(string testo) => Testo(testo, 21, Peso.Grassetto, stretto: -0.02);

    /// <summary>Due righe: titolo e sotto chi suona. Usate ovunque compaia un brano.</summary>
    public static StackPanel DueRighe(string sopra, string sotto, double misura = 13, bool centrato = false)
    {
        var a = Testo(sopra, misura, Peso.Semi);
        var b = Testo(sotto, misura - 1, Peso.Medio, "Inchiostro2");
        if (centrato) { a.HorizontalAlignment = HorizontalAlignment.Center; b.HorizontalAlignment = HorizontalAlignment.Center; }
        return Pila(1, a, b);
    }

    /// <summary>Un gettone quieto: icona e parola su una pillola bassa. Acceso si riempie d'inchiostro.</summary>
    public static Border Gettone(string testo, string? icona = null, bool acceso = false, bool freccia = false, string? numero = null)
    {
        var colore = acceso ? "Fondo" : "Inchiostro2";
        var fila = Fila(6);
        fila.VerticalAlignment = VerticalAlignment.Center;
        if (icona is not null) fila.Children.Add(new Icona { Nome = icona, Misura = 12, VerticalAlignment = VerticalAlignment.Center }.Colore(Icona.ColoreProperty, colore));
        var t = Testo(testo, 12, Peso.Semi, colore);
        t.VerticalAlignment = VerticalAlignment.Center;
        fila.Children.Add(t);
        if (freccia) fila.Children.Add(new Icona { Nome = "chevron.down", Misura = 9, Peso = PesoIcona.Semi, Opacity = 0.7, VerticalAlignment = VerticalAlignment.Center }.Colore(Icona.ColoreProperty, colore));
        if (numero is not null)
        {
            fila.Children.Add(new Border { Width = 1, Height = 12, Opacity = 0.25, Margin = new Thickness(3, 0), VerticalAlignment = VerticalAlignment.Center }.Fondo(colore));
            fila.Children.Add(Testo(numero, 12, Peso.Semi, colore).Cifre());
        }
        return new Border { Height = 28, Padding = new Thickness(12, 0), CornerRadius = new CornerRadius(14), Child = fila, HorizontalAlignment = HorizontalAlignment.Left }
            .Fondo(acceso ? "Inchiostro" : "Piano");
    }

    /// <summary>Il tasto grande per ascoltare una raccolta: tondo, pieno d'accento.</summary>
    public static Button PulsanteAscolta(bool suona, Action azione)
    {
        var simbolo = new Icona { Nome = suona ? "pause.fill" : "play.fill", Misura = 17, Peso = PesoIcona.Semi, RenderTransform = new TranslateTransform(suona ? 0 : 1.5, 0) }
            .Colore(Icona.ColoreProperty, "SopraAccento");
        var cerchio = new Border { Width = 48, Height = 48, CornerRadius = new CornerRadius(24), Child = simbolo }.Fondo("Accento");
        return Premi(cerchio, azione, suona ? "Pause" : "Play");
    }

    /// <summary>Un'azione scritta, piccola, accanto a un titolo: «See all».</summary>
    public static Button AzioneScritta(string testo, Action azione)
    {
        var t = Testo(testo, 12, Peso.Semi, "Inchiostro2").ColoreMorbido();
        t.Margin = new Thickness(0, 4);
        var b = Premi(t, azione);
        b.VerticalAlignment = VerticalAlignment.Center;
        b.PointerEntered += (_, _) => t.Colore(TextBlock.ForegroundProperty, "Inchiostro");
        b.PointerExited += (_, _) => t.Colore(TextBlock.ForegroundProperty, "Inchiostro2");
        return b;
    }

    /// <summary>Un titolo di sezione con, a destra, un'azione scritta.</summary>
    public static Control TitoloConAzione(string titolo, string? azione = null, Action? fai = null)
    {
        var t = TitoloSezione(titolo);
        if (azione is null) return t;
        var a = AzioneScritta(azione, fai ?? (() => { }));
        // sulla stessa linea di base del titolo (`alignment: .firstTextBaseline`): 21 * 1,038 - (4 + 12 * 1,038) = 5,3
        a.VerticalAlignment = VerticalAlignment.Top;
        a.Margin = new Thickness(0, 5.3, 0, 0);
        return FilaLarga(8, t.Allarga(), a);
    }

    /// <summary>Una riga sola, al centro della pagina: per quando non c'è niente da mostrare.</summary>
    public static Control RigaSola(string testo)
    {
        var t = Testo(testo, 13, Peso.Medio, "Inchiostro2", righe: 3);
        t.TextAlignment = TextAlignment.Center;
        t.HorizontalAlignment = HorizontalAlignment.Center;
        t.VerticalAlignment = VerticalAlignment.Center;
        // la barra del lettore copre il fondo: il centro è quello della parte che si vede
        return new Panel { Margin = new Thickness(0, 0, 0, Tema.LettoreAltezza), Children = { t } };
    }

    /// <summary>L'intestazione di una pagina: figura grande a sinistra, a destra il tipo, il titolo e quello che serve sotto.</summary>
    public static Control Intestazione(string tipo, string titolo, Control figura, params Control?[] sotto)
    {
        figura.Width = 200; figura.Height = 200;
        var colonna = Pila(0, Testo(tipo, 12, Peso.Semi, "Inchiostro2"));
        var t = Testo(titolo, 34, Peso.Extra, stretto: -0.03, righe: 2);
        t.Margin = new Thickness(0, 4, 0, 0);
        colonna.Children.Add(t);
        foreach (var s in sotto) if (s is not null) colonna.Children.Add(s);
        colonna.VerticalAlignment = VerticalAlignment.Bottom;
        return FilaLarga(24, figura, colonna.Allarga());
    }

    /// <summary>Una freccia piccola e tonda, per le file che scorrono.</summary>
    public static Button Freccia(string nome, string etichetta, bool attiva, Action azione)
    {
        var cerchio = new Border
        {
            Width = 28, Height = 28, CornerRadius = new CornerRadius(14),
            Child = new Icona { Nome = nome, Misura = 11, Peso = PesoIcona.Grassetto }.Colore(Icona.ColoreProperty, "Inchiostro"),
        }.Fondo("Piano");
        var b = Premi(cerchio, azione, etichetta);
        b.IsEnabled = attiva;
        b.Opacity = attiva ? 1 : 0.4;
        return b;
    }

    /// <summary>Il filo: una linea dell'inchiostro al 9%.</summary>
    public static Border Filo(double? larghezza = null, double altezza = 1) => new Border { Width = larghezza ?? double.NaN, Height = altezza }.Fondo("Filo");
}

/// <summary>Quante colonne stanno in una larghezza, dato il lato minimo di una scheda.</summary>
public static class Griglia
{
    public const double Schede = 180;
    public const double Tondi = 120;
    public const double SpazioSchede = 16;
    public const double SpazioTondi = 28;

    public static int Colonne(double largo, double minimo, double spazio) => Math.Max(2, (int)((largo + spazio) / (minimo + spazio)));
}

/// <summary>
/// Una griglia di colonne flessibili (<c>LazyVGrid</c> con <c>GridItem(.flexible())</c>): tutte larghe uguali, le righe
/// alte quanto la scheda più alta. Con <see cref="Righe"/> si mostrano solo le prime file.
/// </summary>
public sealed class GrigliaSchede : Panel
{
    public int Colonne { get; set; }
    /// <summary>Se <see cref="Colonne"/> è zero, quante ne stanno con schede di almeno questa larghezza.</summary>
    public double Minimo { get; set; } = Griglia.Schede;
    public double Spazio { get; set; } = Griglia.SpazioSchede;
    public double SpazioRighe { get; set; } = 18;
    public int? Righe { get; set; }
    /// <summary>Le schede in cima: ogni scheda ha la sua altezza, la riga quella della più alta.</summary>
    public VerticalAlignment Allineamento { get; set; } = VerticalAlignment.Top;

    public int ColonneIn(double largo) => Colonne > 0 ? Colonne : Griglia.Colonne(largo, Minimo, Spazio);

    double larghezzaUsata;

    protected override Size MeasureOverride(Size disponibile)
    {
        var largo = double.IsFinite(disponibile.Width) ? disponibile.Width : 800;
        larghezzaUsata = largo;
        var n = ColonneIn(largo);
        var cella = (largo - Spazio * (n - 1)) / n;
        double alto = 0, riga = 0;
        var visibili = Righe is int r ? Math.Min(Children.Count, r * n) : Children.Count;
        for (var i = 0; i < Children.Count; i++)
        {
            var figlio = Children[i];
            if (i >= visibili) { figlio.Measure(default); continue; }
            figlio.Measure(new Size(cella, double.PositiveInfinity));
            riga = Math.Max(riga, figlio.DesiredSize.Height);
            if (i % n == n - 1 || i == visibili - 1) { alto += riga + (i >= n ? SpazioRighe : 0); riga = 0; }
        }
        return new Size(largo, alto);
    }

    protected override Size ArrangeOverride(Size finale)
    {
        var n = ColonneIn(finale.Width);
        var cella = (finale.Width - Spazio * (n - 1)) / n;
        var visibili = Righe is int r ? Math.Min(Children.Count, r * n) : Children.Count;
        double y = 0;
        for (var inizio = 0; inizio < visibili; inizio += n)
        {
            var fine = Math.Min(visibili, inizio + n);
            var riga = 0.0;
            for (var i = inizio; i < fine; i++) riga = Math.Max(riga, Children[i].DesiredSize.Height);
            for (var i = inizio; i < fine; i++)
                Children[i].Arrange(new Rect((i - inizio) * (cella + Spazio), y, cella, Allineamento == VerticalAlignment.Stretch ? riga : Children[i].DesiredSize.Height));
            y += riga + SpazioRighe;
        }
        for (var i = visibili; i < Children.Count; i++) Children[i].Arrange(default);
        return finale;
    }
}

/// <summary>Una barra sottile che si trascina, da 0 a 1 (il volume).</summary>
public sealed class Regolo : Control
{
    double valore;
    /// <summary>Quanto è acceso dal puntatore, da 0 a 1: spessore e colore ci passano con la curva breve.</summary>
    readonly ValoreMorbido sopra;
    public Action<double>? Cambiato { get; set; }

    public Regolo(double valore, string etichetta)
    {
        this.valore = valore;
        sopra = new ValoreMorbido(this, 0);
        Height = 14;
        Cursor = new Cursor(StandardCursorType.Hand);
        Avalonia.Automation.AutomationProperties.SetName(this, etichetta);
        PointerEntered += (_, _) => sopra.Verso = 1;
        PointerExited += (_, _) => sopra.Verso = 0;
        PointerPressed += (_, e) => { e.Pointer.Capture(this); Sposta(e.GetPosition(this).X); };
        PointerMoved += (_, e) => { if (e.Pointer.Captured == this) Sposta(e.GetPosition(this).X); };
        PointerReleased += (_, e) => e.Pointer.Capture(null);
    }

    void Sposta(double x)
    {
        valore = Math.Clamp(x / Math.Max(1, Bounds.Width), 0, 1);
        Cambiato?.Invoke(valore);
        InvalidateVisual();
    }

    public override void Render(DrawingContext context)
    {
        var acceso = sopra.Ora;
        var alto = 3 + 2 * acceso;
        var y = (Bounds.Height - alto) / 2;
        var filo = this.Pennello("Filo");
        var pieno = new RoundedRect(new Rect(0, y, Bounds.Width * valore, alto), alto / 2.0);
        context.DrawRectangle(filo, null, new RoundedRect(new Rect(0, y, Bounds.Width, alto), alto / 2.0));
        // il pieno passa da inchiostro tenue a pieno insieme allo spessore
        context.DrawRectangle(this.Pennello("Inchiostro2"), null, pieno);
        if (acceso > 0) using (context.PushOpacity(acceso)) context.DrawRectangle(this.Pennello("Inchiostro"), null, pieno);
    }
}

/// <summary>Una scelta fra poche voci: il segno pieno sta sotto quella scelta.</summary>
public sealed class Segmenti<T> : Border where T : notnull
{
    public Segmenti(IReadOnlyList<(T Valore, string Nome)> voci, T scelta, Action<T> scegli)
    {
        Height = 34;
        CornerRadius = new CornerRadius(10);
        this.Fondo("Fondo");
        var griglia = new Grid { Margin = new Thickness(3, 0) };
        for (var i = 0; i < voci.Count; i++)
        {
            griglia.ColumnDefinitions.Add(new ColumnDefinition(GridLength.Star));
            var acceso = EqualityComparer<T>.Default.Equals(voci[i].Valore, scelta);
            var t = Testo(voci[i].Nome, 12, Peso.Semi, acceso ? "Fondo" : "Inchiostro2");
            t.HorizontalAlignment = HorizontalAlignment.Center;
            t.VerticalAlignment = VerticalAlignment.Center;
            var cella = new Panel { Background = Brushes.Transparent };
            if (acceso) cella.Children.Add(new Border { CornerRadius = new CornerRadius(7), Margin = new Thickness(0, 3) }.Fondo("Inchiostro"));
            cella.Children.Add(t);
            var valore = voci[i].Valore;
            var b = Premi(cella, () => scegli(valore));
            b.RenderTransform = null;
            Grid.SetColumn(b, i);
            griglia.Children.Add(b);
        }
        Child = griglia;
    }
}

/// <summary>
/// L'interruttore piccolo (<c>Toggle</c> a interruttore, misura piccola, del Mac 26): pista 44x19, pomello a pillola
/// 26x15. Acceso la pista prende l'accento, spento il filo.
/// </summary>
public sealed class Interruttore : Button
{
    bool acceso;
    readonly Border pista = new() { Width = 44, Height = 19, CornerRadius = new CornerRadius(9.5) };
    readonly Border pomello = new() { Width = 26, Height = 15, CornerRadius = new CornerRadius(7.5), Background = Brushes.White,
                                      BoxShadow = BoxShadows.Parse("0 0.5 1.5 0 #33000000"), HorizontalAlignment = HorizontalAlignment.Left };

    public Interruttore(bool acceso, string etichetta, Action<bool> cambia)
    {
        this.acceso = acceso;
        pista.Child = pomello;
        Content = pista;
        VerticalAlignment = VerticalAlignment.Center;
        Avalonia.Automation.AutomationProperties.SetName(this, etichetta);
        Disegna();
        Click += (_, _) => { this.acceso = !this.acceso; Disegna(); cambia(this.acceso); };
    }

    void Disegna()
    {
        pomello.Margin = new Thickness(acceso ? 16 : 2, 0, 0, 0);
        if (acceso) pista.Fondo("AccentoTesto"); else pista.Fondo("Interruttore");
    }
}

/// <summary>
/// Il cursore piccolo del Mac, coi segni dei passi: una pista sottile, la parte fatta nell'accento, il pomello bianco
/// a pillola in piedi.
/// </summary>
public sealed class Cursore : Control
{
    double valore;
    readonly double minimo, massimo, passo;
    public Action<double>? Cambiato { get; set; }

    public Cursore(double valore, double minimo, double massimo, double passo, string etichetta)
    {
        (this.valore, this.minimo, this.massimo, this.passo) = (valore, minimo, massimo, passo);
        Height = 17.5;
        Cursor = new Cursor(StandardCursorType.Hand);
        Avalonia.Automation.AutomationProperties.SetName(this, etichetta);
        PointerPressed += (_, e) => { e.Pointer.Capture(this); Sposta(e.GetPosition(this).X); };
        PointerMoved += (_, e) => { if (e.Pointer.Captured == this) Sposta(e.GetPosition(this).X); };
        PointerReleased += (_, e) => e.Pointer.Capture(null);
    }

    const double LargoPomello = 10, AltoPomello = 18, Pista = 3;

    void Sposta(double x)
    {
        var quota = Math.Clamp((x - LargoPomello / 2) / Math.Max(1, Bounds.Width - LargoPomello), 0, 1);
        valore = Math.Round((minimo + quota * (massimo - minimo)) / passo) * passo;
        Cambiato?.Invoke(valore);
        InvalidateVisual();
    }

    public override void Render(DrawingContext context)
    {
        var quota = (valore - minimo) / (massimo - minimo);
        var y = 8.75;
        var pista = this.Pennello("Interruttore");
        var accento = this.Pennello("AccentoTesto");
        var segni = this.Pennello("Inchiostro3");
        var corsa = Bounds.Width - LargoPomello;
        var x = LargoPomello / 2 + quota * corsa;
        context.DrawRectangle(pista, null, new RoundedRect(new Rect(0, y - Pista / 2, Bounds.Width, Pista), Pista / 2));
        context.DrawRectangle(accento, null, new RoundedRect(new Rect(0, y - Pista / 2, x, Pista), Pista / 2));
        // un segno per ogni passo, sotto la pista
        var passi = (int)Math.Round((massimo - minimo) / passo);
        for (var i = 0; i <= passi; i++)
            context.DrawEllipse(segni, null, new Point(LargoPomello / 2 + corsa * i / passi, y + 5.9), 0.6, 0.6);
        var pomello = new RoundedRect(new Rect(x - LargoPomello / 2, y - AltoPomello / 2, LargoPomello, AltoPomello), LargoPomello / 2);
        context.DrawRectangle(Brushes.White, null, pomello, new BoxShadows(BoxShadow.Parse("0 0.5 2 0 #40000000")));
    }
}
