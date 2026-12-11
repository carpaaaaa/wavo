// Traduzione di apps/mac/Sources/App/Design/Tema.swift: colori, caratteri e misure dell'app, in un punto solo.
using Avalonia;
using Avalonia.Controls;
using Avalonia.Media;
using Avalonia.Styling;

namespace App.Design;

/// <summary>
/// I colori, i caratteri e le misure dell'app.
///
/// Un piano unico senza riquadri: il fondo e i contenuti hanno lo stesso colore; le lastre (amici, coda, jam) stanno
/// sul piano rialzato. Niente vetro: l'app deve essere uguale anche sul Mac. Il colore arriva dalle copertine e da
/// un accento scelto da chi usa l'app.
/// </summary>
public static class Tema
{
    // I colori che cambiano col tema: chiaro e scuro, come `Color.dinamico` del Mac.
    public static readonly (uint Chiaro, uint Scuro) Fondo = (0xFAFAF8, 0x0F0F0F);
    /// <summary>Il piano rialzato: campi, tessere, pulsanti quieti.</summary>
    public static readonly (uint Chiaro, uint Scuro) Piano = (0xEFEEEB, 0x1C1C1B);
    public static readonly (uint Chiaro, uint Scuro) Inchiostro = (0x131312, 0xF3F2F0);
    public static readonly (uint Chiaro, uint Scuro) Inchiostro2 = (0x5F5E5A, 0xA5A39E);
    public static readonly (uint Chiaro, uint Scuro) Inchiostro3 = (0x9C9A95, 0x6E6C68);
    /// <summary>Il filo: l'inchiostro al 9%.</summary>
    public const double AlfaFilo = 0.09;

    /// <summary>Il testo scuro che sta sopra i colori tenui (badge, iniziali sugli avatar), in tutti e due i temi.</summary>
    public const uint SopraAccentoHex = 0x161412;
    public static readonly Color SopraAccento = Colore(SopraAccentoHex);

    /// <summary>L'accento di base: rosso fragola, lo stesso dell'icona.</summary>
    public const uint AccentoBase = 0xF71735;

    // Misure. Gli angoli annidati sono concentrici: raggio interno = raggio esterno meno la distanza dal bordo.
    public const double Binario = 72;
    public const double Raggio = 18;
    public const double RaggioCopertina = 12;
    /// <summary>La barra del lettore, in basso, larga quanto la finestra.</summary>
    public const double LettoreAltezza = 72;
    /// <summary>Quanto spazio lasciano in fondo le pagine che scorrono sotto la barra.</summary>
    public const double SottoLettore = 72 + 28;
    public const double Margine = 26;

    /// <summary>La famiglia dei caratteri inclusi (Plus Jakarta Sans), registrata in <c>Program.Configura</c>.</summary>
    public static readonly FontFamily Jakarta = new("fonts:App#Plus Jakarta Sans");

    /// <summary>La luminanza relativa di un colore <c>RRGGBB</c> (da 0, nero, a 1, bianco), come la misurano le regole di contrasto.</summary>
    public static double Luminanza(uint hex)
    {
        static double Canale(uint v)
        {
            var c = (v & 0xFF) / 255.0;
            return c <= 0.04045 ? c / 12.92 : Math.Pow((c + 0.055) / 1.055, 2.4);
        }
        return 0.2126 * Canale(hex >> 16) + 0.7152 * Canale(hex >> 8) + 0.0722 * Canale(hex);
    }

    /// <summary>Il testo che sta sopra un fondo pieno di quel colore: scuro sui colori tenui, bianco sui colori pieni.</summary>
    public static Color Sopra(uint hex) => Luminanza(hex) > 0.4 ? SopraAccento : Colors.White;

    public static Color Colore(uint hex, double alfa = 1) =>
        Color.FromArgb((byte)Math.Round(alfa * 255), (byte)((hex >> 16) & 0xFF), (byte)((hex >> 8) & 0xFF), (byte)(hex & 0xFF));

    public static uint Esadecimale(Color colore) => ((uint)colore.R << 16) | ((uint)colore.G << 8) | colore.B;

    /// <summary><c>#RRGGBB</c> in numero; <c>null</c> se non è scritto bene.</summary>
    public static uint? DaTesto(string testo)
    {
        var pulito = testo.Trim('#', ' ');
        return pulito.Length == 6 && uint.TryParse(pulito, System.Globalization.NumberStyles.HexNumber, null, out var v) ? v : null;
    }

