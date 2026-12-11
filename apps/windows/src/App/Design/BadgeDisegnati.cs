// Traduzione di apps/mac/Sources/App/Design/BadgeDisegnati.swift.
// I badge del profilo, ridisegnati dalla tavola design/tavola-profilo: ognuno ha la sua forma, i suoi colori e il suo
// movimento. Tutto sta in un quadrato di 24 unità come l'svg della tavola, poi si scala a `lato`: così i perni dei
// movimenti restano quelli della tavola, in unità del disegno.
using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;

namespace App.Design;

// MARK: - Il badge

/// <summary>
/// Il disegno di un badge dal suo identificativo del server. <c>livello</c> serve solo a "member" (1, 2, 3).
/// Piatto, senza cerchio; passandoci sopra (<see cref="Attivo"/>) fa il suo movimento.
/// </summary>
public sealed class DisegnoBadge : Control
{
    readonly DisegnoDelBadge disegno;
    readonly double lato;
    readonly bool fermo;
    readonly double? istante;
    readonly bool grigio;
    bool attivo;
    double inizio = double.NaN;
    DispatcherTimer? orologio;

    /// <param name="fermo">Vero quando i movimenti vanno spenti: niente animazioni.</param>
    /// <param name="istante">Solo per le prove: blocca il movimento a questo istante (secondi dall'inizio).</param>
    /// <param name="grigio">I badge ancora da sbloccare: senza colore (<c>saturation(0)</c>).</param>
    public DisegnoBadge(string id, int? livello = null, double lato = 22, bool fermo = false, double? istante = null, bool grigio = false)
    {
        disegno = CatalogoBadge.Disegno(id, livello);
        this.lato = lato;
        this.fermo = fermo || !Movimenti.Accesi && istante is null;
        this.istante = istante;
        this.grigio = grigio;
        Width = lato; Height = lato;
        IsHitTestVisible = false;
        DetachedFromVisualTree += (_, _) => orologio?.Stop();
    }

    /// <summary>Vero mentre il puntatore ci sta sopra: parte il movimento, da capo a ogni passaggio.</summary>
    public bool Attivo
    {
        get => attivo;
        set
        {
            if (attivo == value) return;
            attivo = value;
            if (fermo || istante is not null) return;
            inizio = value ? Movimenti.Orologio() : double.NaN;
            if (value)
            {
                orologio ??= new DispatcherTimer(TimeSpan.FromMilliseconds(1000 / 60.0), DispatcherPriority.Render, (_, _) =>
                {
                    InvalidateVisual();
                    // quando i movimenti di una volta sono finiti e niente gira, il tempo si ferma sull'ultima posa
                    if (!disegno.Gira && Movimenti.Orologio() - inizio > disegno.Durata + 0.1) orologio!.Stop();
                });
                orologio.Start();
            }
            else orologio?.Stop();
            InvalidateVisual();
        }
    }

    double? Tempo => fermo ? null : istante is { } i ? Math.Max(0, i) : double.IsNaN(inizio) ? null : Math.Max(0, Movimenti.Orologio() - inizio);

    public override void Render(DrawingContext context)
    {
        // come l'svg della tavola (overflow visible) i pezzi in moto possono uscire dal quadrato
        using (context.PushTransform(Matrix.CreateScale(lato / 24, lato / 24)))
            disegno.Disegna(context, Tempo, grigio);
    }
}

// MARK: - Il cartellino

/// <summary>
/// Il cartellino che compare sopra un badge, come su Discord: fondo quasi nero, nome in grassetto, una riga sotto,
/// freccina in basso che punta al badge. <c>freccia</c> è la x della punta dal bordo sinistro; null al centro.
/// La freccina sta dentro la misura del controllo: il fondo del controllo è la punta.
/// </summary>
public sealed class CartellinoBadge : Panel
{
    static readonly Color Scuro = Color.FromRgb(0x11, 0x11, 0x10);
    readonly Fondo fondo = new();

    public double? Freccia { get => fondo.Freccia; set { fondo.Freccia = value; fondo.InvalidateVisual(); } }

    public CartellinoBadge(string titolo, string? dettaglio = null, double? freccia = null)
    {
        Freccia = freccia;
        var pila = new StackPanel { Spacing = 1, MaxWidth = 220, Margin = new Thickness(11, 7, 11, 8 + 5) };
        pila.Children.Add(Riga(titolo, 13, FontWeight.Bold, Colors.White));
        if (!string.IsNullOrEmpty(dettaglio)) pila.Children.Add(Riga(dettaglio, 11.5, FontWeight.Medium, Color.FromArgb(158, 255, 255, 255)));
        // il fondo sotto, il testo sopra
        Children.Add(fondo);
        Children.Add(pila);
        IsHitTestVisible = false;
    }

    static TextBlock Riga(string testo, double misura, FontWeight peso, Color colore) => new()
    {
        Text = testo, FontFamily = Tema.Jakarta, FontSize = misura, FontWeight = peso, Foreground = new SolidColorBrush(colore),
        TextAlignment = TextAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center, TextWrapping = TextWrapping.Wrap,
        LineHeight = Math.Round(misura * 1.26),
    };

    /// <summary>Il fondo del cartellino, con la freccina in basso.</summary>
    sealed class Fondo : Control
    {
        public double? Freccia { get; set; }

        public override void Render(DrawingContext context)
        {
            var scatola = new Rect(0, 0, Bounds.Width, Bounds.Height - 5);
            var pieno = new SolidColorBrush(Scuro);
            // dal basso: l'ombra morbida, il filo chiaro di un punto, il fondo
            context.DrawRectangle(pieno, null, new RoundedRect(scatola, 9), BoxShadows.Parse("0 8 12 0 #59000000"));
            context.DrawRectangle(new SolidColorBrush(Color.FromArgb(18, 255, 255, 255)), null, new RoundedRect(scatola.Inflate(1), 10));
            context.DrawRectangle(pieno, null, new RoundedRect(scatola, 9));
            var x = Math.Min(Math.Max(Freccia ?? scatola.Width / 2, 14), Math.Max(14, scatola.Width - 14));
            var punta = new StreamGeometry();
            using (var g = punta.Open())
            {
                g.BeginFigure(new Point(x - 5, scatola.Bottom), true);
                g.LineTo(new Point(x + 5, scatola.Bottom));
                g.LineTo(new Point(x, scatola.Bottom + 5));
                g.EndFigure(true);
            }
            context.DrawGeometry(pieno, null, punta);
        }
    }
}

