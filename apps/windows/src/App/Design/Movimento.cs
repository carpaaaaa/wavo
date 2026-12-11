// I movimenti dell'app, gli stessi del Mac (Tema.molla e Tema.breve in apps/mac/Sources/App/Design/Tema.swift): una molla
// pronta e senza rimbalzo vistoso per le cose che entrano e cambiano posto, una dissolvenza breve per i passaggi del
// puntatore. Su Windows niente si muove da solo: senza questi aiuti lastre, fogli e pannelli comparivano di colpo.
using Avalonia;
using Avalonia.Animation;
using Avalonia.Animation.Easings;
using Avalonia.Controls;
using Avalonia.Media;
using Avalonia.Media.Transformation;
using Avalonia.Threading;

namespace App.Design;

/// <summary>
/// La molla di SwiftUI (<c>spring(response:dampingFraction:)</c>) come curva di Avalonia. Con i valori del Mac (0,42 e
/// 0,86) si ferma in poco più di mezzo secondo e supera il punto d'arrivo di mezzo punto percentuale: si sente, non si vede.
/// </summary>
public sealed class Molla : Easing
{
    readonly double omega, zeta, omegaSmorzata;

    public Molla(double risposta = 0.42, double smorzamento = 0.86)
    {
        omega = 2 * Math.PI / risposta;
        zeta = Math.Clamp(smorzamento, 0.05, 0.999);
        omegaSmorzata = omega * Math.Sqrt(1 - zeta * zeta);
        // il tempo in cui l'oscillazione scende sotto l'uno per mille: da lì in poi è ferma
        Durata = TimeSpan.FromSeconds(Math.Log(1000) / (zeta * omega));
    }

    /// <summary>Quanto dura, finché si ferma davvero.</summary>
    public TimeSpan Durata { get; }

    public override double Ease(double progresso)
    {
        if (progresso <= 0) return 0;
        if (progresso >= 1) return 1;
        var t = progresso * Durata.TotalSeconds;
        var inviluppo = Math.Exp(-zeta * omega * t);
        return 1 - inviluppo * (Math.Cos(omegaSmorzata * t) + zeta * omega / omegaSmorzata * Math.Sin(omegaSmorzata * t));
    }
}

/// <summary>
/// La dissolvenza fra due colori pieni, come la fa il Mac: i colori pesati per la loro opacità. Quella di Avalonia
/// (<c>BrushTransition</c>) mescola il colore senza pesarlo, e il trasparente di Avalonia è bianco a opacità zero: un
/// fondo che si accendeva passando sopra una riga passava per un grigio chiaro (80 su un fondo scuro, contro i 37
/// d'arrivo) prima di posarsi. Un fondo che non è un colore pieno (una sfumatura) cambia di colpo.
/// </summary>
public sealed class DissolvenzaColore : InterpolatingTransitionBase<IBrush?>
{
    protected override IBrush? Interpolate(double progresso, IBrush? da, IBrush? a) => Mescola(progresso, da, a);

    /// <summary>Il colore a <paramref name="progresso"/> (da 0 a 1) fra <paramref name="da"/> e <paramref name="a"/>.</summary>
    public static IBrush? Mescola(double progresso, IBrush? da, IBrush? a)
    {
        if (progresso >= 1) return a;
        if (!Pieno(da, out var c1, out var o1) || !Pieno(a, out var c2, out var o2)) return progresso <= 0 ? da : a;
        if (progresso <= 0) return da;
        var opacita = o1 + (o2 - o1) * progresso;
        if (opacita <= 0) return Brushes.Transparent;
        // ogni canale pesato per la sua opacità: il colore di un trasparente non conta
        byte Canale(byte x, byte y) => (byte)Math.Clamp(Math.Round((x * o1 + (y * o2 - x * o1) * progresso) / opacita), 0, 255);
        return new Avalonia.Media.Immutable.ImmutableSolidColorBrush(
            Color.FromArgb((byte)Math.Round(opacita * 255), Canale(c1.R, c2.R), Canale(c1.G, c2.G), Canale(c1.B, c2.B)));
    }

    /// <summary>Vero per un colore pieno (o nessun fondo, che vale trasparente): il colore e quanto copre, da 0 a 1.</summary>
    static bool Pieno(IBrush? pennello, out Color colore, out double opacita)
    {
        switch (pennello)
        {
            case null: colore = Colors.Transparent; opacita = 0; return true;
            case ISolidColorBrush pieno: colore = pieno.Color; opacita = pieno.Color.A / 255.0 * pieno.Opacity; return true;
            default: colore = default; opacita = 0; return false;
        }
    }
}

