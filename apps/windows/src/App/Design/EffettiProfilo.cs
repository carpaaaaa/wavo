// Traduzione di apps/mac/Sources/App/Design/EffettiProfilo.swift.
// Quello che rende un profilo personale, tutto dentro la scheda come su Discord: le due tinte della sfumatura,
// immagini anche animate, l'anello attorno alla foto, il nome col suo carattere e il suo effetto. Niente aloni:
// tutto piatto, e tutto fermo se chi guarda ha chiesto meno movimento.
using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Avalonia.Media.TextFormatting;
using Avalonia.Platform;
using Avalonia.Styling;
using Avalonia.Threading;
using App.Stato;

namespace App.Design;

/// <summary>Gli interruttori dei movimenti dei profili, per tutta l'app.</summary>
public static class Movimenti
{
    /// <summary>
    /// Falso quando gli effetti dei profili vanno tenuti fermi (<c>effettiSpenti</c> del Mac: movimento ridotto o scelta
    /// di chi guarda). Le prove lo spengono: gli scatti mostrano la posa di riposo, come il Mac a fine movimento.
    /// </summary>
    public static bool Accesi { get; set; } = true;

    /// <summary>La scelta «Reduce profile effects» delle impostazioni (sul Mac <c>riduciEffettiProfili</c>): spegne i movimenti.</summary>
    public static bool Riduci
    {
        get => riduci;
        set { riduci = value; Accesi = !value; Stato.Preferenze.Imposta("riduciEffettiProfili", value); }
    }
    static bool riduci;

    /// <summary>Il tempo dei movimenti in secondi: le prove lo possono fermare.</summary>
    public static Func<double> Orologio { get; set; } = () => Environment.TickCount64 / 1000.0;
}

// MARK: - Colore in OKLCH

/// <summary>
/// Un colore in OKLCH: luce, croma (quanto è pieno) e tinta in gradi. Ci si lavora qui perché la luce è quella che
/// vede l'occhio: fissandola, qualunque tinta resta leggibile, e una sfumatura fatta qui non passa dal grigio.
/// </summary>
public readonly record struct Oklch(double L, double C, double H)
{
    public static Oklch DaHex(uint hex)
    {
        static double Lineare(uint v)
        {
            var x = (v & 0xFF) / 255.0;
            return x <= 0.04045 ? x / 12.92 : Math.Pow((x + 0.055) / 1.055, 2.4);
        }
        double r = Lineare(hex >> 16), g = Lineare(hex >> 8), b = Lineare(hex);
        var l1 = Math.Cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b);
        var m1 = Math.Cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b);
        var s1 = Math.Cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b);
        var L = 0.2104542553 * l1 + 0.7936177850 * m1 - 0.0040720468 * s1;
        var A = 1.9779984951 * l1 - 2.4285922050 * m1 + 0.4505937099 * s1;
        var B = 0.0259040371 * l1 + 0.7827717662 * m1 - 0.8086757660 * s1;
        return new Oklch(L, Math.Sqrt(A * A + B * B), (Math.Atan2(B, A) * 180 / Math.PI + 360) % 360);
    }

    /// <summary>I canali sRGB lineari, anche fuori da 0...1 quando il colore non sta nello schermo.</summary>
    static (double, double, double) Lineari(double l, double c, double h)
    {
        double a = c * Math.Cos(h * Math.PI / 180), b = c * Math.Sin(h * Math.PI / 180);
        var l1 = Math.Pow(l + 0.3963377774 * a + 0.2158037573 * b, 3);
        var m1 = Math.Pow(l - 0.1055613458 * a - 0.0638541728 * b, 3);
        var s1 = Math.Pow(l - 0.0894841775 * a - 1.2914855480 * b, 3);
        return (4.0767416621 * l1 - 3.3077115913 * m1 + 0.2309699292 * s1,
                -1.2684380046 * l1 + 2.6097574011 * m1 - 0.3413193965 * s1,
                -0.0041960863 * l1 - 0.7034186147 * m1 + 1.7076147010 * s1);
    }

    /// <summary>
    /// Lo stesso colore con quella luce e al più quella croma, ridotta finché sta dentro lo schermo: tagliare i canali
    /// sposterebbe la tinta (un giallo scuro diventerebbe verde), togliere croma no.
    /// </summary>
    public Oklch Dentro(double luce, double croma)
    {
        var h = H;
        bool Sta(double c)
        {
            var (r, g, b) = Lineari(luce, c, h);
            return r >= -0.0005 && r <= 1.0005 && g >= -0.0005 && g <= 1.0005 && b >= -0.0005 && b <= 1.0005;
        }
        var alto = Math.Min(C, croma);
        if (Sta(alto)) return new Oklch(luce, alto, H);
        var basso = 0.0;
        for (var i = 0; i < 16; i++)
        {
            var mezzo = (basso + alto) / 2;
            if (Sta(mezzo)) basso = mezzo; else alto = mezzo;
        }
        return new Oklch(luce, basso, H);
    }

    /// <summary>Il colore così com'è (va già portato dentro lo schermo con <see cref="Dentro"/>).</summary>
    public Color Colore
    {
        get
        {
            var (r, g, b) = Lineari(L, C, H);
            static byte Gamma(double v)
            {
                var x = Math.Min(1, Math.Max(0, v));
                var s = x <= 0.0031308 ? 12.92 * x : 1.055 * Math.Pow(x, 1 / 2.4) - 0.055;
                return (byte)Math.Min(255, Math.Round(s * 255));
            }
            return Color.FromRgb(Gamma(r), Gamma(g), Gamma(b));
        }
    }

    public uint Hex => Tema.Esadecimale(Colore);

    /// <summary>A metà strada fra due colori, con la tinta che gira dalla parte più corta.</summary>
    public Oklch Verso(Oklch altro, double t)
    {
        var giro = altro.H - H;
        if (giro > 180) giro -= 360;
        if (giro < -180) giro += 360;
        return new Oklch(L + (altro.L - L) * t, C + (altro.C - C) * t, ((H + giro * t) % 360 + 360) % 360);
    }

    /// <summary>Una tinta pura, con luce e croma da campione: per i cursori e le scelte a mano.</summary>
    public static Oklch Campione(double tinta) => new Oklch(0.7, 0.13, tinta).Dentro(0.7, 0.13);
}