    /// <summary>
    /// Le risorse dei colori, una per tema: le viste le leggono per nome (<c>Fondo</c>, <c>Piano</c>, <c>Inchiostro</c>,
    /// <c>Inchiostro2</c>, <c>Inchiostro3</c>, <c>Filo</c>) e cambiano da sole quando cambia il tema della finestra.
    /// </summary>
    public static void Registra(IResourceDictionary risorse)
    {
        risorse.ThemeDictionaries[ThemeVariant.Light] = Dizionario(scuro: false);
        risorse.ThemeDictionaries[ThemeVariant.Dark] = Dizionario(scuro: true);
    }

    static ResourceDictionary Dizionario(bool scuro)
    {
        uint Scegli((uint Chiaro, uint Scuro) c) => scuro ? c.Scuro : c.Chiaro;
        return new ResourceDictionary
        {
            ["Fondo"] = new SolidColorBrush(Colore(Scegli(Fondo))),
            ["Piano"] = new SolidColorBrush(Colore(Scegli(Piano))),
            ["Inchiostro"] = new SolidColorBrush(Colore(Scegli(Inchiostro))),
            ["Inchiostro2"] = new SolidColorBrush(Colore(Scegli(Inchiostro2))),
            ["Inchiostro3"] = new SolidColorBrush(Colore(Scegli(Inchiostro3))),
            ["Filo"] = new SolidColorBrush(Colore(Scegli(Inchiostro), AlfaFilo)),
            // le righe scelte insieme (Ctrl-clic): più deciso del piano che compare passando sopra (Tema.scelta del Mac)
            ["Scelta"] = new SolidColorBrush(Colore(Scegli(Inchiostro), 0.12)),
            // la scritta d'aiuto dei campi di testo, come quella di sistema del Mac
            ["Segnaposto"] = new SolidColorBrush(scuro ? Colore(0xD3D3D3) : Colore(0x3A3A39)),
            // la pista dell'interruttore spento e del cursore, come i controlli piccoli del Mac
            ["Interruttore"] = new SolidColorBrush(scuro ? Colore(0xFFFFFF, 0.12) : Colore(0x000000, 0.11)),
            // i veli d'inchiostro (`Tema.inchiostro.opacity(…)` del Mac): sul fondo e sulle schede colorate dei profili
            ["Velo4"] = new SolidColorBrush(Colore(Scegli(Inchiostro), 0.04)),
            ["Velo8"] = new SolidColorBrush(Colore(Scegli(Inchiostro), 0.08)),
            ["Velo10"] = new SolidColorBrush(Colore(Scegli(Inchiostro), 0.10)),
            // il piano velato della colonna della finestra dei badge, il fondo velato sopra le immagini
            ["PianoVelato"] = new SolidColorBrush(Colore(Scegli(Piano), 0.45)),
            ["FondoVelato"] = new SolidColorBrush(Colore(Scegli(Fondo), 0.6)),
            // l'accento per testi e linee: lo riscrive `Aspetto` quando cambia
            ["AccentoTesto"] = new SolidColorBrush(Colore(AccentoBase)),
        };
    }
}

/// <summary>I pesi di Plus Jakarta Sans inclusi nell'app.</summary>
public enum Peso { Regolare, Medio, Semi, Grassetto, Extra }

public static class PesoEstensioni
{
    public static FontWeight Spessore(this Peso peso) => peso switch
    {
        Peso.Regolare => FontWeight.Regular,
        Peso.Medio => FontWeight.Medium,
        Peso.Semi => FontWeight.SemiBold,
        Peso.Grassetto => FontWeight.Bold,
        _ => FontWeight.ExtraBold,
    };
}

/// <summary>Il peso del tratto delle icone, come <c>Font.Weight</c> degli SF Symbols.</summary>
public enum PesoIcona { Regolare, Medio, Semi, Grassetto }

public static class Tempo
{
    /// <summary>Minuti e secondi: <c>3:07</c>.</summary>
    public static string ComeTempo(this double secondi)
    {
        if (!double.IsFinite(secondi) || secondi < 0) return "0:00";
        var s = (int)Math.Floor(secondi);
        return $"{s / 60}:{s % 60:00}";
    }
}