// MARK: - Il modello: strati, gruppi, movimenti

/// <summary>Come si dipinge una forma: colore pieno o sfumatura dall'alto in basso.</summary>
abstract record Vernice
{
    public sealed record Tinta(Color Colore) : Vernice;
    /// <summary>
    /// <c>Da</c> in cima, <c>A</c> in fondo. Con <c>Y1</c>/<c>Y2</c> la sfumatura va da y1 a y2 in unità del disegno
    /// (userSpaceOnUse); senza, copre il riquadro della forma (objectBoundingBox).
    /// </summary>
    public sealed record Sfumatura(Color Da, Color A, double? Y1, double? Y2) : Vernice;
}

sealed record Tratto(Color Colore, double Spessore, PenLineCap Punta, PenLineJoin Giunto);

abstract record Nodo;
/// <summary>Una forma con il suo riempimento e/o il suo tratto.</summary>
sealed record Strato(Geometry Forma, Vernice? Riempi, Tratto? Tratto) : Nodo;
/// <summary>Un gruppo: i suoi figli si muovono insieme attorno al perno, o stanno fermi con una trasformazione fissa.</summary>
sealed record Gruppo(Moto? Moto, Point Perno, Matrix Fisso, double Opacita, IReadOnlyList<Nodo> Figli) : Nodo;

/// <summary>Un badge pronto da disegnare.</summary>
sealed class DisegnoDelBadge
{
    readonly IReadOnlyList<Nodo> nodi;
    /// <summary>Fine dell'ultimo movimento di una volta, in secondi.</summary>
    public double Durata { get; }
    /// <summary>Vero se qualcosa gira all'infinito (disco, fiamma, vapore).</summary>
    public bool Gira { get; }

    public DisegnoDelBadge(IReadOnlyList<Nodo> nodi)
    {
        this.nodi = nodi;
        double durata = 0; var gira = false;
        void Visita(IReadOnlyList<Nodo> lista)
        {
            foreach (var nodo in lista)
            {
                if (nodo is not Gruppo g) continue;
                if (g.Moto is { } m) { if (m.Ciclico) gira = true; else durata = Math.Max(durata, m.Ritardo + m.Durata); }
                Visita(g.Figli);
            }
        }
        Visita(nodi);
        Durata = durata;
        Gira = gira;
    }

    public void Disegna(DrawingContext context, double? tempo, bool grigio) => Disegna(nodi, context, tempo, grigio);

    static void Disegna(IReadOnlyList<Nodo> lista, DrawingContext context, double? tempo, bool grigio)
    {
        foreach (var nodo in lista)
        {
            switch (nodo)
            {
                case Strato s:
                    DisegnaStrato(s, context, grigio);
                    break;
                case Gruppo g:
                    var matrice = g.Fisso;
                    var opacita = g.Opacita;
                    if (g.Moto is { } moto)
                    {
                        matrice = Matrix.Identity;
                        if (tempo is { } t && moto.Posa(t) is { } posa)
                        {
                            matrice = posa.Matrice(g.Perno, moto.RuotaPrima);
                            if (posa.Opacita is { } o) opacita = o;
                        }
                    }
                    if (opacita <= 0.001) continue;
                    using (context.PushTransform(matrice))
                    using (context.PushOpacity(opacita))
                        Disegna(g.Figli, context, tempo, grigio);
                    break;
            }
        }
    }

    /// <summary>Il colore senza tinta, alla sua luminanza: come <c>saturation(0)</c>.</summary>
    static Color Spento(Color c, bool grigio)
    {
        if (!grigio) return c;
        var l = (byte)Math.Round(0.2126 * c.R + 0.7152 * c.G + 0.0722 * c.B);
        return Color.FromArgb(c.A, l, l, l);
    }

    static void DisegnaStrato(Strato s, DrawingContext context, bool grigio)
    {
        IBrush? pieno = s.Riempi switch
        {
            Vernice.Tinta t => new SolidColorBrush(Spento(t.Colore, grigio)),
            Vernice.Sfumatura f => new LinearGradientBrush
            {
                StartPoint = new RelativePoint(s.Forma.Bounds.X, f.Y1 ?? s.Forma.Bounds.Y, RelativeUnit.Absolute),
                EndPoint = new RelativePoint(s.Forma.Bounds.X, f.Y2 ?? s.Forma.Bounds.Bottom, RelativeUnit.Absolute),
                GradientStops = { new GradientStop(Spento(f.Da, grigio), 0), new GradientStop(Spento(f.A, grigio), 1) },
            },
            _ => null,
        };
        var penna = s.Tratto is { } tr
            ? new Pen(new SolidColorBrush(Spento(tr.Colore, grigio)), tr.Spessore, lineCap: tr.Punta, lineJoin: tr.Giunto, miterLimit: 4)
            : null;
        if (pieno is not null) context.DrawGeometry(pieno, null, s.Forma);
        if (penna is not null) context.DrawGeometry(null, penna, s.Forma);
    }
}

// MARK: - I movimenti, come i keyframe CSS della tavola

/// <summary>Una curva di tempo cubic-bezier, come in CSS.</summary>
readonly record struct Curva(double X1, double Y1, double X2, double Y2)
{
    public static readonly Curva Lineare = new(0, 0, 1, 1);
    public static readonly Curva EaseOut = new(0, 0, 0.58, 1);
    public static readonly Curva EaseInOut = new(0.42, 0, 0.58, 1);
    /// <summary>cubic-bezier(.3,.7,.4,1): salti e ventagli.</summary>
    public static readonly Curva Molla = new(0.3, 0.7, 0.4, 1);
    /// <summary>cubic-bezier(.3,.7,.3,1): i giri.</summary>
    public static readonly Curva Giro = new(0.3, 0.7, 0.3, 1);

    public double Valore(double x)
    {
        if (x <= 0) return 0;
        if (x >= 1) return 1;
        if (X1 == Y1 && X2 == Y2) return x;
        double cx = 3 * X1, bx = 3 * (X2 - X1) - cx, ax = 1 - cx - bx;
        double cy = 3 * Y1, by = 3 * (Y2 - Y1) - cy, ay = 1 - cy - by;
        double Sx(double t) => ((ax * t + bx) * t + cx) * t;
        double Sy(double t) => ((ay * t + by) * t + cy) * t;
        double Dx(double t) => (3 * ax * t + 2 * bx) * t + cx;
        // prima Newton, poi la bisezione se non basta
        var u = x;
        for (var i = 0; i < 8; i++)
        {
            var e = Sx(u) - x;
            if (Math.Abs(e) < 1e-7) return Sy(u);
            var d = Dx(u);
            if (Math.Abs(d) < 1e-6) break;
            u -= e / d;
        }
        double basso = 0, alto = 1;
        u = x;
        for (var i = 0; i < 60; i++)
        {
            var v = Sx(u);
            if (Math.Abs(v - x) < 1e-7) break;
            if (x > v) basso = u; else alto = u;
            u = (basso + alto) / 2;
        }
        return Sy(u);
    }
}

