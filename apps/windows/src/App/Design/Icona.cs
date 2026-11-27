using Avalonia;
using Avalonia.Controls;
using Avalonia.Media;

namespace App.Design;

/// <summary>
/// Un simbolo dell'app nella misura e nel peso dell'app: piccolo, a tratto, mai pieno e pesante (tranne quelli pieni
/// anche sul Mac). Le forme stanno in <c>Icone.axaml</c>, disegnate come un SF Symbol a 16 punti: qui si scalano
/// alla misura chiesta, tratto compreso, come fa il carattere dei simboli sul Mac.
/// </summary>
public sealed class Icona : Control
{
    public static readonly StyledProperty<string?> NomeProperty = AvaloniaProperty.Register<Icona, string?>(nameof(Nome));
    public static readonly StyledProperty<double> MisuraProperty = AvaloniaProperty.Register<Icona, double>(nameof(Misura), 14);
    public static readonly StyledProperty<PesoIcona> PesoProperty = AvaloniaProperty.Register<Icona, PesoIcona>(nameof(Peso), PesoIcona.Medio);
    public static readonly StyledProperty<IBrush?> ColoreProperty = AvaloniaProperty.Register<Icona, IBrush?>(nameof(Colore));

    static Icona()
    {
        AffectsMeasure<Icona>(NomeProperty, MisuraProperty, PesoProperty);
        AffectsRender<Icona>(NomeProperty, MisuraProperty, PesoProperty, ColoreProperty);
    }

    public string? Nome { get => GetValue(NomeProperty); set => SetValue(NomeProperty, value); }
    public double Misura { get => GetValue(MisuraProperty); set => SetValue(MisuraProperty, value); }
    public PesoIcona Peso { get => GetValue(PesoProperty); set => SetValue(PesoProperty, value); }
    public IBrush? Colore { get => GetValue(ColoreProperty); set => SetValue(ColoreProperty, value); }

    /// <summary>Il tratto, in unità del disegno a 16 punti, per ogni peso.</summary>
    static double Tratto(PesoIcona peso) => peso switch
    {
        PesoIcona.Regolare => 1.4,
        PesoIcona.Medio => 1.6,
        PesoIcona.Semi => 1.8,
        _ => 2.05,
    };

    Geometry? Tratteggio => Cerca($"icona.{Nome}");
    Geometry? Pieno => Cerca($"icona.{Nome}.riempi");

    Geometry? Cerca(string chiave) =>
        Nome is not null && (this.TryFindResource(chiave, out var g) || (Application.Current?.TryFindResource(chiave, out g) ?? false)) ? g as Geometry : null;

    /// <summary>L'ingombro del disegno a 16 punti, tratto compreso.</summary>
    Rect Ingombro()
    {
        var mezzo = Tratto(Peso) / 2;
        Rect? r = null;
        if (Tratteggio is { } t) r = t.Bounds.Inflate(mezzo);
        if (Pieno is { } p) r = r is { } x ? x.Union(p.Bounds) : p.Bounds;
        return r ?? new Rect(0, 0, 16, 16);
    }

    double Scala => Misura / 16;

    protected override Size MeasureOverride(Size availableSize)
    {
        var r = Ingombro();
        return new Size(r.Width * Scala, r.Height * Scala);
    }

    public override void Render(DrawingContext context)
    {
        var colore = Colore ?? Brushes.Black;
        var r = Ingombro();
        var s = Scala;
        // il disegno sta al centro del controllo, qualunque misura gli diano
        var dx = (Bounds.Width - r.Width * s) / 2 - r.X * s;
        var dy = (Bounds.Height - r.Height * s) / 2 - r.Y * s;
        using (context.PushTransform(Matrix.CreateScale(s, s) * Matrix.CreateTranslation(dx, dy)))
        {
            if (Pieno is { } p) context.DrawGeometry(colore, null, p);
            if (Tratteggio is { } t)
                context.DrawGeometry(null, new Pen(colore, Tratto(Peso), lineCap: PenLineCap.Round, lineJoin: PenLineJoin.Round), t);
        }
    }
}
