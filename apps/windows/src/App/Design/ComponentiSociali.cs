// Traduzione di apps/mac/Sources/App/Design/ComponentiSociali.swift e dei pezzi piccoli delle pagine di persone
// (PillolaScheda e TesseraLista di VistaProfilo.swift, MenuPillola di VistaPersona.swift).
// I pezzi che tornano nelle pagine di persone, account e impostazioni: campi, tessere, righe con interruttore.
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Shapes;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using App.Stato;
using PlayerModels;
using static App.Design.Ui;

namespace App.Design;

/// <summary>Come <see cref="Segmenti{T}"/>, per quando la scelta sta direttamente sul fondo della pagina: la guida è il piano rialzato.</summary>
public sealed class SegmentiPiano<T> : Border where T : notnull
{
    public SegmentiPiano(IReadOnlyList<(T Valore, string Nome)> voci, T scelta, Action<T> scegli, string fondo = "Piano")
    {
        Height = 34;
        CornerRadius = new CornerRadius(10);
        this.Fondo(fondo);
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
            if (acceso) b.Tag = "scelto";
            Grid.SetColumn(b, i);
            griglia.Children.Add(b);
        }
        Child = griglia;
    }
}

/// <summary>I pezzi sociali fatti come funzioni.</summary>
public static class PezziSociali
{
    /// <summary>Una sezione su una tessera quieta.</summary>
    public static Border Tessera(double spazio, params Control?[] contenuto) => new Border
    {
        Padding = new Thickness(18), CornerRadius = new CornerRadius(Tema.Raggio), Child = Pila(spazio, contenuto),
    }.Fondo("Piano");

    /// <summary>Il titolo dentro una tessera.</summary>
    public static TextBlock TitoloTessera(string testo) => Testo(testo, 15, Peso.Grassetto);