enum Canale { Dx, Dy, Giro, Scala, Sx, Sy, Sghembo, Opacita }

sealed class Traccia
{
    public Canale Canale { get; }
    readonly List<(double T, double V)> chiavi;

    /// <summary>Le chiavi mancanti a 0% e 100% valgono il riposo, come in CSS.</summary>
    public Traccia(Canale canale, (double, double)[] coppie, double riposo)
    {
        Canale = canale;
        chiavi = coppie.ToList();
        if ((chiavi.Count > 0 ? chiavi[0].T : 1) > 0) chiavi.Insert(0, (0, riposo));
        if ((chiavi.Count > 0 ? chiavi[^1].T : 0) < 1) chiavi.Add((1, riposo));
    }

    /// <summary>La curva vale per ogni tratto fra due chiavi di questo canale, come in CSS.</summary>
    public double Valore(double p, Curva curva)
    {
        for (var i = 0; i < chiavi.Count - 1; i++)
        {
            var (ta, va) = chiavi[i];
            var (tb, vb) = chiavi[i + 1];
            if (p <= tb || i == chiavi.Count - 2)
            {
                var lunghezza = tb - ta;
                var q = lunghezza > 0 ? Math.Min(1, Math.Max(0, (p - ta) / lunghezza)) : 1;
                return va + (vb - va) * curva.Valore(q);
            }
        }
        return chiavi.Count > 0 ? chiavi[^1].V : 0;
    }
}

/// <summary>La posa di un gruppo in un istante: spostamento, giro, scala, sghembo (in unità del disegno e gradi).</summary>
sealed class Posa
{
    public double Dx, Dy, Giro, Sx = 1, Sy = 1, Sghembo;
    public double? Opacita;

    /// <summary>
    /// Come transform-origin + transform in CSS: perno, spostamento, giro, scala, sghembo, perno all'indietro; giro e
    /// spostamento scambiati quando nel CSS il rotate viene prima.
    /// </summary>
    public Matrix Matrice(Point perno, bool ruotaPrima)
    {
        var giro = Matrix.CreateRotation(Giro * Math.PI / 180);
        var sposta = Matrix.CreateTranslation(Dx, Dy);
        var m = Matrix.CreateTranslation(-perno.X, -perno.Y);
        m *= new Matrix(1, 0, Math.Tan(Sghembo * Math.PI / 180), 1, 0, 0);
        m *= Matrix.CreateScale(Sx, Sy);
        m = ruotaPrima ? m * sposta * giro : m * giro * sposta;
        return m * Matrix.CreateTranslation(perno.X, perno.Y);
    }
}

/// <summary>Un'animazione CSS: durata, ritardo, curva, ripetizione e le sue chiavi.</summary>
sealed record Moto(double Durata, Curva Curva, Traccia[] Tracce)
{
    public double Ritardo { get; init; }
    /// <summary>infinite</summary>
    public bool Ciclico { get; init; }
    /// <summary>alternate: un giro avanti, uno indietro</summary>
    public bool Alterna { get; init; }
    /// <summary>fill-mode both: tiene la posa finale (e la prima durante il ritardo)</summary>
    public bool Tiene { get; init; }
    /// <summary>Vero quando nel CSS il rotate viene prima del translate.</summary>
    public bool RuotaPrima { get; init; }

    /// <summary>null = posa a riposo.</summary>
    public Posa? Posa(double tempo)
    {
        var locale = tempo - Ritardo;
        if (locale < 0) return Tiene ? Valori(0) : null;
        if (Ciclico)
        {
            var giri = Math.Floor(locale / Durata);
            var p = locale / Durata - giri;
            if (Alterna && (int)giri % 2 == 1) p = 1 - p;
            return Valori(p);
        }
        if (locale >= Durata) return Tiene ? Valori(1) : null;
        return Valori(locale / Durata);
    }

    Posa Valori(double p)
    {
        var posa = new Posa();
        foreach (var traccia in Tracce)
        {
            var v = traccia.Valore(p, Curva);
            switch (traccia.Canale)
            {
                case Canale.Dx: posa.Dx = v; break;
                case Canale.Dy: posa.Dy = v; break;
                case Canale.Giro: posa.Giro = v; break;
                case Canale.Scala: posa.Sx = v; posa.Sy = v; break;
                case Canale.Sx: posa.Sx = v; break;
                case Canale.Sy: posa.Sy = v; break;
                case Canale.Sghembo: posa.Sghembo = v; break;
                case Canale.Opacita: posa.Opacita = v; break;
            }
        }
        return posa;
    }

    // I movimenti della tavola, uno per classe CSS.
    static Traccia T(Canale c, (double, double)[] chiavi, double riposo) => new(c, chiavi, riposo);

