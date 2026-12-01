// I pezzi che la classifica usa per vestire le voci come sui profili: il banner dei membri dietro la voce e il bordo della
// scheda. Traduzione di FondoVoce (Viste/VistaClassifica.swift) e, in versione ferma, di BordoScheda (Design/TemiMembri.swift).
using Avalonia;
using Avalonia.Controls;
using Avalonia.Media;
using App.Stato;

namespace App.Design;

/// <summary>
/// Il fondo di una voce di chi ha i bonus: il suo banner, un fotogramma fermo (anche di un banner animato), ritagliato
/// per riempire, con un velo scuro perché posto, nome e minuti si leggano sopra qualunque immagine. Angoli: quelli della
/// voce, niente dentro con un raggio suo.
/// </summary>
public sealed class FondoVoce : Panel
{
    /// <summary>Il colore del velo, lo stesso dell'immagine dietro tutta la scheda del profilo.</summary>
    public static readonly Color Colore = Color.FromRgb(0x0C, 0x0A, 0x10);
    /// <summary>Il bordo fra la foto e il suo anello quando la foto sta sul banner: il velo quasi pieno.</summary>
    public static readonly Color BordoSulBanner = Color.FromArgb(0xE6, 0x0C, 0x0A, 0x10);

    /// <summary>La tessera del podio: il testo corre dall'alto in basso, quindi il velo si fa più scuro scendendo.</summary>
    public static readonly IReadOnlyList<(double Alfa, double Posto)> VeloTessera = [(0.58, 0), (0.70, 0.3), (0.82, 1)];

    /// <summary>La riga: più scura a sinistra, dove stanno posto, foto e nome, e a destra sotto i minuti; più aperta in mezzo.</summary>
    public static IReadOnlyList<(double Alfa, double Posto)> VeloRiga(bool sopra)
    {
        var meno = sopra ? 0.1 : 0;
        return [(0.82 - meno, 0), (0.68 - meno, 0.5), (0.78 - meno, 1)];
    }

    readonly Border velo;
    readonly bool orizzontale;

    public FondoVoce(Rete rete, Uri banner, double raggio, bool orizzontale, IReadOnlyList<(double Alfa, double Posto)> veloIniziale)
    {
        this.orizzontale = orizzontale;
        IsHitTestVisible = false;
        velo = new Border { CornerRadius = new CornerRadius(raggio), Background = Sfumatura(veloIniziale) };
        Children.Add(new Border { CornerRadius = new CornerRadius(raggio), Background = new SolidColorBrush(Colore) });
        // fermo: un fotogramma solo, anche se il banner è animato
        Children.Add(new Immagine(rete, banner, raggio, anima: false, pixel: 900));
        Children.Add(velo);
    }

    /// <summary>
    /// Uno sfondo non chiede spazio: prende quello della voce (come <c>.background</c> in SwiftUI). Senza, un banner quadrato
    /// allargherebbe la tessera del podio fino a farla alta quanto larga.
    /// </summary>
    protected override Size MeasureOverride(Size availableSize)
    {
        foreach (var figlio in Children) figlio.Measure(availableSize);
        return default;
    }

    /// <summary>Passandoci sopra il velo di una riga si apre appena, come il fondo delle altre righe che compare.</summary>
    public void ImpostaVelo(IReadOnlyList<(double Alfa, double Posto)> stops) => velo.Background = Sfumatura(stops);

    IBrush Sfumatura(IReadOnlyList<(double Alfa, double Posto)> stops)
    {
        var p = new LinearGradientBrush
        {
            StartPoint = orizzontale ? new RelativePoint(0, 0.5, RelativeUnit.Relative) : new RelativePoint(0.5, 0, RelativeUnit.Relative),
            EndPoint = orizzontale ? new RelativePoint(1, 0.5, RelativeUnit.Relative) : new RelativePoint(0.5, 1, RelativeUnit.Relative),
        };
        foreach (var (alfa, posto) in stops)
            p.GradientStops.Add(new GradientStop(Color.FromArgb((byte)Math.Round(alfa * 255), Colore.R, Colore.G, Colore.B), posto));
        return p;
    }
}

