// Gli aiuti comuni: leggere un file di spec/fixtures e raccogliere le differenze, così una sola corsa le mostra tutte.
using System.Globalization;
using System.Text.Json;
using PlayerModels;

namespace Spec.Tests;

static class Dati
{
    /// <summary>Un file di spec/fixtures (copiato accanto alle prove), come documento JSON.</summary>
    public static JsonElement Leggi(string nome)
    {
        var percorso = Path.Combine(AppContext.BaseDirectory, "Fixtures", nome);
        if (!File.Exists(percorso)) throw new FileNotFoundException("Missing fixture", nome);
        using var documento = JsonDocument.Parse(File.ReadAllText(percorso));
        return documento.RootElement.Clone();
    }

    public static JsonElement Prendi(this JsonElement o, string chiave) => o.GetProperty(chiave);

    public static IEnumerable<JsonElement> Elenco(this JsonElement o, string chiave) => o.GetProperty(chiave).EnumerateArray();

    public static bool Nullo(this JsonElement e) => e.ValueKind == JsonValueKind.Null;

    public static bool Ha(this JsonElement o, string chiave) => o.TryGetProperty(chiave, out var v) && v.ValueKind != JsonValueKind.Null;

    /// <summary>Un numero; i valori non finiti sono scritti come testo («Infinity», «-Infinity», «NaN»).</summary>
    public static double D(this JsonElement e) => e.ValueKind switch
    {
        JsonValueKind.Number => e.GetDouble(),
        JsonValueKind.String => e.GetString() switch
        {
            "Infinity" => double.PositiveInfinity,
            "-Infinity" => double.NegativeInfinity,
            "NaN" => double.NaN,
            var s => double.Parse(s!, CultureInfo.InvariantCulture),
        },
        _ => throw new InvalidOperationException($"Not a number: {e}"),
    };

    public static double D(this JsonElement o, string chiave) => o.GetProperty(chiave).D();
    public static double? DN(this JsonElement o, string chiave) => o.Ha(chiave) ? o.GetProperty(chiave).D() : null;
    public static int I(this JsonElement o, string chiave) => o.GetProperty(chiave).GetInt32();
    public static int? IN(this JsonElement o, string chiave) => o.Ha(chiave) ? o.GetProperty(chiave).GetInt32() : null;
    public static long L(this JsonElement o, string chiave) => o.GetProperty(chiave).GetInt64();
    public static string S(this JsonElement o, string chiave) => o.GetProperty(chiave).GetString()!;
    public static string? SN(this JsonElement o, string chiave) => o.Ha(chiave) ? o.GetProperty(chiave).GetString() : null;
    public static bool B(this JsonElement o, string chiave) => o.GetProperty(chiave).GetBoolean();
    public static List<string> Testi(this JsonElement o, string chiave) => o.Elenco(chiave).Select(x => x.GetString()!).ToList();
    public static List<double> Numeri(this JsonElement o, string chiave) => o.Elenco(chiave).Select(x => x.D()).ToList();

    /// <summary>Un riferimento ad artista come lo scrive il generatore: <c>{name, id}</c>.</summary>
    public static ArtistRef Artista(this JsonElement o) => new(o.S("name"), o.SN("id"));

    /// <summary>Un istante in secondi dal 1970.</summary>
    public static DateTimeOffset Istante(this JsonElement e) => DateTimeOffset.UnixEpoch.AddSeconds(e.D());
}

/// <summary>Le differenze trovate: ognuna col nome del caso. Alla fine se ce n'è anche una sola la prova cade.</summary>
sealed class Differenze
{
    readonly List<string> righe = [];
    public int Controlli { get; private set; }

    public void Uguale<T>(string caso, T atteso, T trovato)
    {
        Controlli++;
        if (!EqualityComparer<T>.Default.Equals(atteso, trovato)) righe.Add($"{caso}: expected {Mostra(atteso)}, got {Mostra(trovato)}");
    }

    public void Elenco<T>(string caso, IEnumerable<T> atteso, IEnumerable<T> trovato)
    {
        Controlli++;
        var a = atteso.ToList();
        var t = trovato.ToList();
        if (!a.SequenceEqual(t)) righe.Add($"{caso}: expected [{string.Join(", ", a.Select(x => Mostra(x)))}], got [{string.Join(", ", t.Select(x => Mostra(x)))}]");
    }

    /// <summary>Due numeri: uguali se tutti e due non finiti nello stesso modo, o vicini entro la tolleranza assoluta.</summary>
    public void Vicino(string caso, double atteso, double trovato, double tolleranza)
    {
        Controlli++;
        if (!Vicini(atteso, trovato, tolleranza)) righe.Add($"{caso}: expected {atteso:R}, got {trovato:R} (tol {tolleranza})");
    }

    public void Vicino(string caso, double? atteso, double? trovato, double tolleranza)
    {
        if (atteso is null || trovato is null) { Uguale(caso, atteso, trovato); return; }
        Vicino(caso, atteso.Value, trovato.Value, tolleranza);
    }

    /// <summary>Tolleranza relativa (con un minimo assoluto uguale alla stessa tolleranza, per i valori vicini a zero).</summary>
    public void Relativo(string caso, double atteso, double trovato, double tolleranza) =>
        Vicino(caso, atteso, trovato, tolleranza * Math.Max(1, Math.Abs(atteso)));

    public void Numeri(string caso, IReadOnlyList<double> atteso, IReadOnlyList<double> trovato, double tolleranza)
    {
        if (atteso.Count != trovato.Count) { Controlli++; righe.Add($"{caso}: expected {atteso.Count} values, got {trovato.Count}"); return; }
        for (var i = 0; i < atteso.Count; i++) Vicino($"{caso}[{i}]", atteso[i], trovato[i], tolleranza);
    }

    public void Vero(string caso, bool condizione, string perche)
    {
        Controlli++;
        if (!condizione) righe.Add($"{caso}: {perche}");
    }

    public static bool Vicini(double a, double b, double tolleranza)
    {
        if (double.IsNaN(a) || double.IsNaN(b)) return double.IsNaN(a) && double.IsNaN(b);
        if (double.IsInfinity(a) || double.IsInfinity(b)) return a == b;
        return Math.Abs(a - b) <= tolleranza;
    }

    /// <summary>Cade con tutte le differenze in fila, una per riga.</summary>
    public void Verifica()
    {
        Assert.True(Controlli > 0, "no checks were made");
        Assert.True(righe.Count == 0, $"{righe.Count} of {Controlli} checks differ:\n" + string.Join("\n", righe.Take(80)));
    }

    static string Mostra(object? x) => x switch
    {
        null => "null",
        string s => "\"" + s + "\"",
        double d => d.ToString("R", CultureInfo.InvariantCulture),
        _ => x.ToString() ?? "",
    };
}
