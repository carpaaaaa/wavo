// Traduzione di apps/mac/Sources/App/Viste/VistaSuono.swift. Su Windows l'equalizzatore agisce anche sul lettore
// web (in WebView2 l'audio della pagina passa da Web Audio): la riga «Equalizer on the web player» del Mac, che chiede
// il permesso di registrare l'audio del Mac, qui non serve.
using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using App.Design;
using App.Stato;
using static App.Design.Ui;

namespace App.Viste;

/// <summary>La pagina del suono: equalizzatore con le curve pronte, dissolvenza, volume uniforme.</summary>
public sealed class VistaSuono : PaginaCheScorre
{
    Suono Suono => App.Suono;

    // i pezzi che si trascinano restano gli stessi quando la pagina si rifà, se no la presa si perderebbe a metà gesto
    readonly Cursori cursori;
    readonly Cursore dissolvenza;
    readonly TextBlock valore = Testo("", 13, Peso.Medio, "Inchiostro2").Cifre();

    public VistaSuono(AppModel app) : base(app)
    {
        cursori = new Cursori(app.Suono) { Height = 250 };
        dissolvenza = new Cursore(app.Suono.Dissolvenza, 0, 12, 1, "Crossfade") { Cambiato = v => app.Suono.Dissolvenza = v };
        // la curva scelta e l'interruttore cambiano solo i loro pezzi: la pagina intera si rifà solo per il volume uniforme
        this.Osserva(app.Suono, DisegnaCurve, nameof(Suono.Curva));
        this.Osserva(app.Suono, Accendi, nameof(Suono.Equalizzatore));
        this.Osserva(app.Suono, Ricostruisci, nameof(Suono.Volume));
        this.Osserva(app.Suono, Scrivi, nameof(Suono.Dissolvenza));
        this.Osserva(app.Suono, cursori.InvalidateVisual, nameof(Suono.Guadagni));
    }

    readonly WrapPanel curve = new() { ItemSpacing = 6, LineSpacing = 6 };

    void DisegnaCurve()
    {
        curve.Children.Clear();
        foreach (var pronta in Suono.Curve)
        {
            var scelta = Suono.Curva == pronta.Id;
            var t = Testo(pronta.En, 12, Peso.Semi, scelta ? "Fondo" : "Inchiostro2");
            t.VerticalAlignment = VerticalAlignment.Center;
            var pillola = new Border { Height = 28, Padding = new Thickness(12, 0), CornerRadius = new CornerRadius(14), Child = t }.Fondo(scelta ? "Inchiostro" : "Fondo");
            curve.Children.Add(Premi(pillola, () => Suono.Applica(pronta)));
        }
    }

    void Accendi()
    {
        cursori.Opacity = Suono.Equalizzatore ? 1 : 0.4;
        cursori.IsHitTestVisible = Suono.Equalizzatore;
    }

    void Scrivi() => valore.Text = Suono.Dissolvenza == 0 ? "Off" : $"{(int)Suono.Dissolvenza} s";

    static T Libero<T>(T c) where T : Control
    {
        (c.Parent as Panel)?.Children.Remove(c);
        return c;
    }

    protected override Thickness Margini => new(Tema.Margine, 14, Tema.Margine, Tema.SottoLettore);
    protected override bool CambiaColonne(double prima, double adesso) => false;

    protected override Control Costruisci()
    {
        // a sinistra l'equalizzatore
        var titolo = Testo("Equalizer", 15, Peso.Grassetto);
        titolo.VerticalAlignment = VerticalAlignment.Center;
        var testa = FilaLarga(8, titolo.Allarga(), new Interruttore(Suono.Equalizzatore, "Equalizer", v => Suono.Equalizzatore = v));
        DisegnaCurve();
        Accendi();
        var sinistra = new Border
        {
            Padding = new Thickness(18), CornerRadius = new CornerRadius(Tema.Raggio), VerticalAlignment = VerticalAlignment.Top,
            Child = Pila(14, testa, Libero(curve), Libero(cursori)),
        }.Fondo("Piano");

        // a destra dissolvenza, volume uniforme e le scelte che si accendono e si spengono
        Scrivi();
        (valore.Parent as Grid)?.Children.Remove(valore);
        var dissolvenza = Pila(8, FilaLarga(8, Testo("Crossfade", 13, Peso.Semi).Allarga(), valore), Libero(this.dissolvenza));
        var volume = Pila(8, Testo("Normalize volume", 13, Peso.Semi),
                          new Segmenti<VolumeUniforme>(Enum.GetValues<VolumeUniforme>().Select(v => (v, Stato.Suono.Nome(v))).ToList(), Suono.Volume, v => Suono.Volume = v));
        var destra = new Border
        {
            Width = 300, Padding = new Thickness(18), CornerRadius = new CornerRadius(Tema.Raggio), VerticalAlignment = VerticalAlignment.Top,
            Child = Pila(18, dissolvenza, volume,
                         Riga("Gapless albums", "No crossfade within the same album", Suono.AlbumSenzaPause, v => Suono.AlbumSenzaPause = v),
                         Riga("Remember for each output", "Headphones and speakers each keep their own curve", Suono.RicordaPerUscita, v => Suono.RicordaPerUscita = v)),
        }.Fondo("Piano");
        var fila = FilaLarga(20, sinistra.Allarga(), destra);
        return fila;
    }