    /// <summary>.k-crown: corona .7s</summary>
    public static readonly Moto Corona = new(0.7, Curva.Molla, [T(Canale.Dy, [(0.4, -2), (0.7, 0)], 0), T(Canale.Giro, [(0.4, -7), (0.7, 4)], 0)]);
    /// <summary>.k-tw, .k-small, .k-spark: brilla</summary>
    public static Moto Brilla(double durata, double ritardo, bool tiene) =>
        new(durata, Curva.EaseOut, [T(Canale.Scala, [(0.4, 1.5)], 1)]) { Ritardo = ritardo, Tiene = tiene };
    /// <summary>.k-big: giro .8s</summary>
    public static readonly Moto Giro = new(0.8, Curva.Giro, [T(Canale.Giro, [(1, 90)], 0)]);
    /// <summary>.k-steam: vapore 1.4s infinito</summary>
    public static Moto Vapore(double ritardo) =>
        new(1.4, Curva.EaseInOut, [T(Canale.Dy, [(0, 1), (1, -3)], 0), T(Canale.Opacita, [(0, 0.2), (0.5, 1), (1, 0)], 1)]) { Ritardo = ritardo, Ciclico = true };
    /// <summary>Il diamante: un piccolo salto con un filo di giro, .8s</summary>
    public static readonly Moto Gemma = new(0.8, Curva.Molla, [T(Canale.Dy, [(0.35, -1.6), (0.7, 0.3)], 0), T(Canale.Giro, [(0.35, -5), (0.7, 2)], 0)]);
    /// <summary>La luce che passa su una faccia del diamante: un velo bianco che sale e scende, una faccia dopo l'altra.</summary>
    public static Moto LuceFaccia(int turno) => new(0.9, Curva.EaseInOut, [T(Canale.Opacita, [(0, 0), (0.4, 0.3), (1, 0)], 0)]) { Ritardo = turno * 0.07 };
    /// <summary>Il riflesso del diamante: si spegne mentre passa la luce e torna.</summary>
    public static readonly Moto Riflesso = new(0.9, Curva.EaseOut, [T(Canale.Opacita, [(0, 0.85), (0.3, 0), (0.6, 0.95), (1, 0.9)], 0.9)]) { Tiene = true };
    /// <summary>.k-l, .k-r: le parentesi si allargano</summary>
    public static Moto Parentesi(double dx) => new(0.6, Curva.EaseInOut, [T(Canale.Dx, [(0.5, dx)], 0)]);
    /// <summary>.k-sl: barra</summary>
    public static readonly Moto Barra = new(0.6, Curva.EaseInOut, [T(Canale.Giro, [(0.5, 22)], 0)]);
    /// <summary>.k-leaf: foglia 1.1s</summary>
    public static readonly Moto Foglia = new(1.1, Curva.EaseInOut, [T(Canale.Giro, [(0.25, -12), (0.55, 7), (0.8, -3)], 0)]);
    /// <summary>.k-tro, .k-box: salto .6s</summary>
    public static readonly Moto Salto = new(0.6, Curva.Molla, [T(Canale.Dy, [(0.4, -3), (0.75, 0.5)], 0)]);
    /// <summary>.k-cf: coriandolo .8s</summary>
    public static Moto Coriandolo(double dx, double ritardo) => new(0.8, Curva.EaseOut,
        [T(Canale.Opacita, [(0, 0), (0.3, 1), (1, 0)], 0), T(Canale.Dx, [(0, 0), (1, dx)], 0), T(Canale.Dy, [(0, 3), (1, -4)], 0), T(Canale.Giro, [(0, 0), (1, 140)], 0)])
    { Ritardo = ritardo };
    /// <summary>.k-med: pendolo 1.2s</summary>
    public static readonly Moto Pendolo = new(1.2, Curva.EaseOut, [T(Canale.Giro, [(0.15, 15), (0.38, -11), (0.6, 6), (0.8, -2)], 0)]);
    /// <summary>.k-ros: ruota .7s</summary>
    public static readonly Moto Ruota = new(0.7, Curva.Giro, [T(Canale.Giro, [(1, 45)], 0)]);
    /// <summary>.k-vin: disco 1.3s infinito</summary>
    public static readonly Moto Disco = new(1.3, Curva.Lineare, [T(Canale.Giro, [(0, 0), (1, 360)], 0)]) { Ciclico = true };
    /// <summary>.k-fl: fiamma .5s infinita, avanti e indietro</summary>
    public static readonly Moto Fiamma = new(0.5, Curva.EaseInOut,
        [T(Canale.Sy, [(0, 1), (0.33, 1.09), (0.66, 0.95), (1, 1.05)], 1), T(Canale.Sghembo, [(0, 0), (0.33, -3), (0.66, 2), (1, -1)], 0)])
    { Ciclico = true, Alterna = true };
    /// <summary>.k-c1, .k-c2, .k-c3: il ventaglio del curatore, resta aperto</summary>
    public static Moto Ventaglio(double giro, double dx = 0, double dy = 0) => new(0.6, Curva.Molla,
        [T(Canale.Giro, [(1, giro)], 0), T(Canale.Dx, [(1, dx)], 0), T(Canale.Dy, [(1, dy)], 0)])
    { Tiene = true, RuotaPrima = true };
    /// <summary>.k-hp: cenno 1s</summary>
    public static readonly Moto Cenno = new(1, Curva.EaseInOut, [T(Canale.Giro, [(0.2, -9), (0.45, 8), (0.7, -5), (0.9, 2)], 0)]);
    /// <summary>.k-fll, .k-flr: le alette della scatola si alzano e restano su</summary>
    public static Moto Aletta(double giro) => new(0.6, Curva.EaseOut, [T(Canale.Giro, [(1, giro)], 0)]) { Tiene = true };
}

// MARK: - I disegni

static class CatalogoBadge
{
    public static DisegnoDelBadge Disegno(string id, int? livello)
    {
        if (id == "member") return Tutti.TryGetValue($"member{Math.Min(3, Math.Max(1, livello ?? 1))}", out var m) ? m : Sigillo;
        return Tutti.TryGetValue(id, out var d) ? d : Sigillo;
    }

    static readonly DisegnoDelBadge Sigillo = new(Fa.Sigillo());

    static readonly Dictionary<string, DisegnoDelBadge> Tutti = new()
    {
        ["founder"] = new(Fa.Founder()),
        ["founder_friend"] = new(Fa.FounderFriend()),
        ["early_supporter"] = new(Fa.EarlySupporter()),
        ["supporter"] = new(Fa.Supporter()),
        ["member1"] = new(Fa.Brillante(1)),
        ["member2"] = new(Fa.Brillante(2)),
        ["member3"] = new(Fa.Brillante(3)),
        ["contributor"] = new(Fa.Contributor()),
        ["season_champion"] = new(Fa.SeasonChampion()),
        ["season_podium"] = new(Fa.SeasonPodium()),
        ["season_top10"] = new(Fa.SeasonTop10()),
        ["minutes_1k"] = new(Fa.Vinile(Fa.Vin, 0x4A4E5A, 0x8DB5F2, 0x5E6372, null)),
        ["minutes_10k"] = new(Fa.Vinile(Fa.Vin, 0x4A4E5A, 0xF49AC1, 0x6E7384, 0x4A4E5A)),
        ["minutes_100k"] = new(Fa.Vinile(Fa.VinOro, 0xB8861F, 0xFFF0C2, 0xFFE08A, 0xB8861F)),
        ["streak_7"] = new(Fa.Streak7()),
        ["streak_30"] = new(Fa.Streak30()),
        ["streak_100"] = new(Fa.Streak100()),
        ["curator"] = new(Fa.Curator()),
        ["curator_100"] = new(Fa.Curator100()),
        ["curator_1k"] = new(Fa.Curator1k()),
        ["host"] = new(Fa.Host()),
        ["mover"] = new(Fa.Mover()),
    };