    /// <summary>Una riga che dice cosa non va, in parole semplici.</summary>
    public static Control RigaAvviso(string testo, bool centrato = false)
    {
        var simbolo = new Icona { Nome = "exclamationmark.circle", Misura = 11.5, VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(0, 2.5, 0, 0) }
            .Colore(Icona.ColoreProperty, "Inchiostro");
        var t = Testo(testo, 12, Peso.Semi, righe: 4);
        var fila = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, Children = { simbolo, t } };
        fila.HorizontalAlignment = centrato ? HorizontalAlignment.Center : HorizontalAlignment.Left;
        return fila;
    }

    /// <summary>Un pulsante di sole parole, quieto: per le azioni di contorno.</summary>
    public static Button PulsanteParole(string titolo, Action azione, string colore = "Inchiostro2")
    {
        var t = Testo(titolo, 12, Peso.Semi, colore);
        t.Opacity = 0.86;
        t.Morbido();
        var b = Premi(t, azione);
        b.RenderTransform = null;
        b.PointerEntered += (_, _) => t.Opacity = 1;
        b.PointerExited += (_, _) => t.Opacity = 0.86;
        return b;
    }

    /// <summary>Una riga di brano, piccola: copertina, titolo e artista.</summary>
    public static Control RigaBranoBreve(Rete rete, Track brano, double lato = 36, double raggio = 8)
    {
        var copertina = new Copertina(rete, brano.Artwork?.Ridotta(120), raggio, pixel: (int)(lato * 3)) { Width = lato, Height = lato };
        var righe = Pezzi.DueRighe(brano.Title, brano.ArtistLine);
        righe.VerticalAlignment = VerticalAlignment.Center;
        var g = FilaLarga(10, copertina, righe.Allarga());
        Avalonia.Automation.AutomationProperties.SetName(g, $"{brano.Title}, {brano.ArtistLine}");
        return g;
    }

    /// <summary>
    /// Un pulsante a pillola sulla scheda del profilo: pieno d'inchiostro per l'azione principale, velato per le altre.
    /// Non usa l'accento dell'app: sulla scheda comandano le tinte di chi è il profilo.
    /// </summary>
    public static Button PillolaScheda(string titolo, Action azione, bool piena = false)
    {
        var t = Testo(titolo, 12.5, Peso.Grassetto, piena ? "Fondo" : "Inchiostro");
        t.VerticalAlignment = VerticalAlignment.Center;
        var fondo = new Border { Height = 32, Padding = new Thickness(16, 0), CornerRadius = new CornerRadius(16), Child = t }.Fondo(piena ? "Inchiostro" : "Velo8");
        var b = Premi(fondo, azione);
        b.HorizontalAlignment = HorizontalAlignment.Center;
        return b;
    }

    /// <summary>Una voce di un menu a pillola: il titolo, cosa fa, se toglie qualcosa.</summary>
    public sealed record VoceMenu(string Titolo, Action Fai, bool Distruttiva = false);

    /// <summary>
    /// Una pillola quieta che apre un piccolo menu. Il velo d'inchiostro va bene sia sul fondo sia sulla scheda colorata.
    /// <c>largo</c> fissa la larghezza, quando più menu stanno in colonna e devono essere uguali.
    /// </summary>
    public static Button MenuPillola(string titolo, IReadOnlyList<VoceMenu> voci, string? icona = null, double? largo = null)
    {
        var fila = new Grid { ColumnSpacing = 6 };
        var colonne = new List<Control>();
        if (icona is not null) colonne.Add(new Icona { Nome = icona, Misura = 10.5, Peso = PesoIcona.Grassetto, VerticalAlignment = VerticalAlignment.Center }.Colore(Icona.ColoreProperty, "Inchiostro"));
        var t = Testo(titolo, 12.5, Peso.Grassetto);
        t.VerticalAlignment = VerticalAlignment.Center;
        colonne.Add(t);
        var freccia = new Icona { Nome = "chevron.down", Misura = 8.5, Peso = PesoIcona.Grassetto, VerticalAlignment = VerticalAlignment.Center }.Colore(Icona.ColoreProperty, "Inchiostro3");
        if (largo is not null) t.Allarga();
        colonne.Add(freccia);
        var contenuto = FilaLarga(6, colonne.ToArray());
        var fondo = new Border { Height = 32, Padding = new Thickness(16, 0), CornerRadius = new CornerRadius(16), Child = contenuto }.Fondo("Velo8");
        if (largo is { } l) fondo.Width = l;
        var b = Premi(fondo, () => { }, titolo);
        ToolTip.SetTip(b, null);
        var menu = new ContextMenu();
        foreach (var voce in voci)
        {
            var v = new MenuItem { Header = voce.Titolo };
            if (voce.Distruttiva) v.Foreground = new SolidColorBrush(Color.FromRgb(0xE5, 0x48, 0x4D));
            var fai = voce.Fai;
            v.Click += (_, _) => fai();
            menu.Items.Add(v);
        }
        b.Click += (_, _) => menu.Open(b);
        b.HorizontalAlignment = HorizontalAlignment.Left;
        return b;
    }

    /// <summary>Una tessera bassa per una playlist: copertina piccola e nome. Angoli concentrici: 15 fuori, 10 dentro a 5 dal bordo.</summary>
    public static Button TesseraLista(Rete rete, string nome, Uri? copertina, Action azione)
    {
        var figura = new Copertina(rete, copertina?.Ridotta(150), 10, pixel: 140) { Width = 46, Height = 46 };
        var t = Testo(nome, 13, Peso.Semi);
        t.VerticalAlignment = VerticalAlignment.Center;
        var velo = new Border { CornerRadius = new CornerRadius(15), IsHitTestVisible = false, Opacity = 0 }.Fondo("Velo4").Morbido();
        var fila = FilaLarga(11, figura, t.Allarga());
        fila.Margin = new Thickness(5, 5, 9, 5);
        var fondo = new Panel { Children = { new Border { CornerRadius = new CornerRadius(15) }.Fondo("Piano"), fila, velo } };
        var b = Premi(fondo, azione, nome);
        ToolTip.SetTip(b, null);
        b.PointerEntered += (_, _) => velo.Opacity = 1;
        b.PointerExited += (_, _) => velo.Opacity = 0;
        return b;
    }

    /// <summary>Secondi di ascolto in ore e minuti: <c>64 h</c>, <c>64 h 12 min</c>, <c>12 min</c>.</summary>
    public static string ComeOre(this int secondi)
    {
        int ore = secondi / 3600, minuti = secondi % 3600 / 60;
        if (ore == 0) return $"{minuti} min";
        return minuti == 0 ? $"{ore} h" : $"{ore} h {minuti} min";
    }

    /// <summary>Il posto scritto in inglese: <c>1st</c>, <c>2nd</c>, <c>3rd</c>, <c>11th</c>.</summary>
    public static string Ordinale(this int n) => Badge.Ordinale(n);

    /// <summary>Un numero all'americana: <c>14,820</c>.</summary>
    public static string Migliaia(this int n) => n.ToString("#,0", System.Globalization.CultureInfo.InvariantCulture);
}

