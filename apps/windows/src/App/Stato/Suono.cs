// Le regolazioni del suono come le vede l'interfaccia (sul Mac stanno in Viste/VistaSuono.swift).
using System.Text.Json;
using System.Text.Json.Serialization;

namespace App.Stato;

/// <summary>Una curva pronta dell'equalizzatore, letta da <c>eq-presets.json</c> (lo stesso file su ogni piattaforma).</summary>
public sealed record CurvaPronta(
    [property: JsonPropertyName("id")] string Id,
    [property: JsonPropertyName("it")] string It,
    [property: JsonPropertyName("en")] string En,
    [property: JsonPropertyName("db")] IReadOnlyList<double> Db);

public enum VolumeUniforme { No, Basso, Normale, Alto }

public sealed class Suono : Osservabile
{
    public static readonly string[] Bande = ["31", "62", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"];
    public const double Limite = 12;

    bool equalizzatore = true;
    double[] guadagni = new double[10];
    string? curva = "flat";
    double dissolvenza = 6;
    VolumeUniforme volume = VolumeUniforme.Normale;
    bool albumSenzaPause = true;
    bool ricordaPerUscita = true;

    public bool Equalizzatore { get => equalizzatore; set => Imposta(ref equalizzatore, value); }
    public IReadOnlyList<double> Guadagni => guadagni;
    public string? Curva { get => curva; private set => Imposta(ref curva, value); }
    /// <summary>Secondi di dissolvenza fra un brano e l'altro; zero è spenta davvero.</summary>
    public double Dissolvenza { get => dissolvenza; set => Imposta(ref dissolvenza, Math.Round(Math.Clamp(value, 0, 12))); }
    public VolumeUniforme Volume { get => volume; set => Imposta(ref volume, value); }
    public bool AlbumSenzaPause { get => albumSenzaPause; set => Imposta(ref albumSenzaPause, value); }
    public bool RicordaPerUscita { get => ricordaPerUscita; set => Imposta(ref ricordaPerUscita, value); }
    public IReadOnlyList<CurvaPronta> Curve { get; }

    public Suono()
    {
        Curve = Leggi();
    }

    static IReadOnlyList<CurvaPronta> Leggi()
    {
        using var flusso = typeof(Suono).Assembly.GetManifestResourceStream("eq-presets.json");
        if (flusso is null) return [];
        using var documento = JsonDocument.Parse(flusso);
        return documento.RootElement.GetProperty("preset").Deserialize<List<CurvaPronta>>(PlayerModels.Json.Options) ?? [];
    }

    public static string Nome(VolumeUniforme v) => v switch
    {
        VolumeUniforme.No => "Off", VolumeUniforme.Basso => "Quiet", VolumeUniforme.Normale => "Normal", _ => "Loud",
    };

    public void Applica(CurvaPronta pronta)
    {
        guadagni = pronta.Db.Take(10).ToArray();
        Avvisa(nameof(Guadagni));
        Curva = pronta.Id;
    }

    public void ImpostaBanda(int banda, double valore)
    {
        guadagni[banda] = Math.Round(Math.Clamp(valore, -Limite, Limite) * 2) / 2;
        Avvisa(nameof(Guadagni));
        Curva = null;
    }
}