/// <summary>
/// Il bordo della scheda dei membri sul podio: Gold, Shadow o Neon, fuori dalla tessera e, per Gold e Neon, un filo
/// appena dentro. Qui sono fermi: sul Mac la luce gira attorno alla scheda, qui no.
/// </summary>
public static class BordoVoce
{
    static LinearGradientBrush Diagonale(params (uint Colore, double Posto)[] fermate)
    {
        var p = new LinearGradientBrush { StartPoint = new RelativePoint(0, 0, RelativeUnit.Relative), EndPoint = new RelativePoint(1, 1, RelativeUnit.Relative) };
        foreach (var (colore, posto) in fermate) p.GradientStops.Add(new GradientStop(Tema.Colore(colore), posto));
        return p;
    }

    /// <summary>Quello che sta dietro la tessera: il bordo vero, che sporge.</summary>
    public static Control Dietro(string stile, double raggio) => stile switch
    {
        // un filo d'oro di 3 punti fuori dalla tessera: i toni della tavola, dallo scuro al chiaro e ritorno
        "gold" => new Border
        {
            CornerRadius = new CornerRadius(raggio + 3), Margin = new Thickness(-3), BorderThickness = new Thickness(3), IsHitTestVisible = false,
            BorderBrush = Diagonale((0x8A6418, 0), (0xE9C66A, 0.12), (0xFFF3C4, 0.2), (0xE9C66A, 0.28), (0xA9801F, 0.45), (0xF2CF74, 0.62),
                                    (0x8A6418, 0.78), (0xD9B24E, 0.9), (0x8A6418, 1)),
        },
        // l'aura nera e viola attorno alla tessera, e un filo viola di 2 punti
        "shadow" => new Border
        {
            CornerRadius = new CornerRadius(raggio + 2), Margin = new Thickness(-2), BorderThickness = new Thickness(2), IsHitTestVisible = false,
            BorderBrush = Diagonale((0x0B0414, 0), (0xA78BFA, 0.25), (0x0B0414, 0.5), (0x7C3AED, 0.75), (0x0B0414, 1)),
            BoxShadow = BoxShadows.Parse("0 0 18 4 #B3A855F7, 0 0 40 10 #804C1D95, 0 0 6 0 #CC000000"),
        },
        // il tubo rosso dell'insegna, con il suo bagliore
        "neon" => new Border
        {
            CornerRadius = new CornerRadius(raggio + 2.5), Margin = new Thickness(-2.5), BorderThickness = new Thickness(2.5), IsHitTestVisible = false,
            BorderBrush = new SolidColorBrush(Tema.Colore(0xFF5C74)),
            BoxShadow = BoxShadows.Parse("0 0 7 1 #FFF71735, 0 0 22 5 #80F71735"),
        },
        _ => new Border(),
    };

    /// <summary>Quello che sta sopra la tessera: un filo chiaro di un punto appena dentro il bordo (Gold) o il riflesso del tubo (Neon).</summary>
    public static Control? Sopra(string stile, double raggio) => stile switch
    {
        "gold" => new Border { CornerRadius = new CornerRadius(raggio), BorderThickness = new Thickness(1), IsHitTestVisible = false,
                               BorderBrush = new SolidColorBrush(Color.FromArgb(0x38, 0xFF, 0xEC, 0xB4)) },
        "neon" => new Border { CornerRadius = new CornerRadius(raggio), BorderThickness = new Thickness(1), IsHitTestVisible = false,
                               BorderBrush = new SolidColorBrush(Color.FromArgb(0x66, 0xF7, 0x17, 0x35)) },
        _ => null,
    };
}