/// <summary>Un campo di testo: semplice, dentro una pillola, con un filo d'accento quando ci si scrive.</summary>
public sealed class Campo : Panel
{
    public TextBox Casella { get; }
    readonly Border anello;

    /// <param name="fondo">Il colore della pillola: il piano sul fondo della pagina, il fondo dentro una tessera.</param>
    /// <param name="prefisso">Quello che sta fisso davanti al testo, come la chiocciola.</param>
    public Campo(string titolo, string testo, Action<string> cambia, bool sicuro = false, string? prefisso = null, string? icona = null,
                 string fondo = "Piano", double altezza = 38, Action? invio = null, int righe = 1, double raggio = -1, bool anelloFuoco = true)
    {
        var multiriga = righe > 1;
        Casella = new TextBox
        {
            Theme = Application.Current?.FindResource("CampoNudo") as Avalonia.Styling.ControlTheme,
            PlaceholderText = titolo, Text = testo, FontSize = 13, FontWeight = FontWeight.Medium, FontFamily = Tema.Jakarta,
            VerticalAlignment = multiriga ? VerticalAlignment.Top : VerticalAlignment.Center,
            AcceptsReturn = multiriga, TextWrapping = multiriga ? TextWrapping.Wrap : TextWrapping.NoWrap,
        };
        if (sicuro) Casella.PasswordChar = '•';
        Casella.Colore(TextBox.ForegroundProperty, "Inchiostro").Colore(TextBox.PlaceholderForegroundProperty, "Segnaposto").Colore(TextBox.CaretBrushProperty, "Inchiostro");
        Casella.TextChanged += (_, _) => cambia(Casella.Text ?? "");
        Casella.KeyDown += (_, e) => { if (e.Key == Key.Enter && !multiriga) invio?.Invoke(); };
        Avalonia.Automation.AutomationProperties.SetName(Casella, titolo);
        var pezzi = new List<Control>();
        if (icona is not null) pezzi.Add(new Icona { Nome = icona, Misura = 13, VerticalAlignment = VerticalAlignment.Center }.Colore(Icona.ColoreProperty, "Inchiostro3"));
        if (prefisso is not null)
        {
            var p = Testo(prefisso, 13, Peso.Semi, "Inchiostro3");
            p.VerticalAlignment = VerticalAlignment.Center;
            p.Margin = new Thickness(0, 0, -8, 0);
            pezzi.Add(p);
        }
        pezzi.Add(Casella.Allarga());
        var contenuto = FilaLarga(8, pezzi.ToArray());
        var r = raggio >= 0 ? raggio : altezza / 2;
        var pillola = new Border
        {
            Height = multiriga ? double.NaN : altezza, MinHeight = altezza, CornerRadius = new CornerRadius(r), Child = contenuto,
            Padding = multiriga ? new Thickness(14, 10, 14, 24) : new Thickness(14, 0),
        }.Fondo(fondo);
        anello = new Border { CornerRadius = new CornerRadius(r), BorderThickness = new Thickness(1.5), Opacity = 0, IsHitTestVisible = false }
            .Colore(Border.BorderBrushProperty, "AccentoTesto");
        Children.Add(pillola);
        Children.Add(anello);
        if (anelloFuoco) Casella.GotFocus += (_, _) => anello.Opacity = 1;
        Casella.LostFocus += (_, _) => anello.Opacity = 0;
        // tutta la pillola porta il fuoco al testo
        pillola.PointerPressed += (_, _) => Casella.Focus();
    }