// MARK: - Le tinte di un profilo

/// <summary>
/// I colori di una scheda, ricavati dalle due tinte scelte da chi è il profilo. Di quelle tinte si tiene solo il
/// colore: la luce la decide l'app per tema, così il testo si legge sempre e la scheda non diventa mai sporca.
/// Sullo scuro la scheda è scura e il testo chiaro, sul chiaro il contrario: l'inchiostro dell'app va bene così com'è.
/// Bianco e nero fanno eccezione: decidono loro il tema della scheda (nero scura, bianco chiara), anche contro quello
/// dell'app, e la scheda lo passa ai suoi testi.
/// </summary>
public sealed class TintaProfilo
{
    public IReadOnlyList<(Color Colore, double Posto)> Fondo { get; }
    public RelativePoint Inizio { get; }
    public RelativePoint Fine { get; }
    /// <summary>Il tema della scheda: quello dell'app, o quello voluto dal bianco o dal nero.</summary>
    public bool Scuro { get; }
    public ThemeVariant Schema => Scuro ? ThemeVariant.Dark : ThemeVariant.Light;
    /// <summary>Il colore della scheda dove sta la foto: fa da bordo fra la foto e il banner.</summary>
    public Color Bordo { get; private set; }
    /// <summary>Il nome colorato, la sfumatura del nome, l'ombra piena del rilievo, l'anello, il lampo del luccichio.</summary>
    public Color Nome { get; }
    public IReadOnlyList<Color> SfumatoNome { get; }
    public Color Rilievo { get; }
    public Color Anello { get; }
    public Color Lampo { get; }

    /// <summary>Sotto questa croma un colore è bianco, nero o grigio: conta solo se è chiaro o scuro.</summary>
    public static bool Neutro(Oklch colore) => colore.C < 0.03;
    public static bool Neutro(uint hex) => Neutro(Oklch.DaHex(hex));

    /// <summary><c>seguiNeutri</c> falso tiene il tema dell'app anche col bianco e col nero: per le anteprime sul fondo del foglio.</summary>
    public TintaProfilo(Profilo profilo, bool scuroApp, bool seguiNeutri = true) : this(profilo.TinteScheda(), profilo.Verso, scuroApp, seguiNeutri) { }