/// <summary>Gli aiuti per muovere le viste: dissolvenze, entrate, uscite e cambi di contenuto.</summary>
public static class Movimento
{
    /// <summary><c>Tema.molla</c>: per quello che entra, esce o cambia posto.</summary>
    public static readonly Molla Molla = new();
    public static TimeSpan TempoMolla => Molla.Durata;

    /// <summary><c>Tema.breve</c>: <c>easeOut</c> di 0,18 s, per i passaggi del puntatore e i cambi di colore.</summary>
    public static readonly TimeSpan Breve = TimeSpan.FromSeconds(0.18);
    /// <summary>La curva di <c>easeOut</c> di SwiftUI (una cubica 0, 0, 0,58, 1).</summary>
    public static Easing CurvaBreve => new SplineEasing(0, 0, 0.58, 1);

    /// <summary>
    /// Vero per fermare ogni movimento: le cose cambiano di colpo, al loro posto finale. Solo nelle prove (e con
    /// <c>PROVA_FERMO=1</c>). Non segue «Effetti di animazione» di Windows: molti lo spengono per le finestre di Windows,
    /// non per le app, e il Mac tiene i movimenti grandi anche con «Riduci movimento» (lo usa solo per i dettagli che si
    /// muovono da soli). Con quello spento l'app restava immobile e sembrava rotta.
    /// </summary>
    public static bool Fermo { get; set; } = Environment.GetEnvironmentVariable("PROVA_FERMO") == "1";

    // MARK: Transizioni che restano sul controllo

    /// <summary>
    /// L'opacità del controllo cambia con una dissolvenza breve invece che di colpo: i fondi che si alzano al passaggio
    /// del puntatore, le icone che si accendono, i pezzi che compaiono. Si può chiamare più volte.
    /// </summary>
    public static T Morbido<T>(this T controllo, double secondi = 0.18) where T : Animatable
    {
        Aggiungi(controllo, new DoubleTransition { Property = Visual.OpacityProperty, Duration = TimeSpan.FromSeconds(secondi), Easing = CurvaBreve });
        return controllo;
    }

    /// <summary>Il colore del testo cambia con una dissolvenza breve (le scritte che si accendono al passaggio).</summary>
    public static T ColoreMorbido<T>(this T testo, double secondi = 0.18) where T : Avalonia.Controls.TextBlock
    {
        Aggiungi(testo, new DissolvenzaColore { Property = Avalonia.Controls.TextBlock.ForegroundProperty, Duration = TimeSpan.FromSeconds(secondi), Easing = CurvaBreve });
        return testo;
    }

    /// <summary>Il fondo di un bordo cambia colore con una dissolvenza breve.</summary>
    public static Border FondoMorbido(this Border bordo, double secondi = 0.18)
    {
        Aggiungi(bordo, new DissolvenzaColore { Property = Border.BackgroundProperty, Duration = TimeSpan.FromSeconds(secondi), Easing = CurvaBreve });
        return bordo;
    }

    /// <summary>La trasformazione (scala, spostamento) segue la molla: per quello che cambia misura o posto.</summary>
    public static T TrasformaConMolla<T>(this T controllo) where T : Visual
    {
        Aggiungi(controllo, new TransformOperationsTransition { Property = Visual.RenderTransformProperty, Duration = TempoMolla, Easing = Molla });
        return controllo;
    }

    /// <summary>Lo spostamento cambia con la curva breve: i tasti che salgono appena quando compaiono.</summary>
    public static T TrasformaBreve<T>(this T controllo, double secondi = 0.18) where T : Visual
    {
        Aggiungi(controllo, new TransformOperationsTransition { Property = Visual.RenderTransformProperty, Duration = TimeSpan.FromSeconds(secondi), Easing = CurvaBreve });
        return controllo;
    }

    /// <summary>Il colore di un'icona cambia con una dissolvenza breve.</summary>
    public static Icona ColoreIconaMorbido(this Icona icona, double secondi = 0.18)
    {
        Aggiungi(icona, new DissolvenzaColore { Property = Icona.ColoreProperty, Duration = TimeSpan.FromSeconds(secondi), Easing = CurvaBreve });
        return icona;
    }

