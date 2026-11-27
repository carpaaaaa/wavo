// L'accento scelto e il tema: la classe `Aspetto` di apps/mac/Sources/App/Design/Tema.swift.
using Avalonia;
using Avalonia.Controls;
using Avalonia.Media;
using Avalonia.Styling;
using App.Design;

namespace App.Stato;

/// <summary>
/// L'accento scelto e come usarlo. Pieno va bene per i fondi (pulsanti, interruttori), col testo sopra che si sceglie
/// da solo; per testi, icone e linee sottili su fondo chiaro un accento tenue non si legge, e allora si scurisce.
/// </summary>
public sealed class Aspetto : Osservabile
{
    public enum Modo { Sistema, Chiaro, Scuro }

    uint accentoHex = Tema.AccentoBase;
    Modo modo = Modo.Sistema;

    public uint AccentoHex { get => accentoHex; set { if (Imposta(ref accentoHex, value)) Applica(); } }
    public Modo ModoTema { get => modo; set { if (Imposta(ref modo, value)) Applica(); } }

    public Color Accento => Tema.Colore(AccentoHex);
    /// <summary>Il testo sopra l'accento pieno: bianco sul rosso di base, scuro se chi usa l'app sceglie un accento tenue.</summary>
    public Color SopraAccento => Tema.Sopra(AccentoHex);

    public ThemeVariant Variante => ModoTema switch { Modo.Chiaro => ThemeVariant.Light, Modo.Scuro => ThemeVariant.Dark, _ => ThemeVariant.Default };

    /// <summary>
    /// L'accento per testi e linee: com'è sullo scuro, scurito (stessa tinta) sul chiaro quando è troppo tenue.
    /// Tenue vuol dire chiaro alla misura del contrasto, non alla luminosità: il rosso pieno resta com'è.
    /// </summary>
    public Color AccentoTesto(bool scuro)
    {
        if (scuro || Tema.Luminanza(AccentoHex) <= 0.4) return Accento;
        var hsv = Accento.ToHsv();
        return HsvColor.ToRgb(hsv.H, Math.Min(0.7, Math.Max(0.45, hsv.S * 1.6)), 0.42);
    }

    /// <summary>Porta accento e tema nelle risorse dell'app: le viste li leggono per nome e cambiano da sole.</summary>
    public void Applica(Application? app = null)
    {
        app ??= Application.Current;
        if (app is null) return;
        app.Resources["Accento"] = new SolidColorBrush(Accento);
        app.Resources["SopraAccento"] = new SolidColorBrush(SopraAccento);
        if (app.Resources.ThemeDictionaries.TryGetValue(ThemeVariant.Light, out var chiaro) && chiaro is IResourceDictionary c)
            c["AccentoTesto"] = new SolidColorBrush(AccentoTesto(scuro: false));
        if (app.Resources.ThemeDictionaries.TryGetValue(ThemeVariant.Dark, out var scuro) && scuro is IResourceDictionary s)
            s["AccentoTesto"] = new SolidColorBrush(AccentoTesto(scuro: true));
        app.RequestedThemeVariant = Variante;
    }
}