    public TintaProfilo(IReadOnlyList<uint> colori, double verso, bool scuroApp, bool seguiNeutri = true)
    {
        var primo = Oklch.DaHex(colori.Count > 0 ? colori[0] : ProfiloEstensioni.TinteDiBase[0]);
        var secondo = colori.Count > 1 ? Oklch.DaHex(colori[1]) : primo;
        if (colori.Count < 2) secondo = secondo with { H = (primo.H + 28) % 360 };
        bool n1 = Neutro(primo), n2 = Neutro(secondo);

        // il tema della scheda: lo decide il primo colore neutro, se c'è
        var scuro = scuroApp;
        if (seguiNeutri)
        {
            if (n1) scuro = primo.L < 0.5; else if (n2) scuro = secondo.L < 0.5;
        }
        Scuro = scuro;

        // un colore del fondo nella fascia di luce del tema; il nero sulla scheda chiara e il bianco su quella scura
        // diventano grigi, abbastanza lontani dall'inchiostro da lasciarlo leggere
        Oklch DiFondo(Oklch c, bool primo)
        {
            if (Neutro(c))
            {
                var nero = c.L < 0.5;
                var luce = scuro ? (nero ? (primo ? 0.17 : 0.13) : 0.42) : (nero ? 0.72 : (primo ? 0.975 : 0.935));
                return new Oklch(luce, 0, c.H);
            }
            return c.Dentro(scuro ? (primo ? 0.33 : 0.24) : (primo ? 0.91 : 0.85), scuro ? (primo ? 0.10 : 0.09) : (primo ? 0.055 : 0.07));
        }
        // fra un grigio e un colore la tinta è quella del colore: un grigio non ne ha, e girarla tingerebbe il mezzo
        static (Oklch, Oklch) Accoppia(Oklch a, Oklch b)
        {
            if (a.C < 0.005) a = a with { H = b.H };
            if (b.C < 0.005) b = b with { H = a.H };
            return (a, b);
        }

        var (da, a) = Accoppia(DiFondo(primo, true), DiFondo(secondo, false));
        Fondo = Enumerable.Range(0, 8).Select(passo =>
        {
            var t = passo / 7.0;
            var punto = da.Verso(a, t);
            return (punto.Dentro(punto.L, punto.C).Colore, t);
        }).ToList();
        // come nel CSS: 0 gradi va verso l'alto, 90 verso destra, 180 verso il basso
        var radianti = verso * Math.PI / 180;
        double dx = Math.Sin(radianti) / 2, dy = -Math.Cos(radianti) / 2;
        Inizio = new RelativePoint(0.5 - dx, 0.5 - dy, RelativeUnit.Relative);
        Fine = new RelativePoint(0.5 + dx, 0.5 + dy, RelativeUnit.Relative);
        // dove cade sulla sfumatura il centro della foto, a circa un quinto dell'altezza della scheda
        var lungo = (2 * dx) * (2 * dx) + (2 * dy) * (2 * dy);
        var tFoto = lungo > 0 ? Math.Min(1, Math.Max(0, ((0.5 - (0.5 - dx)) * 2 * dx + (0.22 - (0.5 - dy)) * 2 * dy) / lungo)) : 0;
        var alto = da.Verso(a, tFoto);
        Bordo = alto.Dentro(alto.L, alto.C).Colore;

        // nome, anello e lampi prendono il colore che ha una tinta; se sono tutti e due neutri, l'inchiostro
        Oklch? fonte = !n1 ? primo : (!n2 ? secondo : null);
        static Oklch Grigio(double luce) => new(luce, 0, 0);
        Oklch PerNome(Oklch c) => Neutro(c) ? Grigio(scuro ? 0.93 : 0.3) : c.Dentro(scuro ? 0.84 : 0.45, scuro ? 0.12 : 0.14);
        Nome = (fonte is { } f0 ? PerNome(f0) : Grigio(scuro ? 0.95 : 0.2)).Colore;
        var (nome1, nome2) = Accoppia(PerNome(primo), Neutro(secondo) ? Grigio(scuro ? 0.93 : 0.3)
                                                         : secondo.Dentro(scuro ? 0.80 : 0.48, scuro ? 0.13 : 0.15));
        SfumatoNome = Enumerable.Range(0, 4).Select(i => nome1.Verso(nome2, i / 3.0)).Select(c => c.Dentro(c.L, c.C).Colore).ToList();
        Rilievo = (fonte is { } f1 ? f1.Dentro(scuro ? 0.52 : 0.74, 0.14) : Grigio(scuro ? 0.45 : 0.8)).Colore;
        Anello = (fonte is { } f2 ? f2.Dentro(scuro ? 0.78 : 0.55, 0.13) : Grigio(scuro ? 0.95 : 0.22)).Colore;
        Lampo = (fonte is { } f3 ? f3.Dentro(scuro ? 0.97 : 0.66, scuro ? 0.05 : 0.17) : Grigio(scuro ? 1 : 0.55)).Colore;
    }

    /// <summary>
    /// Le stesse tinte con un altro bordo fra la foto e l'anello: nella classifica la foto non sta sulla scheda del profilo
    /// ma sul piano, sul fondo o sul banner della voce, e il bordo prende quel colore.
    /// </summary>
    public TintaProfilo ConBordo(Color bordo)
    {
        var copia = (TintaProfilo)MemberwiseClone();
        copia.Bordo = bordo;
        return copia;
    }

    /// <summary>Il pennello della sfumatura del fondo.</summary>
    public LinearGradientBrush PennelloFondo()
    {
        var p = new LinearGradientBrush { StartPoint = Inizio, EndPoint = Fine };
        foreach (var (colore, posto) in Fondo) p.GradientStops.Add(new GradientStop(colore, posto));
        return p;
    }
}

/// <summary>Le tinte e gli altri conti del profilo che sul Mac stanno in estensioni di <c>Profilo</c>.</summary>
public static class ProfiloEstensioni
{
    /// <summary>Le tinte di partenza di una scheda senza tinte scelte: la prima coppia, «Dusk».</summary>
    public static readonly IReadOnlyList<uint> TinteDiBase = [0x6E7FD8, 0xD07AA8];