    /// <summary>Tutte le forme scritte come percorsi svg, per la prova che le legge.</summary>
    public static IEnumerable<string> Percorsi => Fa.Letti;
}

/// <summary>Gli attrezzi per comporre i disegni, con i nomi e le misure della tavola.</summary>
static class Fa
{
    // i colori e le sfumature dei <defs> della tavola
    static Color Rgb(uint hex) => Color.FromRgb((byte)(hex >> 16), (byte)(hex >> 8), (byte)hex);
    static Vernice Tinta(uint hex) => new Vernice.Tinta(Rgb(hex));
    static Vernice Sfuma(uint da, uint a, double? y1 = null, double? y2 = null) => new Vernice.Sfumatura(Rgb(da), Rgb(a), y1, y2);

    static readonly Vernice Oro = Sfuma(0xFFDD80, 0xE8A62C, 3, 20);       // gGold
    static readonly Vernice OroScuro = Sfuma(0xD99A26, 0xB07410);         // gGoldD
    static readonly Vernice Rosa = Sfuma(0xFFBBD8, 0xEC78AE);             // gPink
    static readonly Vernice FogliaChiara = Sfuma(0xBDE8C1, 0x7DC287);     // gLeaf
    static readonly Vernice FogliaScura = Sfuma(0x95D09C, 0x5EA369);      // gLeafD
    static readonly Vernice Tazza = Sfuma(0xF3C895, 0xD0965A);            // gCup
    static readonly Vernice Esagono = Sfuma(0xABCBFF, 0x6A97E6);          // gHex
    static readonly Vernice Fuoco = Sfuma(0xFFB372, 0xEC6A30, 3, 20);     // gFlame
    static readonly Vernice FuocoRosso = Sfuma(0xFF7C95, 0xDC345A);       // gFlameR
    static readonly Vernice Cuffie = Sfuma(0xBDEEDC, 0x7CC8AC);           // gHp
    static readonly Vernice Scatola = Sfuma(0xEED8A8, 0xCFAF72);          // gBox
    static readonly Vernice Curatore = Sfuma(0xE8DEFC, 0xC2AEF0);         // gCur
    static readonly Vernice Argento = Sfuma(0xE4E9F1, 0xA9B3C5);          // gSilver
    static readonly Vernice Bronzo = Sfuma(0xF4C49A, 0xD58B57, 3, 16);    // gBronze
    public static readonly Vernice Vin = Sfuma(0x40444E, 0x202228);       // gVin
    public static readonly Vernice VinOro = Sfuma(0xF7CB62, 0xD29524);    // gVinG

    // le forme
    public static readonly List<string> Letti = [];
    static Geometry P(string d) { Letti.Add(d); return Geometry.Parse(d); }

    /// <summary>st() della tavola: la stella concava a quattro punte.</summary>
    static Geometry Stella(double cx, double cy, double r, double k = 0.2)
    {
        var g = new StreamGeometry();
        using var c = g.Open();
        c.BeginFigure(new Point(cx, cy - r), true);
        c.QuadraticBezierTo(new Point(cx + k * r, cy - k * r), new Point(cx + r, cy));
        c.QuadraticBezierTo(new Point(cx + k * r, cy + k * r), new Point(cx, cy + r));
        c.QuadraticBezierTo(new Point(cx - k * r, cy + k * r), new Point(cx - r, cy));
        c.QuadraticBezierTo(new Point(cx - k * r, cy - k * r), new Point(cx, cy - r));
        c.EndFigure(true);
        return g;
    }
    static Geometry Cerchio(double cx, double cy, double r) => new EllipseGeometry(new Rect(cx - r, cy - r, r * 2, r * 2));
    static Geometry Rett(double x, double y, double w, double h, double rx = 0) => new RectangleGeometry(new Rect(x, y, w, h), rx, rx);
    static Geometry Poligono(IReadOnlyList<Point> punti)
    {
        var g = new StreamGeometry();
        using var c = g.Open();
        c.BeginFigure(punti[0], true);
        foreach (var p in punti.Skip(1)) c.LineTo(p);
        c.EndFigure(true);
        return g;
    }

    // i nodi
    static Nodo Forma(Geometry g, Vernice v) => new Strato(g, v, null);
    /// <summary>Solo tratto, senza riempimento. In SVG il tratto parte con punta piatta e giunto ad angolo.</summary>
    static Nodo Linea(Geometry g, uint colore, double spessore, PenLineCap punta = PenLineCap.Flat, PenLineJoin giunto = PenLineJoin.Miter) =>
        new Strato(g, null, new Tratto(Rgb(colore), spessore, punta, giunto));
    static Nodo Muove(Moto moto, double x, double y, Nodo[] figli, double opacita = 1) => new Gruppo(moto, new Point(x, y), Matrix.Identity, opacita, figli);

    // le tre fiamme della tavola
    const string Fuori = "M12 2.6c.9 3.6 6 5.8 6 11.2a6 6 0 0 1-12 0c0-3.3 2.4-4.6 2.9-7.3 1.3 1 2 2.4 2 3.9 1.4-1.6 1.7-4.6 1.1-7.8z";
    const string Mezzo = "M12 7.4c.7 2.4 4.4 4 4.4 7.8a4.4 4.4 0 0 1-8.8 0c0-2.3 1.6-3.1 2.1-5 .9.7 1.4 1.7 1.4 2.8 1-1.2 1.2-3.3.9-5.6z";
    const string Cuore = "M12 12.4c1.4 1.4 3 2.4 3 4.2a3 3 0 0 1-6 0c0-1.5 1-2.3 1.5-3.5.6.5.9 1.2.9 2 .6-.8.8-1.7.6-2.7z";