    public string Testo => Casella.Text ?? "";
}

/// <summary>Una riga con un interruttore: il titolo e, se serve, una riga che dice cosa cambia.</summary>
public sealed class RigaInterruttore : Grid
{
    public RigaInterruttore(string titolo, string? sotto, bool valore, Action<bool> cambia)
    {
        ColumnDefinitions = new ColumnDefinitions("*,Auto");
        ColumnSpacing = 12;
        var colonna = Pila(2, Testo(titolo, 13, Peso.Semi), sotto is null ? null : Testo(sotto, 12, Peso.Medio, "Inchiostro2", righe: 3));
        colonna.VerticalAlignment = VerticalAlignment.Center;
        Children.Add(colonna);
        var interruttore = new Interruttore(valore, titolo, cambia);
        SetColumn(interruttore, 1);
        Children.Add(interruttore);
    }
}

/// <summary>Il pulsante largo dei moduli: pieno d'accento o quieto; mentre aspetta lo dice e non si preme.</summary>
public sealed class PillolaLarga : Button
{
    /// <param name="logo">Un marchio a colori (il «G» di Google), al posto dell'icona.</param>
    public PillolaLarga(string titolo, Action azione, bool quieta = false, string? icona = null, Control? logo = null, string fondo = "Piano", bool attesa = false)
    {
        var colore = quieta ? "Inchiostro" : "SopraAccento";
        var fila = Fila(8);
        fila.HorizontalAlignment = HorizontalAlignment.Center;
        fila.VerticalAlignment = VerticalAlignment.Center;
        if (logo is not null) { logo.Width = 15; logo.Height = 15; logo.VerticalAlignment = VerticalAlignment.Center; fila.Children.Add(logo); }
        if (icona is not null) fila.Children.Add(new Icona { Nome = icona, Misura = 13, VerticalAlignment = VerticalAlignment.Center }.Colore(Icona.ColoreProperty, colore));
        var t = Testo(attesa ? "One moment" : titolo, 13, Peso.Grassetto, colore);
        t.VerticalAlignment = VerticalAlignment.Center;
        fila.Children.Add(t);
        Content = new Border { Height = 40, CornerRadius = new CornerRadius(20), Child = fila, Opacity = attesa ? 0.7 : 1 }.Fondo(quieta ? fondo : "Accento");
        HorizontalAlignment = HorizontalAlignment.Stretch;
        IsEnabled = !attesa;
        Click += (_, _) => azione();
        Avalonia.Automation.AutomationProperties.SetName(this, titolo);
    }
}

/// <summary>Il «G» di Google, disegnato coi suoi quattro colori (sul Mac è un'immagine delle risorse).</summary>
public sealed class LogoGoogle : Control
{
    static readonly (string Percorso, uint Colore)[] Pezzi =
    [
        ("M23.5 12.3c0-.8-.1-1.6-.2-2.3H12v4.4h6.5c-.3 1.5-1.1 2.8-2.4 3.6v3h3.9c2.2-2.1 3.5-5.1 3.5-8.7z", 0x4285F4),
        ("M12 24c3.2 0 6-1.1 7.9-2.9l-3.9-3c-1.1.7-2.4 1.2-4 1.2-3.1 0-5.7-2.1-6.6-4.9H1.4v3.1C3.4 21.4 7.4 24 12 24z", 0x34A853),
        ("M5.4 14.4c-.2-.7-.4-1.5-.4-2.4s.1-1.6.4-2.4V6.5H1.4C.5 8.1 0 10 0 12s.5 3.9 1.4 5.5l4-3.1z", 0xFBBC05),
        ("M12 4.8c1.8 0 3.3.6 4.6 1.8l3.4-3.4C17.9 1.2 15.2 0 12 0 7.4 0 3.4 2.6 1.4 6.5l4 3.1C6.3 6.9 8.9 4.8 12 4.8z", 0xEA4335),
    ];
    static readonly Geometry[] Forme = Pezzi.Select(p => Geometry.Parse(p.Percorso)).ToArray();

