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

    public uint AccentoHex
    {
        get => accentoHex;
        set { if (Imposta(ref accentoHex, value)) { if (ricorda) Preferenze.Imposta("accento", $"{value & 0xFFFFFF:X6}"); Applica(); } }
    }
    public Modo ModoTema
    {
        get => modo;
        set { if (Imposta(ref modo, value)) { if (ricorda) Preferenze.Imposta("tema", value.ToString()); Applica(); } }
    }

    /// <summary>Falso finché l'app non parte davvero: le prove cambiano tema e accento senza scriverli da nessuna parte.</summary>
    bool ricorda;

    /// <summary>All'avvio dell'app vera: il tema e l'accento scelti l'ultima volta, e da adesso si ricordano.</summary>
    public void Ricorda()
    {
        if (Preferenze.Testo("accento") is { } testo && uint.TryParse(testo, System.Globalization.NumberStyles.HexNumber, null, out var hex)) AccentoHex = hex;
        if (Enum.TryParse<Modo>(Preferenze.Testo("tema"), out var salvato)) ModoTema = salvato;
        ricorda = true;
    }

    public Color Accento => Tema.Colore(AccentoHex);
    /// <summary>Il testo sopra l'accento pieno: bianco sul rosso di base, scuro se chi usa l'app sceglie un accento tenue.</summary>
    public Color SopraAccento => Tema.Sopra(AccentoHex);

    public ThemeVariant Variante => ModoTema switch { Modo.Chiaro => ThemeVariant.Light, Modo.Scuro => ThemeVariant.Dark, _ => ThemeVariant.Default };

    /// <summary>
    /// L'accento per testi e linee: com'è sullo scuro, scurito (stessa tinta) sul chiaro quando è troppo tenue.
    /// Tenue vuol dire chiaro alla misura del contrasto, non alla luminosità: il rosso pieno resta com'è.
    /// </summary>
    public Color AccentoTesto(bool scuro) => AccentoTesto(AccentoHex, scuro);

    static Color AccentoTesto(uint hex, bool scuro)
    {
        if (scuro || Tema.Luminanza(hex) <= 0.4) return Tema.Colore(hex);
        var hsv = Tema.Colore(hex).ToHsv();
        return HsvColor.ToRgb(hsv.H, Math.Min(0.7, Math.Max(0.45, hsv.S * 1.6)), 0.42);
    }

    /// <summary>Porta accento e tema nelle risorse dell'app: le viste li leggono per nome e cambiano da sole.</summary>
    public void Applica(Application? app = null) => Colora(app ?? Application.Current, AccentoHex);

    /// <summary>
    /// Mostra un accento in tutta l'app senza sceglierlo (mentre si trascina il cursore del colore): non si ricorda e
    /// non avvisa, così la pagina delle impostazioni non si ridisegna sotto il dito.
    /// </summary>
    public void Anteprima(uint hex) => Colora(Application.Current, hex);

    void Colora(Application? app, uint hex)
    {
        if (app is null) return;
        app.Resources["Accento"] = new SolidColorBrush(Tema.Colore(hex));
        app.Resources["SopraAccento"] = new SolidColorBrush(Tema.Sopra(hex));
        if (app.Resources.ThemeDictionaries.TryGetValue(ThemeVariant.Light, out var chiaro) && chiaro is IResourceDictionary c)
            c["AccentoTesto"] = new SolidColorBrush(AccentoTesto(hex, scuro: false));
        if (app.Resources.ThemeDictionaries.TryGetValue(ThemeVariant.Dark, out var scuro) && scuro is IResourceDictionary s)
            s["AccentoTesto"] = new SolidColorBrush(AccentoTesto(hex, scuro: true));
        app.RequestedThemeVariant = Variante;
    }
}