    // MARK: ognuno dei badge

    public static Nodo[] Founder() =>
    [
        Muove(Moto.Corona, 12, 20, [
            Forma(P("M3.2 8.6 7.6 12.4 12 5.2l4.4 7.2 4.4-3.8-1.6 8.6H4.8z"), Oro),
            Forma(P("M4.8 17.2h14.4l-.5 2.6a1 1 0 0 1-1 .8H6.3a1 1 0 0 1-1-.8z"), OroScuro),
            Muove(Moto.Brilla(0.7, 0, true), 3.2, 8.6, [Forma(Cerchio(3.2, 8.6, 1.6), Oro)]),
            Muove(Moto.Brilla(0.7, 0.08, true), 12, 5.2, [Forma(Cerchio(12, 5.2, 1.7), Oro)]),
            Muove(Moto.Brilla(0.7, 0.16, true), 20.8, 8.6, [Forma(Cerchio(20.8, 8.6, 1.6), Oro)]),
            Forma(P("M12 11.4l1.4 2-1.4 2-1.4-2z"), Tinta(0xE5604D)),
        ]),
    ];

    /// <summary>
    /// GOAT (id founder_friend): la capra Rosa della tavola del badge GOAT (scelta di carpa, 11 dicembre 2026). Testa di
    /// fronte nel rosa del badge di prima, corna d'oro, barbetta e la stellina di prima. Passandoci sopra scuote la testa
    /// e la stella brilla.
    /// </summary>
    public static Nodo[] FounderFriend()
    {
        var corno = Sfuma(0xFFE39A, 0xDE9C2A);
        static Geometry Narice(double cx) => new EllipseGeometry(new Rect(cx - 0.45, 16.04, 0.9, 0.72));
        return
        [
            Muove(Moto.Cenno, 12, 20, [
                Forma(P("M9.6 7.2C9 5.1 7.6 3.8 5.6 3.4c1.1 1.1 1.8 2.6 2.1 4.6z"), corno),
                Forma(P("M14.4 7.2c.6-2.1 2-3.4 4-3.8-1.1 1.1-1.8 2.6-2.1 4.6z"), corno),
                Forma(P("M7.8 9.6C6 8.9 3.9 9.3 2.4 10.8c1.7 1.1 3.8 1.1 5.6.2z"), Tinta(0xE56CA2)),
                Forma(P("M16.2 9.6c1.8-.7 3.9-.3 5.4 1.2-1.7 1.1-3.8 1.1-5.6.2z"), Tinta(0xE56CA2)),
                Forma(P("M10.7 18.2c.2 1.8.7 3.2 1.3 4 .6-.8 1.1-2.2 1.3-4z"), Tinta(0xD9558F)),
                Forma(P("M7.3 8.8c0-1.9 2-2.7 4.7-2.7s4.7.8 4.7 2.7c0 3.6-1.2 6.6-2.3 8.5-.6 1.1-1.4 1.6-2.4 1.6s-1.8-.5-2.4-1.6c-1.1-1.9-2.3-4.9-2.3-8.5z"), Rosa),
                Forma(Rett(8.9, 10.8, 1.9, 1, 0.5), Tinta(0x5B1D3B)),
                Forma(Rett(13.2, 10.8, 1.9, 1, 0.5), Tinta(0x5B1D3B)),
                Forma(Narice(11.1), Tinta(0xA83A6C)),
                Forma(Narice(12.9), Tinta(0xA83A6C)),
            ]),
            Muove(Moto.Brilla(0.6, 0.1, false), 21.2, 6.4, [Forma(Stella(21.2, 6.4, 2), Tinta(0xD9558F))]),
        ];
    }

    public static Nodo[] EarlySupporter() =>
    [
        Linea(P("M3.2 20.8 5.8 18.2"), 0x4E8456, 1.7, PenLineCap.Round),
        Muove(Moto.Foglia, 5.4, 18.6, [
            Forma(P("M5 19C5 10.2 10.2 5 19 5c0 8.8-5.2 14-14 14z"), FogliaChiara),
            Forma(P("M5 19C5 10.2 10.2 5 19 5z"), FogliaScura),
            Linea(P("M5.8 18.2 14.8 9.2"), 0x4E8456, 1.4, PenLineCap.Round),
        ]),
    ];

    public static Nodo[] Supporter() =>
    [
        Muove(Moto.Vapore(0), 0, 0, [Linea(P("M9.6 7.6c-1.1-1 .9-2 0-3.4"), 0xC9A27E, 1.5, PenLineCap.Round)]),
        Muove(Moto.Vapore(0.35), 0, 0, [Linea(P("M13.2 7.6c-1.1-1 .9-2 0-3.4"), 0xC9A27E, 1.5, PenLineCap.Round)]),
        Linea(P("M17 11.2h1.2a2.3 2.3 0 0 1 0 4.6h-1.6"), 0xC98F55, 1.8),
        Forma(P("M4.6 9.6h12.8v4.2a5 5 0 0 1-5 5h-2.8a5 5 0 0 1-5-5z"), Tazza),
        Forma(P("M4.6 9.6h12.8v1.9H4.6z"), Tinta(0x7A4A2C)),
        Forma(Rett(2.8, 19.6, 16.4, 1.8, 0.9), Tinta(0xC98F55)),
    ];