    public override void Render(DrawingContext context)
    {
        var s = Math.Min(Bounds.Width, Bounds.Height) / 24;
        using (context.PushTransform(Matrix.CreateScale(s, s)))
            for (var i = 0; i < Forme.Length; i++) context.DrawGeometry(new SolidColorBrush(Tema.Colore(Pezzi[i].Colore)), null, Forme[i]);
    }
}

/// <summary>Un tondo di colore piatto; quello scelto ha un anello attorno.</summary>
public sealed class Campione : Panel
{
    public Campione(Color colore, bool scelto = false, bool filo = false)
    {
        Width = 28; Height = 28;
        Background = Brushes.Transparent;
        var tondo = new Ellipse { Width = 20, Height = 20, Fill = new SolidColorBrush(colore), HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        Children.Add(tondo);
        if (filo) Children.Add(new Ellipse { Width = 20, Height = 20, StrokeThickness = 1, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center }.Colore(Shape.StrokeProperty, "Filo"));
        if (scelto) Children.Add(new Ellipse { StrokeThickness = 1.5, Margin = new Thickness(0.75) }.Colore(Shape.StrokeProperty, "Inchiostro"));
    }
}

/// <summary>
/// Un colore a piacere: si vede come un campione (o un «più» finché non è quello scelto), premendolo si apre una
/// finestrella con due cursori (tinta e tono) e il colore in esadecimale. Sul Mac apre la tavolozza di sistema, che su
/// Windows non c'è fra i controlli inclusi.
/// </summary>
public sealed class PozzettoColore : Panel
{
    /// <summary>La finestrella dei cursori (per le prove).</summary>
    internal Flyout Finestrella { get; }

    /// <param name="anteprima">Se c'è, riceve il colore mentre si trascina un cursore (l'accento lo mostra in tutta l'app).</param>
    public PozzettoColore(uint hex, string etichetta, Action<uint> cambia, bool scelto = false, bool mostraSempre = true, Action<uint>? anteprima = null)
    {
        Width = 28; Height = 28;
        Control figura = mostraSempre || scelto
            ? new Campione(Tema.Colore(hex), scelto)
            : new Border
            {
                Width = 20, Height = 20, CornerRadius = new CornerRadius(10), HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
                Child = new Icona { Nome = "plus", Misura = 10, Peso = PesoIcona.Semi }.Colore(Icona.ColoreProperty, "Inchiostro2"),
            }.Fondo("Fondo");
        var b = Premi(figura, () => { }, etichetta);

        // il colore della finestrella: si sceglie trascinando, e vale quando la finestrella si chiude. Darlo subito
        // ridisegnerebbe la pagina sotto, e la finestrella si chiuderebbe a metà del trascinamento
        var hsv = Tema.Colore(hex).ToHsv();
        double tinta = hsv.H, sat = hsv.S, lum = hsv.V;
        uint? nuovo = null;
        var campione = new Ellipse { Width = 24, Height = 24, Fill = new SolidColorBrush(Tema.Colore(hex)), VerticalAlignment = VerticalAlignment.Center };
        var campo = new TextBox { Text = $"#{hex:X6}", Width = 110, FontFamily = Tema.Jakarta, FontSize = 13 };
        var strisciaTinta = new StrisciaColore(StrisciaColore.Tipo.Tinta, $"{etichetta}: hue");
        var strisciaTono = new StrisciaColore(StrisciaColore.Tipo.Tono, $"{etichetta}: shade");

        void Mostra(bool ancheCampo = true)
        {
            var colore = HsvColor.ToRgb(tinta, sat, lum);
            campione.Fill = new SolidColorBrush(colore);
            if (ancheCampo) campo.Text = $"#{Tema.Esadecimale(colore):X6}";
            strisciaTinta.Imposta(tinta, sat, lum);
            strisciaTono.Imposta(tinta, sat, lum);
        }
        void Scelto()
        {
            nuovo = Tema.Esadecimale(HsvColor.ToRgb(tinta, sat, lum));
            Mostra();
            anteprima?.Invoke(nuovo.Value);
        }
        strisciaTinta.Cambiato = q =>
        {
            tinta = q * 360;
            // un grigio non ha tinta: per vederla cambiare gli si dà un po' di colore
            if (sat < 0.15) { sat = 0.6; lum = Math.Max(lum, 0.6); }
            Scelto();
        };
        strisciaTono.Cambiato = q => { (sat, lum) = StrisciaColore.DaTono(q); Scelto(); };
        Mostra(ancheCampo: false);

        var contenuto = Pila(10,
            Testo("Hue", 12, Peso.Semi, "Inchiostro2"), strisciaTinta,
            Testo("Shade", 12, Peso.Semi, "Inchiostro2"), strisciaTono,
            Testo("Hex color", 12, Peso.Semi, "Inchiostro2"), Fila(10, campione, campo));
        contenuto.Width = 232;
        var finestrella = new Flyout { Content = contenuto, Placement = PlacementMode.Bottom };
        Finestrella = finestrella;
        campo.KeyDown += (_, e) =>
        {
            if (e.Key != Key.Enter) return;
            if (Tema.DaTesto(campo.Text ?? "") is uint scritto) { nuovo = null; cambia(scritto); }
            finestrella.Hide();
        };
        finestrella.Closed += (_, _) =>
        {
            if (nuovo is not { } c) return;
            nuovo = null;
            cambia(c);
        };
        b.Click += (_, _) => finestrella.ShowAt(b);
        Children.Add(b);
    }
}

/// <summary>
/// Un cursore di colore: la pista mostra i colori che si possono scegliere e il pomello quello scelto. La tinta va su
/// tutto l'arcobaleno; il tono, nella tinta scelta, va dal tenue al pieno allo scuro.
/// </summary>
public sealed class StrisciaColore : Control
{
    public enum Tipo { Tinta, Tono }