    /// <summary>
    /// Le due tinte con cui si disegna la scheda: quelle scelte; senza, il colore della persona con la sua vicina;
    /// senza nemmeno quello, la prima coppia. Scheda, foto ed editor partono tutti da qui.
    /// </summary>
    public static IReadOnlyList<uint> TinteScheda(this Profilo p)
    {
        if (p.Sfumatura.Count >= 2) return p.Sfumatura.Take(2).ToList();
        uint? primo = p.Sfumatura.Count > 0 ? p.Sfumatura[0] : p.Accento;
        if (primo is not uint c) return TinteDiBase;
        var vicina = Oklch.DaHex(c);
        vicina = vicina with { H = (vicina.H + 28) % 360 };
        return [c, vicina.Dentro(0.7, 0.13).Hex];
    }

    public static uint Tinta(this Profilo p) => p.TinteScheda()[0];

    /// <summary>Quello che legge la voce di sistema: nome e dettaglio.</summary>
    public static string Descrizione(this Badge b) => b.Dettaglio is { } d ? b.Aspetto.Nome + ". " + d : b.Aspetto.Nome;

    public static string Nome(this Profilo.CarattereNome c) => c switch
    {
        Profilo.CarattereNome.Jakarta => "Jakarta",
        Profilo.CarattereNome.Grotesk => "Grotesk",
        Profilo.CarattereNome.Serif => "Serif",
        _ => "Wide",
    };

    static readonly FontFamily Bricolage = new("fonts:App#Bricolage Grotesque");
    static readonly FontFamily Instrument = new("fonts:App#Instrument Serif");
    static readonly FontFamily Unbounded = new("fonts:App#Unbounded");

    /// <summary>
    /// Il carattere del nome e la sua misura: ognuno un po' più grande o più piccolo perché sembrino alti uguali.
    /// Wide è Unbounded (OFL) come sul Mac, così il nome si vede uguale dappertutto.
    /// </summary>
    public static (Typeface Carattere, double Misura) Font(this Profilo.CarattereNome c, double misura) => c switch
    {
        Profilo.CarattereNome.Jakarta => (new Typeface(Tema.Jakarta, FontStyle.Normal, FontWeight.ExtraBold), misura),
        Profilo.CarattereNome.Grotesk => (new Typeface(Bricolage, FontStyle.Normal, FontWeight.Bold), misura * 1.1),
        Profilo.CarattereNome.Serif => (new Typeface(Instrument, FontStyle.Normal, FontWeight.Normal), misura * 1.38),
        _ => (new Typeface(Unbounded, FontStyle.Normal, FontWeight.ExtraBold), misura * 0.84),
    };

    public static double Spaziatura(this Profilo.CarattereNome c, double misura) => c switch
    {
        Profilo.CarattereNome.Jakarta => -0.02 * misura,
        Profilo.CarattereNome.Grotesk => -0.033 * misura * 1.1,
        Profilo.CarattereNome.Serif => -0.01 * misura * 1.38,
        _ => -0.01 * misura,
    };

    public static string Nome(this Profilo.EffettoNome e) => e switch
    {
        Profilo.EffettoNome.Nessuno => "Plain",
        Profilo.EffettoNome.Tinta => "Tint",
        Profilo.EffettoNome.Sfumato => "Gradient",
        Profilo.EffettoNome.Onda => "Wave",
        Profilo.EffettoNome.Luccichio => "Shine",
        Profilo.EffettoNome.Macchina => "Type",
        _ => "Offset",
    };

    /// <summary>Quelli che si muovono: col movimento ridotto restano semplici.</summary>
    public static bool SiMuove(this Profilo.EffettoNome e) => e is Profilo.EffettoNome.Onda or Profilo.EffettoNome.Luccichio or Profilo.EffettoNome.Macchina;

    /// <summary>I tipi di legame: nome da mostrare e segno. Segni semplici, nessun marchio.</summary>
    public static readonly IReadOnlyList<(string Id, string Nome, string Icona)> TipiLegame =
    [
        ("sito", "Website", "globe"), ("social", "Social", "at"), ("video", "Video", "play.rectangle"),
        ("musica", "Music", "music.note"), ("codice", "Code", "chevron.left.forwardslash.chevron.right"), ("altro", "Other", "link"),
    ];

    public static string Icona(this Profilo.Legame l) => TipiLegame.FirstOrDefault(t => t.Id == l.Tipo).Icona ?? "link";
    public static string Nome(this Profilo.Legame l) => l.Etichetta ?? (l.Url.Host.Length > 0 ? l.Url.Host : l.Url.ToString());
}

// MARK: - Fondo della scheda

/// <summary>Il fondo della scheda: la sfumatura delle due tinte con un filo di grana sopra.</summary>
public sealed class FondoScheda : Control
{
    readonly TintaProfilo tinta;
    readonly IBrush pennello;