    /// <summary>
    /// Il diamante dei membri, taglio brillante visto di lato: corona in alto, punta in basso, ogni faccia col suo tono
    /// (dal più chiaro al più scuro) e un riflesso bianco netto. Ametista, zaffiro, rubino; dal secondo livello la punta
    /// ha una faccia in più, al terzo c'è il lampo. Passandoci sopra fa un salto e la luce corre sulle facce.
    /// </summary>
    public static Nodo[] Brillante(int livello)
    {
        uint[] toni = livello switch
        {
            1 => [0xF3EEFF, 0xD8CDFF, 0xB9A7F8, 0x937AE7, 0x6B53C6],
            2 => [0xECF3FF, 0xC5D8FF, 0x95B6FA, 0x6088ED, 0x3E60CC],
            _ => [0xFFF0F7, 0xFFC9DF, 0xF89CC4, 0xE3659F, 0xB63F79],
        };
        Point g = new(3.2, 9.4), h = new(20.8, 9.4), punta = new(12, 21.4);
        static Point Pt(double x, double y) => new(x, y);
        var facce = new List<(Point[] Punti, int Tono, int Turno)>
        {
            ([g, Pt(7.8, 4.4), Pt(9.9, 9.4)], 1, 0), ([Pt(7.8, 4.4), Pt(12, 4.4), Pt(9.9, 9.4)], 0, 1),
            ([Pt(12, 4.4), Pt(14.1, 9.4), Pt(9.9, 9.4)], 1, 2), ([Pt(12, 4.4), Pt(16.2, 4.4), Pt(14.1, 9.4)], 2, 3),
            ([Pt(16.2, 4.4), h, Pt(14.1, 9.4)], 3, 4),
        };
        if (livello == 1)
            facce.AddRange([([g, Pt(9.9, 9.4), punta], 2, 1), ([Pt(9.9, 9.4), Pt(14.1, 9.4), punta], 1, 2), ([Pt(14.1, 9.4), h, punta], 4, 4)]);
        else
            facce.AddRange([([g, Pt(7.4, 9.4), punta], 2, 0), ([Pt(7.4, 9.4), Pt(12, 9.4), punta], 1, 1),
                            ([Pt(12, 9.4), Pt(16.6, 9.4), punta], 3, 3), ([Pt(16.6, 9.4), h, punta], 4, 4)]);
        var pietra = new List<Nodo>();
        foreach (var (punti, tono, turno) in facce)
        {
            var forma = Poligono(punti);
            // il tratto dello stesso colore chiude i fili di fondo fra una faccia e l'altra
            pietra.Add(new Strato(forma, Tinta(toni[tono]), new Tratto(Rgb(toni[tono]), 0.35, PenLineCap.Round, PenLineJoin.Round)));
            pietra.Add(Muove(Moto.LuceFaccia(turno), 12, 12, [Forma(forma, Tinta(0xFFFFFF))], opacita: 0));
        }
        pietra.Add(Muove(Moto.Riflesso, 12, 12, [Forma(P("M8.9 5.4H11L9.5 7.9Z"), Tinta(0xFFFFFF))], opacita: 0.9));
        var nodi = new List<Nodo> { Muove(Moto.Gemma, 12, 13, pietra.ToArray()) };
        if (livello >= 3)
            nodi.Add(Muove(Moto.Brilla(0.6, 0.25, false), 20.4, 3.4, [Forma(Stella(20.4, 3.4, 2.6), Tinta(0xFFE6F1))]));
        return nodi.ToArray();
    }

    public static Nodo[] Contributor() =>
    [
        Forma(P("M12 2.4l8.6 4.9v9.4L12 21.6l-8.6-4.9V7.3z"), Esagono),
        Muove(Moto.Parentesi(-1.6), 0, 0, [Linea(P("M9.6 8.8 6.9 12l2.7 3.2"), 0x173761, 1.8, PenLineCap.Round, PenLineJoin.Round)]),
        Muove(Moto.Parentesi(1.6), 0, 0, [Linea(P("M14.4 8.8l2.7 3.2-2.7 3.2"), 0x173761, 1.8, PenLineCap.Round, PenLineJoin.Round)]),
        Muove(Moto.Barra, 12, 12, [Linea(P("M13 8.4 11 15.6"), 0x173761, 1.8, PenLineCap.Round)]),
    ];

    public static Nodo[] SeasonChampion() =>
    [
        Muove(Moto.Salto, 12, 21, [
            Linea(P("M7.4 6.4H5.2a2.7 2.7 0 0 0 2.6 4.4M16.6 6.4h2.2a2.7 2.7 0 0 1-2.6 4.4"), 0xC98F1E, 1.6),
            Forma(P("M7 3.6h10V9a5 5 0 0 1-10 0z"), Oro),
            Forma(P("M10.9 13.6h2.2v3.2h-2.2z"), OroScuro),
            Forma(Rett(7.6, 16.6, 8.8, 3.8, 1.1), OroScuro),
            Forma(Stella(12, 8.2, 2.8), Tinta(0xFFE7A3)),
        ]),
        Muove(Moto.Coriandolo(-2, 0), 4.4, 4.6, [Forma(Rett(3.6, 3.8, 1.7, 1.7), Tinta(0xF49AC1))], opacita: 0),
        Muove(Moto.Coriandolo(2, 0.06), 19.6, 3.4, [Forma(Rett(18.8, 2.6, 1.7, 1.7), Tinta(0x8DB5F2))], opacita: 0),
        Muove(Moto.Coriandolo(3, 0.12), 20.8, 10.2, [Forma(Rett(20, 9.4, 1.6, 1.6), Tinta(0x9FD3A5))], opacita: 0),
    ];

    public static Nodo[] SeasonPodium() =>
    [
        Muove(Moto.Pendolo, 12, 2.5, [
            Forma(P("M7 2.5h3.6l2.6 6.2-3 1.4z"), Tinta(0x6F8FF0)),
            Forma(P("M17 2.5h-3.6l-2.6 6.2 3 1.4z"), Tinta(0x4F6FD6)),
            Forma(Cerchio(12, 15, 6.4), Argento),
            Forma(Cerchio(12, 15, 4.5), Tinta(0xE3E8F0)),
            Forma(Stella(12, 15, 3.2), Tinta(0x8F9BB2)),
        ]),
    ];

    /// <summary>Gli otto petali della coccarda, con le coordinate arrotondate a due cifre come nella tavola.</summary>
    static Nodo[] Petali(double cx, double cy, Vernice vernice) => Enumerable.Range(0, 8).Select(i =>
    {
        var a = i * 45.0;
        var x = Math.Round((cx + 5.1 * Math.Cos(a * Math.PI / 180)) * 100, MidpointRounding.AwayFromZero) / 100;
        var y = Math.Round((cy + 5.1 * Math.Sin(a * Math.PI / 180)) * 100, MidpointRounding.AwayFromZero) / 100;
        return Forma(Cerchio(x, y, 2.9), vernice);
    }).ToArray();