    readonly Tipo tipo;
    double tinta, sat = 1, lum = 1;
    double valore;
    public Action<double>? Cambiato { get; set; }

    public StrisciaColore(Tipo tipo, string etichetta)
    {
        this.tipo = tipo;
        Height = 20;
        Focusable = true;
        Cursor = new Cursor(StandardCursorType.Hand);
        Avalonia.Automation.AutomationProperties.SetName(this, etichetta);
        PointerPressed += (_, e) => { e.Pointer.Capture(this); Sposta(e.GetPosition(this).X); e.Handled = true; };
        PointerMoved += (_, e) => { if (e.Pointer.Captured == this) Sposta(e.GetPosition(this).X); };
        PointerReleased += (_, e) => e.Pointer.Capture(null);
        KeyDown += (_, e) =>
        {
            var passo = e.Key switch { Key.Left or Key.Down => -0.01, Key.Right or Key.Up => 0.01, _ => 0 };
            if (passo == 0) return;
            valore = Math.Clamp(valore + passo, 0, 1);
            Cambiato?.Invoke(valore);
            e.Handled = true;
        };
    }

    /// <summary>Il pomello sta sotto il raggio: la pista comincia e finisce a mezzo pomello dai bordi.</summary>
    const double Raggio = 9;

    void Sposta(double x)
    {
        valore = Math.Clamp((x - Raggio) / Math.Max(1, Bounds.Width - 2 * Raggio), 0, 1);
        Cambiato?.Invoke(valore);
    }

    /// <summary>Il colore scelto adesso: sposta il pomello e, per il tono, rifà la pista nella tinta nuova.</summary>
    public void Imposta(double tinta, double sat, double lum)
    {
        this.tinta = tinta; this.sat = sat; this.lum = lum;
        valore = tipo == Tipo.Tinta ? tinta / 360 : VersoTono(sat, lum);
        InvalidateVisual();
    }

    /// <summary>Il tono da 0 a 1: fino a metà sale la saturazione (dal tenue al pieno), poi scende la luce (verso lo scuro).</summary>
    public static (double Sat, double Lum) DaTono(double q) =>
        q <= 0.5 ? (0.2 + 0.8 * (q / 0.5), 1) : (1, 1 - 0.6 * ((q - 0.5) / 0.5));

    static double VersoTono(double sat, double lum) =>
        lum >= 0.99 ? Math.Clamp((sat - 0.2) / 0.8, 0, 1) * 0.5 : 0.5 + Math.Clamp((1 - lum) / 0.6, 0, 1) * 0.5;