    public FondoScheda(TintaProfilo tinta)
    {
        this.tinta = tinta;
        pennello = tinta.PennelloFondo();
        IsHitTestVisible = false;
    }

    public override void Render(DrawingContext context)
    {
        var r = new Rect(Bounds.Size);
        context.DrawRectangle(pennello, null, r);
        // la grana: un quadrato di rumore ripetuto, fuso «overlay» al 32% (192 pixel in 96 punti, come sul Mac)
        using (context.PushOpacity(0.32))
        using (context.PushRenderOptions(new RenderOptions { BitmapBlendingMode = BitmapBlendingMode.Overlay, BitmapInterpolationMode = BitmapInterpolationMode.None }))
        {
            for (double y = 0; y < r.Height; y += 96)
                for (double x = 0; x < r.Width; x += 96)
                    context.DrawImage(Grana.Immagine, new Rect(0, 0, 192, 192), new Rect(x, y, 96, 96));
        }
    }
}

/// <summary>La grana: un quadrato di rumore grigio fatto una volta sola e ripetuto (lo stesso del Mac, pixel per pixel).</summary>
public static class Grana
{
    static WriteableBitmap? immagine;

    public static WriteableBitmap Immagine => immagine ??= Fai();

    static WriteableBitmap Fai()
    {
        const int lato = 192;
        var pixel = new byte[lato * lato * 4];
        ulong seme = 0x9E3779B97F4A7C15;
        for (var i = 0; i < lato * lato; i++)
        {
            unchecked { seme = seme * 6364136223846793005UL + 1442695040888963407UL; }
            var v = (byte)(seme >> 56);
            var alfa = (byte)((seme >> 40) & 0x7F);
            // un grigio con la sua trasparenza, scritto premoltiplicato come vuole il formato
            var g = (byte)(v * alfa / 255);
            pixel[i * 4] = g; pixel[i * 4 + 1] = g; pixel[i * 4 + 2] = g; pixel[i * 4 + 3] = alfa;
        }
        var bitmap = new WriteableBitmap(new PixelSize(lato, lato), new Vector(192, 192), PixelFormats.Rgba8888, AlphaFormat.Premul);
        using var blocco = bitmap.Lock();
        for (var riga = 0; riga < lato; riga++)
            System.Runtime.InteropServices.Marshal.Copy(pixel, riga * lato * 4, blocco.Address + riga * blocco.RowBytes, lato * 4);
        return bitmap;
    }
}

// MARK: - Immagini

/// <summary>
/// Un'immagine del profilo: ferma o animata (GIF), dalla rete o da un file appena scelto. Riempie lo spazio e si ritaglia.
/// </summary>
public sealed class Immagine : Border
{
    readonly Image figura = new() { Stretch = Stretch.UniformToFill, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
    GifViva? viva;

    public Immagine(Rete rete, Uri? url, double raggio = 0, bool anima = true, int pixel = 700)
    {
        ClipToBounds = true;
        CornerRadius = new CornerRadius(raggio);
        this.Fondo("Piano");
        if (url is null) { Background = Brushes.Transparent; return; }
        Child = figura;
        var gif = url.AbsolutePath.EndsWith(".gif", StringComparison.OrdinalIgnoreCase);
        // un'immagine ferma già letta si mette subito: la scheda che si ridisegna non lampeggia
        if (!(gif && anima && Movimenti.Accesi) && rete.ImmaginePronta(url, pixel) is { } pronta)
        {
            figura.Source = pronta;
            return;
        }
        Lavori.Avvia(async () =>
        {
            if (gif && anima && Movimenti.Accesi)
            {
                var dati = await rete.Dati(url);
                var letta = dati is null ? null : await Task.Run(() => GifViva.Leggi(dati, pixel));
                if (letta is not null)
                {
                    await Dispatcher.UIThread.InvokeAsync(() => { viva = letta; viva.Avvia(figura, this); });
                    return;
                }
            }
            var immagine = await rete.Immagine(url, pixel);
            if (immagine is not null) await Dispatcher.UIThread.InvokeAsync(() => figura.Source = immagine);
        });
        DetachedFromVisualTree += (_, _) => viva?.Ferma();
        AttachedToVisualTree += (_, _) => viva?.Avvia(figura, this);
    }

    protected override void OnSizeChanged(SizeChangedEventArgs e)
    {
        base.OnSizeChanged(e);
        // un raggio grande quanto mezzo lato fa un cerchio
        var mezzo = Math.Min(e.NewSize.Width, e.NewSize.Height) / 2;
        if (CornerRadius.TopLeft > mezzo) CornerRadius = new CornerRadius(mezzo);
    }
}

/// <summary>I fotogrammi di una GIF, decodificati con Skia, che si danno il cambio a tempo.</summary>
sealed class GifViva
{
    readonly IReadOnlyList<(Bitmap Fotogramma, int Millisecondi)> fotogrammi;
    DispatcherTimer? orologio;
    int indice;