    public static Nodo[] SeasonTop10() =>
    [
        Forma(P("M8.6 14.2 6.6 21.4l2.7-1.3 1.7 2.2 1.3-6.8z"), Tinta(0xB86E40)),
        Forma(P("M15.4 14.2l2 7.2-2.7-1.3-1.7 2.2-1.3-6.8z"), Tinta(0xCF8957)),
        Muove(Moto.Ruota, 12, 10, [.. Petali(12, 10, Bronzo), Forma(Cerchio(12, 10, 5.6), Bronzo), Forma(Cerchio(12, 10, 3.4), Tinta(0xC47E4E))]),
    ];

    /// <summary>vinile() della tavola: i dischi dei minuti di ascolto.</summary>
    public static Nodo[] Vinile(Vernice disco, uint solco, uint etichetta, uint riflesso, uint? solcoInterno)
    {
        var nodi = new List<Nodo> { Forma(Cerchio(12, 12, 9.6), disco), Linea(Cerchio(12, 12, 7.6), solco, 1) };
        if (solcoInterno is uint s) nodi.Add(Linea(Cerchio(12, 12, 5.6), s, 1));
        nodi.AddRange([
            Forma(Cerchio(12, 12, 3.6), Tinta(etichetta)),
            Forma(Cerchio(12, 12, 1), Tinta(0x202228)),
            Linea(P("M12 2.4a9.6 9.6 0 0 1 6.8 2.8"), riflesso, 1.3, PenLineCap.Round),
        ]);
        return [Muove(Moto.Disco, 12, 12, nodi.ToArray())];
    }

    public static Nodo[] Streak7()
    {
        // la fiamma piccola: translate(1.8 2.8) scale(.85) dentro il gruppo che si muove
        var piccola = Matrix.CreateScale(0.85, 0.85) * Matrix.CreateTranslation(1.8, 2.8);
        return [Muove(Moto.Fiamma, 12, 20, [new Gruppo(null, default, piccola, 1, [Forma(P(Fuori), Fuoco)])])];
    }

    public static Nodo[] Streak30() => [Muove(Moto.Fiamma, 12, 20, [Forma(P(Fuori), Fuoco), Forma(P(Cuore), Tinta(0xFFD36B))])];

    public static Nodo[] Streak100() =>
        [Muove(Moto.Fiamma, 12, 20, [Forma(P(Fuori), FuocoRosso), Forma(P(Mezzo), Tinta(0xF28B50)), Forma(P(Cuore), Tinta(0xFFD36B))])];

    /// <summary>
    /// Le tre carte del curatore, che si aprono a ventaglio. Il terzo livello ha una scintilla sull'angolo in alto a
    /// destra della carta dietro: viaggia con la carta e brilla come quella di "member" 3.
    /// </summary>
    static Nodo[] Carte(uint dietro, uint mezzo, Vernice davanti, uint gioca, uint? scintilla = null)
    {
        var ultima = new List<Nodo> { Forma(Rett(9, 3, 12, 12, 2.6), Tinta(dietro)) };
        if (scintilla is uint s) ultima.Add(Muove(Moto.Brilla(0.6, 0.25, false), 20.2, 3.8, [Forma(Stella(20.2, 3.8, 2.9), Tinta(s))]));
        return
        [
            Muove(Moto.Ventaglio(14, 1.5, -1), 15, 9, ultima.ToArray()),
            Muove(Moto.Ventaglio(4), 12, 12, [Forma(Rett(6, 6, 12, 12, 2.6), Tinta(mezzo))]),
            Muove(Moto.Ventaglio(-8, -1, 0.5), 9, 15, [Forma(Rett(3, 9, 12, 12, 2.6), davanti), Forma(P("M7.7 12.4v5.2l4.4-2.6z"), Tinta(gioca))]),
        ];
    }

    /// <summary>10 persone seguono una sua playlist: lavanda, come nella tavola.</summary>
    public static Nodo[] Curator() => Carte(0x8E6FE0, 0xB39AEC, Curatore, 0x6A4CC2);
    /// <summary>100 persone: azzurro acqua.</summary>
    public static Nodo[] Curator100() => Carte(0x3E8FB0, 0x6FB3D2, Sfuma(0xCDEBF7, 0x9FD3EA), 0x1F5F80);
    /// <summary>1.000 persone: oro, con la scintilla.</summary>
    public static Nodo[] Curator1k() => Carte(0xC98F1E, 0xE9B949, Sfuma(0xFFE7A3, 0xF2C14E), 0x8A5A0A, 0xFFE7A3);

    public static Nodo[] Host() =>
    [
        Muove(Moto.Cenno, 12, 13, [
            Linea(P("M4.8 14.4V12a7.2 7.2 0 0 1 14.4 0v2.4"), 0x5FAE93, 2, PenLineCap.Round),
            Forma(Rett(3, 13, 5, 7.6, 2.1), Cuffie),
            Forma(Rett(16, 13, 5, 7.6, 2.1), Cuffie),
            Forma(Rett(5.8, 14.6, 2.2, 4.4, 1.1), Tinta(0x5FAE93)),
            Forma(Rett(16, 14.6, 2.2, 4.4, 1.1), Tinta(0x5FAE93)),
        ]),
    ];

    public static Nodo[] Mover() =>
    [
        Muove(Moto.Salto, 12, 21, [
            Muove(Moto.Aletta(-38), 4, 9.6, [Forma(P("M4 9.6 2.4 6.4h8.2L12 9.6z"), Tinta(0xCDB078))]),
            Muove(Moto.Aletta(38), 20, 9.6, [Forma(P("M20 9.6l1.6-3.2h-8.2L12 9.6z"), Tinta(0xBFA067))]),
            Forma(P("M4 9.6h16v9.2a1.4 1.4 0 0 1-1.4 1.4H5.4A1.4 1.4 0 0 1 4 18.8z"), Scatola),
            Forma(P("M10.6 9.6h2.8v4.4h-2.8z"), Tinta(0xB8955A)),
        ]),
    ];

    /// <summary>Per un badge che l'app non conosce ancora: un sigillo grigio a otto lobi, nello stile degli altri.</summary>
    public static Nodo[] Sigillo()
    {
        var grigio = Sfuma(0xD3D8E1, 0x9AA4B5, 3, 21);
        return [Muove(Moto.Ruota, 12, 12, [.. Petali(12, 12, grigio), Forma(Cerchio(12, 12, 5.6), grigio), Forma(Cerchio(12, 12, 3.4), Tinta(0x8C96A8))])];
    }
}
