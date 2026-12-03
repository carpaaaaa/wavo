using System.ComponentModel;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Presenters;
using Avalonia.Controls.Primitives;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using App.Stato;

namespace App.Design;

/// <summary>
/// Piccoli aiuti per scrivere le viste in codice con la stessa forma di SwiftUI: testi, pile, colori presi dal tema.
/// </summary>
public static class Ui
{
    /// <summary>Lega una proprietà a un colore del tema (<c>Fondo</c>, <c>Inchiostro</c>…): cambia da solo col tema.</summary>
    public static T Colore<T>(this T controllo, AvaloniaProperty proprieta, string chiave) where T : Control
    {
        controllo.Bind(proprieta, controllo.GetResourceObservable(chiave));
        return controllo;
    }

    public static T Fondo<T>(this T controllo, string chiave) where T : Control => controllo switch
    {
        Panel p => (T)(object)p.Colore(Panel.BackgroundProperty, chiave),
        Border b => (T)(object)b.Colore(Border.BackgroundProperty, chiave),
        TemplatedControl t => (T)(object)t.Colore(TemplatedControl.BackgroundProperty, chiave),
        ContentPresenter c => (T)(object)c.Colore(ContentPresenter.BackgroundProperty, chiave),
        _ => controllo,
    };

    /// <summary>
    /// Un testo dell'app: Plus Jakarta Sans, misura, peso, colore del tema e spaziatura stretta in em (come nel disegno).
    /// Di base una riga sola, coi puntini quando non ci sta.
    /// </summary>
    public static TextBlock Testo(string testo, double misura, Peso peso = Peso.Medio, string colore = "Inchiostro", double stretto = 0, int righe = 1)
    {
        var t = new TextBlock
        {
            Text = testo,
            FontFamily = Tema.Jakarta,
            FontSize = misura,
            FontWeight = peso.Spessore(),
            LetterSpacing = stretto * misura,
            TextTrimming = righe == 1 ? TextTrimming.CharacterEllipsis : TextTrimming.None,
            TextWrapping = righe == 1 ? TextWrapping.NoWrap : TextWrapping.Wrap,
            MaxLines = righe,
            // l'altezza della riga di Plus Jakarta Sans (1,26 della misura), al punto intero: quella del Mac è 1,26 al mezzo punto
            LineHeight = Math.Round(misura * 1.26),
        };
        return t.Colore(TextBlock.ForegroundProperty, colore);
    }

    /// <summary>Cifre della stessa larghezza (<c>.monospacedDigit()</c>).</summary>
    public static TextBlock Cifre(this TextBlock t)
    {
        t.FontFeatures = FontFeatureCollection.Parse("tnum");
        return t;
    }

    public static StackPanel Pila(double spazio, params Control?[] figli) => Riempi(new StackPanel { Spacing = spazio }, figli);

    public static StackPanel Fila(double spazio, params Control?[] figli) =>
        Riempi(new StackPanel { Spacing = spazio, Orientation = Orientation.Horizontal }, figli);

    public static T Riempi<T>(T pannello, IEnumerable<Control?> figli) where T : Panel
    {
        foreach (var f in figli) if (f is not null) pannello.Children.Add(f);
        return pannello;
    }

    /// <summary>Una fila che si allarga: i figli segnati con <see cref="Allarga"/> prendono lo spazio che resta.</summary>
    public static Grid FilaLarga(double spazio, params Control?[] figli)
    {
        var g = new Grid { ColumnSpacing = spazio };
        var col = 0;
        foreach (var f in figli)
        {
            if (f is null) continue;
            g.ColumnDefinitions.Add(new ColumnDefinition(f.Tag is "*" ? GridLength.Star : GridLength.Auto));
            Grid.SetColumn(f, col++);
            g.Children.Add(f);
        }
        return g;
    }

    /// <summary>Segna un figlio di <see cref="FilaLarga"/> come quello che prende lo spazio libero.</summary>
    public static T Allarga<T>(this T c) where T : Control { c.Tag = "*"; return c; }

    public static T Margine<T>(this T c, double sinistra, double sopra, double destra, double sotto) where T : Control
    {
        c.Margin = new Thickness(sinistra, sopra, destra, sotto);
        return c;
    }

    public static T Misura<T>(this T c, double? larghezza = null, double? altezza = null) where T : Control
    {
        if (larghezza is { } l) c.Width = l;
        if (altezza is { } a) c.Height = a;
        return c;
    }

    public static T Allinea<T>(this T c, HorizontalAlignment o = HorizontalAlignment.Stretch, VerticalAlignment v = VerticalAlignment.Stretch) where T : Control
    {
        c.HorizontalAlignment = o;
        c.VerticalAlignment = v;
        return c;
    }

    public static T Trasparenza<T>(this T c, double opacita) where T : Control { c.Opacity = opacita; return c; }

    /// <summary>Un pulsante senza panni intorno al contenuto.</summary>
    public static Button Premi(Control contenuto, Action azione, string? etichetta = null)
    {
        var b = new Button { Content = contenuto };
        b.Click += (_, _) => azione();
        if (etichetta is not null)
        {
            Avalonia.Automation.AutomationProperties.SetName(b, etichetta);
            ToolTip.SetTip(b, etichetta);
        }
        return b;
    }

    /// <summary>
    /// Ascolta uno stato e ridisegna quando cambia: le modifiche dello stesso giro arrivano insieme, una volta sola.
    /// Si stacca da solo quando il controllo esce dalla finestra.
    /// </summary>
    public static void Osserva(this Control controllo, INotifyPropertyChanged stato, Action ridisegna, params string[] proprieta)
    {
        var inAttesa = false;
        void Pianifica()
        {
            if (inAttesa) return;
            inAttesa = true;
            Dispatcher.UIThread.Post(() => { inAttesa = false; ridisegna(); }, DispatcherPriority.Background);
        }
        void Cambiato(object? _, PropertyChangedEventArgs e)
        {
            if (proprieta.Length > 0 && !proprieta.Contains(e.PropertyName)) return;
            Pianifica();
        }
        // fuori dalla finestra non si ascolta, quindi i cambi di allora si perdono: chi torna dentro si ridisegna. Prima il
        // guscio tenuto da parte durante esci e rientra tornava con le Impostazioni di quando era uscito (Account vuoto)
        var staccato = false;
        controllo.AttachedToVisualTree += (_, _) =>
        {
            stato.PropertyChanged -= Cambiato;
            stato.PropertyChanged += Cambiato;
            if (staccato) { staccato = false; Pianifica(); }
        };
        controllo.DetachedFromVisualTree += (_, _) => { stato.PropertyChanged -= Cambiato; staccato = true; };
        if (controllo.IsAttachedToVisualTree()) stato.PropertyChanged += Cambiato;
    }

    static bool IsAttachedToVisualTree(this Control c) => TopLevel.GetTopLevel(c) is not null;

    /// <summary>Un colore del tema per chi disegna da sé (<c>Render</c>), secondo il tema della finestra.</summary>
    public static IBrush? Pennello(this Control controllo, string chiave) =>
        controllo.TryFindResource(chiave, controllo.ActualThemeVariant, out var v) ? v as IBrush : null;

    /// <summary>Un cerchio pieno di un colore del tema.</summary>
    public static Border Cerchio(double lato, string colore) =>
        new Border { Width = lato, Height = lato, CornerRadius = new CornerRadius(lato / 2) }.Fondo(colore);
}