    GifViva(IReadOnlyList<(Bitmap, int)> fotogrammi) { this.fotogrammi = fotogrammi; }

    public int Quanti => fotogrammi.Count;

    public static GifViva? Leggi(byte[] dati, int larghezza)
    {
        try
        {
            using var codec = SkiaSharp.SKCodec.Create(new SkiaSharp.SKMemoryStream(dati));
            if (codec is null || codec.FrameCount < 2) return null;
            var info = new SkiaSharp.SKImageInfo(codec.Info.Width, codec.Info.Height, SkiaSharp.SKColorType.Bgra8888, SkiaSharp.SKAlphaType.Premul);
            var lista = new List<(Bitmap, int)>();
            var tela = new SkiaSharp.SKBitmap(info);
            var cornice = codec.FrameInfo;
            for (var i = 0; i < Math.Min(codec.FrameCount, 300); i++)
            {
                // ogni fotogramma si disegna sopra quello da cui dipende, come vuole il formato
                var opzioni = new SkiaSharp.SKCodecOptions(i, cornice[i].RequiredFrame);
                codec.GetPixels(info, tela.GetPixels(), opzioni);
                using var copia = new MemoryStream();
                using (var img = SkiaSharp.SKImage.FromBitmap(tela)) img.Encode(SkiaSharp.SKEncodedImageFormat.Png, 100).SaveTo(copia);
                copia.Position = 0;
                lista.Add((Bitmap.DecodeToWidth(copia, Math.Min(larghezza, info.Width)), Math.Max(20, cornice[i].Duration)));
            }
            return new GifViva(lista);
        }
        catch { return null; }
    }

    public void Avvia(Image figura, Control padrone)
    {
        figura.Source = fotogrammi[indice].Fotogramma;
        if (orologio is not null || TopLevel.GetTopLevel(padrone) is null) return;
        orologio = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(fotogrammi[indice].Millisecondi) };
        orologio.Tick += (_, _) =>
        {
            indice = (indice + 1) % fotogrammi.Count;
            figura.Source = fotogrammi[indice].Fotogramma;
            orologio!.Interval = TimeSpan.FromMilliseconds(fotogrammi[indice].Millisecondi);
        };
        orologio.Start();
    }

    public void Ferma() { orologio?.Stop(); orologio = null; }
}

// MARK: - Foto

/// <summary>
/// La foto del profilo con il bordo del colore della scheda che la stacca dal banner e, se scelto, l'anello nel suo
/// colore: una linea, oppure due linee con lo stesso bordo in mezzo. Piatto, senza alone.
/// </summary>
public sealed class FotoProfilo : Panel
{
    readonly List<(Color Colore, double Fuori, double Spessore)> bande = [];

    public FotoProfilo(Rete rete, Profilo profilo, TintaProfilo tinta, double lato = 88)
    {
        Width = lato; Height = lato;
        if (profilo.Foto is { } foto) Children.Add(new Immagine(rete, foto, lato / 2, Movimenti.Accesi, (int)(lato * 3)));
        else Children.Add(new Avatar(rete, null, profilo.Nome, lato, profilo.Tinta()));
        // bande attorno alla foto, dall'interno verso l'esterno: colore, da quanti punti, spessore
        switch (profilo.AnelloFoto)
        {
            case null:
                // il bordo serve a staccare la foto dal banner; senza banner la foto sta sulla scheda e basta
                if (profilo.Banner is not null) bande.Add((tinta.Bordo, 5, 5));
                break;
            case { Doppio: true } anello:
                var c = Tema.Colore(anello.Colore);
                bande.AddRange([(tinta.Bordo, 3, 3), (c, 4.5, 1.5), (tinta.Bordo, 7, 2.5), (c, 8.5, 1.5)]);
                break;
            case { } anello:
                bande.AddRange([(tinta.Bordo, 4, 4), (Tema.Colore(anello.Colore), 6.5, 2.5)]);
                break;
        }
        if (bande.Count > 0) Children.Add(new Bande(bande) { IsHitTestVisible = false });
        Avalonia.Automation.AutomationProperties.SetName(this, $"Photo of {profilo.Nome}");
    }

    /// <summary>Gli anelli, disegnati sopra la foto e fuori dal suo riquadro (non spostano niente).</summary>
    sealed class Bande(List<(Color Colore, double Fuori, double Spessore)> bande) : Control
    {
        public override void Render(DrawingContext context)
        {
            var centro = new Point(Bounds.Width / 2, Bounds.Height / 2);
            foreach (var (colore, fuori, spessore) in bande)
            {
                // `strokeBorder` su un cerchio largo quanto la foto più `fuori` per lato: la banda sta dentro quel cerchio
                var r = Bounds.Width / 2 + fuori - spessore / 2;
                context.DrawEllipse(null, new Pen(new SolidColorBrush(colore), spessore), centro, r, r);
            }
        }
    }
}

