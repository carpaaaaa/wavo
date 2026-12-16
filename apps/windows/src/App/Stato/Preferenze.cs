// Le preferenze dell'app: quello che sul Mac sta in UserDefaults. Un piccolo file JSON nella cartella dei dati.
using System.Text.Json;
using System.Text.Json.Nodes;

namespace App.Stato;

/// <summary>
/// Le scelte da ricordare fra un avvio e l'altro (riproduzione automatica, ordine delle sorgenti, pubblicità del
/// lettore web, Discord). Finché l'app non chiama <see cref="Usa"/> restano in memoria: le prove e gli scatti non
/// scrivono mai le preferenze di chi li fa girare.
/// </summary>
public static class Preferenze
{
    static readonly object chiave = new();
    static JsonObject valori = new();
    static string? file;

    /// <summary>Legge le preferenze da quel file e da adesso le scrive lì.</summary>
    public static void Usa(string percorso)
    {
        lock (chiave)
        {
            file = percorso;
            try { valori = File.Exists(percorso) ? JsonNode.Parse(File.ReadAllText(percorso)) as JsonObject ?? new() : new(); }
            catch (Exception)
            {
                // un file rotto non si butta: si mette da parte
                try { File.Move(percorso, percorso + ".bak", overwrite: true); } catch (Exception) { }
                valori = new();
            }
        }
    }

    /// <summary>Per le prove che hanno usato un file: da adesso di nuovo solo in memoria, vuote.</summary>
    internal static void SoloInMemoria()
    {
        lock (chiave) { file = null; valori = new(); }
    }

    public static bool? Vero(string nome)
    {
        lock (chiave) return valori[nome] is JsonValue v && v.TryGetValue<bool>(out var b) ? b : null;
    }

    public static string? Testo(string nome)
    {
        lock (chiave) return valori[nome] is JsonValue v && v.TryGetValue<string>(out var s) ? s : null;
    }

    public static double? Numero(string nome)
    {
        lock (chiave) return valori[nome] is JsonValue v && v.TryGetValue<double>(out var d) && double.IsFinite(d) ? d : null;
    }

    public static void Imposta(string nome, bool valore) => Scrivi(nome, JsonValue.Create(valore));

    public static void Imposta(string nome, double valore) => Scrivi(nome, JsonValue.Create(valore));

    public static void Imposta(string nome, string? valore) => Scrivi(nome, valore is null ? null : JsonValue.Create(valore));

    static void Scrivi(string nome, JsonNode? nodo)
    {
        string? testo = null, dove;
        lock (chiave)
        {
            if (nodo is null) valori.Remove(nome); else valori[nome] = nodo;
            dove = file;
            if (dove is not null) testo = valori.ToJsonString(new JsonSerializerOptions { WriteIndented = true });
        }
        if (dove is null || testo is null) return;
        try
        {
            var provvisorio = dove + ".tmp";
            File.WriteAllText(provvisorio, testo);
            File.Move(provvisorio, dove, overwrite: true);
        }
        catch (Exception) { }
    }
}