    static Control Riga(string titolo, string sotto, bool valore, Action<bool> cambia)
    {
        var righe = Pila(2, Testo(titolo, 13, Peso.Semi), Testo(sotto, 12, Peso.Medio, "Inchiostro2", righe: 3));
        righe.VerticalAlignment = VerticalAlignment.Center;
        // sul Mac fra il testo e l'interruttore c'è uno `Spacer` con lo spazio da tutte e due le parti
        righe.Margin = new Thickness(0, 0, 12, 0);
        return FilaLarga(12, righe.Allarga(), new Interruttore(valore, titolo, cambia));
    }
}

/// <summary>I dieci cursori dell'equalizzatore, con la curva che li unisce.</summary>
public sealed class Cursori : Control
{
    readonly Suono suono;
    int? banda;

    public Cursori(Suono suono)
    {
        this.suono = suono;
        Cursor = new Cursor(StandardCursorType.Hand);
        PointerPressed += (_, e) =>
        {
            var p = e.GetPosition(this);
            banda = Math.Clamp((int)(p.X / (Bounds.Width / 10)), 0, 9);
            if (e.ClickCount == 2) { suono.ImpostaBanda(banda.Value, 0); banda = null; InvalidateVisual(); return; }
            e.Pointer.Capture(this);
            Sposta(p.Y);
        };
        PointerMoved += (_, e) => { if (banda is not null && e.Pointer.Captured == this) Sposta(e.GetPosition(this).Y); };
        PointerReleased += (_, e) => { e.Pointer.Capture(null); banda = null; };
    }

    double Alto => Bounds.Height - 26;

    double Y(double valore) => Alto / 2 - valore / Suono.Limite * (Alto / 2 - 9);

    void Sposta(double y)
    {
        if (banda is not int b) return;
        suono.ImpostaBanda(b, (Alto / 2 - y) / (Alto / 2 - 9) * Suono.Limite);
        InvalidateVisual();
    }

    public override void Render(DrawingContext context)
    {
        var alto = Alto;
        var passo = Bounds.Width / 10;
        var filo = this.Pennello("Filo");
        var inchiostro = this.Pennello("Inchiostro");
        var piano = this.Pennello("Piano");
        var accento = this.Pennello("AccentoTesto");
        var tenue = this.Pennello("Inchiostro3");
        context.DrawRectangle(filo, null, new Rect(0, alto / 2, Bounds.Width, 1));
        for (var i = 0; i < 10; i++)
            context.DrawRectangle(filo, null, new RoundedRect(new Rect((i + 0.5) * passo - 2, 0, 4, alto), 2));

        // la curva
        var punti = suono.Guadagni.Select((g, i) => new Point((i + 0.5) * passo, Y(g))).ToList();
        var curva = new StreamGeometry();
        using (var c = curva.Open())
        {
            c.BeginFigure(new Point(0, punti[0].Y), false);
            c.LineTo(punti[0]);
            for (var i = 0; i + 1 < punti.Count; i++)
            {
                var (a, b) = (punti[i], punti[i + 1]);
                var m = (a.X + b.X) / 2;
                c.CubicBezierTo(new Point(m, a.Y), new Point(m, b.Y), b);
            }
            c.LineTo(new Point(Bounds.Width, punti[^1].Y));
            c.EndFigure(false);
        }
        context.DrawGeometry(null, new Pen(accento, 2, lineCap: PenLineCap.Round, lineJoin: PenLineJoin.Round), curva);

        for (var i = 0; i < 10; i++)
        {
            var p = punti[i];
            context.DrawEllipse(piano, null, p, 10, 10);
            context.DrawEllipse(inchiostro, null, p, 7, 7);
            var testo = new FormattedText(Suono.Bande[i], System.Globalization.CultureInfo.InvariantCulture, FlowDirection.LeftToRight,
                                          new Typeface(Tema.Jakarta, FontStyle.Normal, FontWeight.SemiBold), 10.5, tenue);
            context.DrawText(testo, new Point(p.X - testo.Width / 2, alto + 16 - testo.Height / 2));
        }
    }
}