    static void Aggiungi(Animatable controllo, ITransition transizione)
    {
        if (Fermo) return;
        // quelle messe da uno stile (i pulsanti) sono di tutti i controlli: non si toccano, se ne fa una copia propria
        if (!controllo.IsSet(Animatable.TransitionsProperty))
        {
            var proprie = new Transitions();
            if (controllo.Transitions is { } stile) proprie.AddRange(stile);
            // un pulsante con le sue perde quelle dello stile: la pressione resta morbida come negli altri
            else if (controllo is Avalonia.Controls.Button)
                proprie.Add(new TransformOperationsTransition { Property = Visual.RenderTransformProperty, Duration = Breve, Easing = new CubicEaseOut() });
            controllo.Transitions = proprie;
        }
        controllo.Transitions ??= [];
        var proprieta = transizione switch { TransitionBase t => t.Property, _ => null };
        // una sola per proprietà: la seconda chiamata sostituisce la prima
        for (var i = controllo.Transitions.Count - 1; i >= 0; i--)
            if (controllo.Transitions[i] is TransitionBase vecchia && vecchia.Property == proprieta) controllo.Transitions.RemoveAt(i);
        controllo.Transitions.Add(transizione);
    }

    // MARK: Movimenti a fotogrammi

    /// <summary>
    /// Fa correre un movimento a ogni fotogramma dello schermo (<c>RequestAnimationFrame</c>, non un timer: niente
    /// scatti fuori tempo): <paramref name="passo"/> riceve l'avanzamento già passato per la curva, da 0 a 1, e alla fine
    /// arriva <paramref name="fine"/>. Il tempo parte dal primo fotogramma, così il lavoro fatto prima (costruire la
    /// vista) non si mangia l'inizio. Ridà un interruttore per fermarlo a metà (allora <paramref name="fine"/> non arriva).
    /// </summary>
    public static IDisposable Corri(Visual dove, TimeSpan durata, Easing curva, Action<double> passo, Action? fine = null)
    {
        var corsa = new Corsa();
        var finestra = TopLevel.GetTopLevel(dove);
        if (Fermo || finestra is null || durata <= TimeSpan.Zero)
        {
            passo(1);
            fine?.Invoke();
            return corsa;
        }
        TimeSpan? inizio = null;
        void Fotogramma(TimeSpan adesso)
        {
            if (corsa.Fermata) return;
            inizio ??= adesso;
            var p = Math.Clamp((adesso - inizio.Value).TotalSeconds / durata.TotalSeconds, 0, 1);
            passo(p >= 1 ? 1 : curva.Ease(p));
            if (p >= 1) { corsa.Fermata = true; fine?.Invoke(); return; }
            finestra.RequestAnimationFrame(Fotogramma);
        }
        passo(0);
        finestra.RequestAnimationFrame(Fotogramma);
        return corsa;
    }

    sealed class Corsa : IDisposable
    {
        public bool Fermata;
        public void Dispose() => Fermata = true;
    }

    /// <summary>Il punto a metà strada fra due rettangoli (anche oltre, con la molla che supera appena l'arrivo).</summary>
    public static Rect Fra(Rect a, Rect b, double t) =>
        new(a.X + (b.X - a.X) * t, a.Y + (b.Y - a.Y) * t, Math.Max(0, a.Width + (b.Width - a.Width) * t), Math.Max(0, a.Height + (b.Height - a.Height) * t));

    public static double Fra(double a, double b, double t) => a + (b - a) * t;

    // MARK: Entrare e uscire

    // sempre le stesse due operazioni, così la transizione le interpola una per una invece di passare dalle matrici
    public static TransformOperations Scala(double s, double y = 0) => TransformOperations.Parse($"translateY({Num(y)}px) scale({Num(s)})");

    static string Num(double v) => v.ToString("0.####", System.Globalization.CultureInfo.InvariantCulture);

    /// <summary>
    /// Fa entrare un controllo come <c>.transition(.opacity.combined(with: .scale(scale:anchor:)))</c>: parte trasparente e
    /// appena più piccolo dalla parte dell'ancora, poi arriva con la dissolvenza breve e la molla. Va chiamato prima di
    /// metterlo nella finestra.
    /// </summary>
    public static T Entra<T>(T controllo, double scala = 0.97, RelativePoint? ancora = null, double spostaY = 0, double ritardo = 0) where T : Control
    {
        if (Fermo) return controllo;
        controllo.RenderTransformOrigin = ancora ?? RelativePoint.Center;
        controllo.Opacity = 0;
        controllo.RenderTransform = Scala(scala, spostaY);
        void Parti(object? _, VisualTreeAttachmentEventArgs __)
        {
            controllo.AttachedToVisualTree -= Parti;
            // dopo il primo giro di disegno: la transizione parte dal valore di partenza, non da quello finale
            DispatcherTimer.RunOnce(() =>
            {
                Aggiungi(controllo, new DoubleTransition { Property = Visual.OpacityProperty, Duration = TimeSpan.FromSeconds(0.22), Easing = CurvaBreve });
                Aggiungi(controllo, new TransformOperationsTransition { Property = Visual.RenderTransformProperty, Duration = TempoMolla, Easing = Molla });
                controllo.Opacity = 1;
                controllo.RenderTransform = Scala(1);
            }, TimeSpan.FromMilliseconds(Math.Max(1, ritardo * 1000)), DispatcherPriority.Render);
        }
        controllo.AttachedToVisualTree += Parti;
        return controllo;
    }