// MARK: - Nome

/// <summary>
/// Il nome sul profilo col suo carattere e il suo effetto. Gli effetti che si muovono ripartono passandoci sopra. Una
/// riga sola: un nome lungo si stringe fino a metà misura (<c>minimumScaleFactor(0.5)</c>).
/// </summary>
public sealed class NomeProfilo : Control
{
    readonly string testo;
    readonly Profilo.EffettoNome effetto;
    readonly Profilo.CarattereNome carattere;
    readonly TintaProfilo tinta;
    readonly double misura;
    DispatcherTimer? orologio;
    DispatcherTimer? luccichio;
    double inizioMoto = double.NaN;
    double scala = 1;

    public NomeProfilo(string testo, Profilo.EffettoNome effetto, Profilo.CarattereNome carattere, TintaProfilo tinta, double misura = 22)
    {
        this.testo = testo;
        this.effetto = effetto;
        this.carattere = carattere;
        this.tinta = tinta;
        this.misura = misura;
        Avalonia.Automation.AutomationProperties.SetName(this, testo);
        PointerEntered += (_, _) => Riparti();
        AttachedToVisualTree += (_, _) =>
        {
            Riparti();
            if (effetto == Profilo.EffettoNome.Luccichio && Movimenti.Accesi)
            {
                // una passata lenta ogni sei secondi
                luccichio = new DispatcherTimer(TimeSpan.FromSeconds(6), DispatcherPriority.Background, (_, _) => Riparti());
                luccichio.Start();
            }
        };
        DetachedFromVisualTree += (_, _) => { orologio?.Stop(); luccichio?.Stop(); };
        ActualThemeVariantChanged += (_, _) => InvalidateVisual();
    }

    Profilo.EffettoNome Attivo => !Movimenti.Accesi && effetto.SiMuove() ? Profilo.EffettoNome.Nessuno : effetto;

    double DurataMoto => effetto switch
    {
        Profilo.EffettoNome.Onda => 0.8 + testo.Length * 0.055,
        Profilo.EffettoNome.Macchina => Math.Max(1, testo.Length) * 0.08,
        Profilo.EffettoNome.Luccichio => 1.4,
        _ => 0,
    };

    /// <summary>Fa ripartire l'effetto da capo: l'onda passa sulle lettere, la macchina riscrive, il lampo ripassa.</summary>
    void Riparti()
    {
        if (!Movimenti.Accesi || !effetto.SiMuove()) return;
        inizioMoto = Movimenti.Orologio();
        orologio ??= new DispatcherTimer(TimeSpan.FromMilliseconds(1000 / 60.0), DispatcherPriority.Render, (_, _) =>
        {
            InvalidateVisual();
            if (Movimenti.Orologio() - inizioMoto > DurataMoto + 0.05) { orologio!.Stop(); inizioMoto = double.NaN; InvalidateVisual(); }
        });
        orologio.Start();
    }

    /// <summary>Quante lettere ha già battuto la macchina da scrivere (tutte a riposo).</summary>
    internal int Battute => double.IsNaN(inizioMoto) || !Movimenti.Accesi ? testo.Length
        : Math.Min(testo.Length, (int)Math.Floor((Movimenti.Orologio() - inizioMoto) / 0.08));

    /// <summary>Quanto è andato avanti il movimento, da 0 a 1; 1 a riposo.</summary>
    double Fase => double.IsNaN(inizioMoto) ? 1 : Math.Clamp((Movimenti.Orologio() - inizioMoto) / Math.Max(0.01, DurataMoto), 0, 1);

    TextLayout Impagina(IBrush colore, double s, string? pezzo = null)
    {
        var (font, m) = carattere.Font(misura);
        return new TextLayout(pezzo ?? testo, font, m * s, colore, letterSpacing: carattere.Spaziatura(misura) * s);
    }

    protected override Size MeasureOverride(Size disponibile)
    {
        var intero = Impagina(Brushes.Black, 1);
        var largo = intero.WidthIncludingTrailingWhitespace;
        scala = double.IsFinite(disponibile.Width) && largo > disponibile.Width ? Math.Max(0.5, disponibile.Width / largo) : 1;
        var finale = scala == 1 ? intero : Impagina(Brushes.Black, scala);
        return new Size(Math.Min(finale.WidthIncludingTrailingWhitespace, double.IsFinite(disponibile.Width) ? disponibile.Width : double.MaxValue), finale.Height);
    }