    Color Colore(double q)
    {
        if (tipo == Tipo.Tinta) return HsvColor.ToRgb(q * 360, 1, 1);
        var (s, l) = DaTono(q);
        return HsvColor.ToRgb(tinta, s, l);
    }

    public override void Render(DrawingContext context)
    {
        var w = Bounds.Width;
        var alto = 10.0;
        var y = (Bounds.Height - alto) / 2;
        var pista = new Rect(Raggio - alto / 2, y, Math.Max(0, w - 2 * Raggio + alto), alto);
        var sfumatura = new LinearGradientBrush { StartPoint = new RelativePoint(0, 0.5, RelativeUnit.Relative), EndPoint = new RelativePoint(1, 0.5, RelativeUnit.Relative) };
        var fermate = tipo == Tipo.Tinta ? 12 : 8;
        for (var i = 0; i <= fermate; i++) sfumatura.GradientStops.Add(new GradientStop(Colore(i / (double)fermate), i / (double)fermate));
        context.DrawRectangle(sfumatura, null, new RoundedRect(pista, alto / 2));
        context.DrawRectangle(null, new Pen(this.Pennello("Filo"), 1), new RoundedRect(pista.Deflate(0.5), alto / 2 - 0.5));
        // il pomello: un tondo del colore scelto con l'anello bianco, piatto
        var centro = new Point(Raggio + valore * Math.Max(0, w - 2 * Raggio), Bounds.Height / 2);
        var scelto = tipo == Tipo.Tinta ? HsvColor.ToRgb(tinta, Math.Max(sat, 0.15), Math.Max(lum, 0.3)) : HsvColor.ToRgb(tinta, sat, lum);
        context.DrawEllipse(new SolidColorBrush(scelto), new Pen(Brushes.White, 2.5), centro, Raggio - 1.5, Raggio - 1.5);
        context.DrawEllipse(null, new Pen(this.Pennello("Filo"), 1), centro, Raggio, Raggio);
    }
}

/// <summary>La scelta di un colore: campioni piatti e, in fondo, uno a piacere.</summary>
public sealed class SceltaColore : StackPanel
{
    /// <summary>Gli accenti pronti: primo il rosso dell'app, poi colori tenui. Il testo sopra si sceglie da solo (<c>Tema.Sopra</c>).</summary>
    public static readonly IReadOnlyList<uint> Accenti = [0xF71735, 0xB7E0D2, 0x9FC2F5, 0xCDB8F0, 0xF4A9C0, 0xFFB199, 0xF2C66D, 0xE3D5B8];

    public SceltaColore(uint hex, string etichetta, Action<uint> cambia, IReadOnlyList<uint>? campioni = null, Action<uint>? anteprima = null)
    {
        Orientation = Orientation.Horizontal;
        Spacing = 6;
        var tutti = campioni ?? Accenti;
        foreach (var campione in tutti)
        {
            var c = campione;
            var b = Premi(new Campione(Tema.Colore(c), c == hex), () => cambia(c), $"{etichetta}: color {c:X6}");
            ToolTip.SetTip(b, null);
            b.RenderTransform = null;
            Children.Add(b);
        }
        Children.Add(new PozzettoColore(hex, $"{etichetta}: custom color", cambia, !tutti.Contains(hex), mostraSempre: false, anteprima: anteprima));
    }
}

/// <summary>La casella di una scelta multipla: piena d'accento con la spunta, o vuota col filo.</summary>
public sealed class CaselloScelta : Border
{
    public CaselloScelta(bool acceso, bool attivo = true)
    {
        Width = 18; Height = 18;
        CornerRadius = new CornerRadius(5);
        Opacity = attivo ? 1 : 0;
        VerticalAlignment = VerticalAlignment.Center;
        if (acceso)
        {
            this.Fondo("Accento");
            Child = new Icona { Nome = "checkmark", Misura = 9.5, Peso = PesoIcona.Grassetto }.Colore(Icona.ColoreProperty, "SopraAccento");
        }
        else
        {
            BorderThickness = new Thickness(1.2);
            this.Colore(BorderBrushProperty, "Inchiostro3");
        }
    }
}