    /// <summary>
    /// Fa uscire un controllo all'inverso di <see cref="Entra"/> (dissolvenza breve e un filo più piccolo), poi lo toglie dal
    /// pannello che lo tiene. Mentre esce non riceve più clic.
    /// </summary>
    public static void Esci(Control controllo, double scala = 0.97, RelativePoint? ancora = null, double spostaY = 0, Action? dopo = null)
    {
        void Togli()
        {
            (controllo.Parent as Panel)?.Children.Remove(controllo);
            dopo?.Invoke();
        }
        if (Fermo || controllo.Parent is not Panel || TopLevel.GetTopLevel(controllo) is null) { Togli(); return; }
        controllo.IsHitTestVisible = false;
        if (ancora is { } a) controllo.RenderTransformOrigin = a;
        Aggiungi(controllo, new DoubleTransition { Property = Visual.OpacityProperty, Duration = Breve, Easing = CurvaBreve });
        Aggiungi(controllo, new TransformOperationsTransition { Property = Visual.RenderTransformProperty, Duration = Breve, Easing = CurvaBreve });
        controllo.Opacity = 0;
        controllo.RenderTransform = Scala(scala, spostaY);
        DispatcherTimer.RunOnce(Togli, Breve + TimeSpan.FromMilliseconds(20));
    }

    /// <summary>
    /// Mette <paramref name="nuovo"/> in <paramref name="posto"/> al posto di quello che c'era: il vecchio esce e il nuovo
    /// entra, insieme. Con <c>null</c> esce soltanto. Quello che sta già uscendo non si tocca.
    /// </summary>
    public static void Metti(Panel posto, Control? nuovo, double scala = 0.97, RelativePoint? ancora = null, double spostaY = 0)
    {
        foreach (var vecchio in posto.Children.ToList())
        {
            if (vecchio == nuovo || !vecchio.IsHitTestVisible && vecchio.Opacity < 1) continue;
            Esci(vecchio, scala, ancora, spostaY);
        }
        if (nuovo is null || posto.Children.Contains(nuovo)) return;
        posto.Children.Add(Entra(nuovo, scala, ancora, spostaY));
    }

    /// <summary>
    /// Cambia il contenuto con una dissolvenza incrociata breve (il nuovo sopra il vecchio che sfuma), senza scala: per i
    /// pezzi che cambiano sul posto, come la copertina del brano in corso.
    /// </summary>
    public static void Dissolvi(Panel posto, Control nuovo, double secondi = 0.22)
    {
        var vecchi = posto.Children.ToList();
        if (Fermo || vecchi.Count == 0 || TopLevel.GetTopLevel(posto) is null)
        {
            posto.Children.Clear();
            posto.Children.Add(nuovo);
            return;
        }
        nuovo.Opacity = 0;
        posto.Children.Add(nuovo);
        DispatcherTimer.RunOnce(() =>
        {
            Aggiungi(nuovo, new DoubleTransition { Property = Visual.OpacityProperty, Duration = TimeSpan.FromSeconds(secondi), Easing = CurvaBreve });
            nuovo.Opacity = 1;
        }, TimeSpan.FromMilliseconds(1), DispatcherPriority.Render);
        // il vecchio resta sotto finché il nuovo è pieno: niente buco a metà strada
        DispatcherTimer.RunOnce(() => { foreach (var v in vecchi) posto.Children.Remove(v); }, TimeSpan.FromSeconds(secondi) + TimeSpan.FromMilliseconds(30));
    }
}

/// <summary>
/// Un numero che va verso il suo valore con la curva breve, ridisegnando a ogni fotogramma chi lo disegna: per i controlli
/// disegnati a mano (la barra dell'avanzamento e il volume che si ingrossano sotto il puntatore, <c>.animation(Tema.breve)</c>).
/// </summary>
public sealed class ValoreMorbido(Visual chi, double iniziale)
{
    double da = iniziale, a = iniziale;
    IDisposable? corsa;

    public double Ora { get; private set; } = iniziale;

    public double Verso
    {
        get => a;
        set
        {
            if (value == a) return;
            da = Ora;
            a = value;
            corsa?.Dispose();
            corsa = Movimento.Corri(chi, Movimento.Breve, Movimento.CurvaBreve, t => { Ora = Movimento.Fra(da, a, t); chi.InvalidateVisual(); });
        }
    }
}