    public override void Render(DrawingContext context)
    {
        // un fondo trasparente: tutto il riquadro risponde al passaggio del puntatore
        context.DrawRectangle(Brushes.Transparent, null, new Rect(Bounds.Size));
        var inchiostro = this.Pennello("Inchiostro") ?? Brushes.Black;
        var prova = Impagina(inchiostro, scala);
        // al centro dello spazio dato, come un Text che sta in una cornice più larga
        var x = Math.Max(0, (Bounds.Width - prova.WidthIncludingTrailingWhitespace) / 2);
        var origine = new Point(x, 0);
        var largo = prova.WidthIncludingTrailingWhitespace;
        using var _ = context.PushClip(new Rect(-misura, -misura, Bounds.Width + 2 * misura, Bounds.Height + 2 * misura));
        switch (Attivo)
        {
            case Profilo.EffettoNome.Tinta:
                Impagina(new SolidColorBrush(tinta.Nome), scala).Draw(context, origine);
                break;
            case Profilo.EffettoNome.Sfumato:
            {
                var p = new LinearGradientBrush { StartPoint = new RelativePoint(x, 0, RelativeUnit.Absolute), EndPoint = new RelativePoint(x + largo, 0, RelativeUnit.Absolute) };
                for (var i = 0; i < tinta.SfumatoNome.Count; i++) p.GradientStops.Add(new GradientStop(tinta.SfumatoNome[i], i / (double)(tinta.SfumatoNome.Count - 1)));
                Impagina(p, scala).Draw(context, origine);
                break;
            }
            case Profilo.EffettoNome.Onda:
                Lettere(context, prova, origine, inchiostro, OndaLettera);
                break;
            case Profilo.EffettoNome.Luccichio:
            {
                var lampo = -0.6 + 2.2 * Curve.EaseInOut(Fase);
                if (double.IsNaN(inizioMoto)) lampo = 1.6;
                var colore = (inchiostro as ISolidColorBrush)?.Color ?? Colors.Black;
                var p = new LinearGradientBrush
                {
                    StartPoint = new RelativePoint(x + largo * (lampo - 0.4), 0, RelativeUnit.Absolute),
                    EndPoint = new RelativePoint(x + largo * (lampo + 0.4), 0, RelativeUnit.Absolute),
                    GradientStops = { new GradientStop(colore, 0), new GradientStop(tinta.Lampo, 0.5), new GradientStop(colore, 1) },
                };
                Impagina(p, scala).Draw(context, origine);
                break;
            }
            case Profilo.EffettoNome.Macchina:
            {
                // il nome intero tiene il posto e le lettere non ancora battute sono trasparenti: niente salti
                var fatte = Battute;
                if (fatte >= testo.Length) prova.Draw(context, origine);
                else if (fatte > 0) Lettere(context, prova, origine, inchiostro, (i, _) => i < fatte ? 0 : double.NaN);
                break;
            }
            case Profilo.EffettoNome.Rilievo:
            {
                var passo = Math.Max(1.5, misura * 0.09) * scala;
                Impagina(new SolidColorBrush(tinta.Rilievo), scala).Draw(context, new Point(x + passo, passo));
                prova.Draw(context, origine);
                break;
            }
            default:
                prova.Draw(context, origine);
                break;
        }
    }

    /// <summary>
    /// Disegna le lettere una per una, ognuna al suo posto nell'impaginazione intera (la spaziatura resta quella del
    /// carattere), spostata in alto di quanto dice <paramref name="salto"/>; NaN la lascia fuori.
    /// </summary>
    void Lettere(DrawingContext context, TextLayout intero, Point origine, IBrush colore, Func<int, int, double> salto)
    {
        var quante = testo.Length;
        for (var i = 0; i < quante; i++)
        {
            if (char.IsLowSurrogate(testo[i])) continue;
            var lungo = char.IsHighSurrogate(testo[i]) && i + 1 < quante ? 2 : 1;
            var dy = salto(i, quante);
            if (double.IsNaN(dy)) continue;
            var posto = intero.HitTestTextPosition(i);
            Impagina(colore, scala, testo.Substring(i, lungo)).Draw(context, new Point(origine.X + posto.X, origine.Y - dy));
        }
    }

    /// <summary>L'onda: ogni lettera sale e scende un attimo dopo quella prima, come un'onda sonora che passa.</summary>
    double OndaLettera(int indice, int quante)
    {
        // il ritardo fra una lettera e l'altra si stringe nei nomi lunghi: a fine corsa sono tutte ferme
        var ritardo = Math.Min(0.07, 0.6 / Math.Max(1, quante - 1));
        var durata = 1 - ritardo * Math.Max(0, quante - 1);
        var p = (Fase - ritardo * indice) / durata;
        if (p <= 0 || p >= 1) return 0;
        var onda = Math.Sin(2 * Math.PI * p);
        return misura * 0.2 * scala * (p < 0.5 ? onda : onda * 0.25);
    }
}

/// <summary>Le curve di tempo dei movimenti piccoli.</summary>
static class Curve
{
    public static double EaseInOut(double t) => t < 0.5 ? 2 * t * t : 1 - Math.Pow(-2 * t + 2, 2) / 2;
}
