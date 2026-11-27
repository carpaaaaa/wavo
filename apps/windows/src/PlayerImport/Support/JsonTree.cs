// Traduzione di Packages/PlayerImport/Sources/PlayerImport/Support/JSON.swift, più quello che in Swift fanno
// JSONSerialization e JSONEncoder: un albero di valori sciolti (dizionari, liste, testi, numeri, vero e falso)
// e due modi di scriverlo.
using System.Globalization;
using System.Text;
using System.Text.Json;

namespace PlayerImport;

/// <summary>Il <c>null</c> scritto in un JSON: c'è, ma non è niente (come <c>NSNull</c>).</summary>
internal sealed class JsonNull
{
    public static readonly JsonNull Value = new();
    JsonNull() { }
}

/// <summary>
/// Un oggetto da scrivere, coi campi nell'ordine in cui si aggiungono. Quando si legge si usa invece un
/// <see cref="Dictionary{TKey,TValue}"/>, dove l'ordine non conta.
/// </summary>
internal sealed class JsonFields : List<KeyValuePair<string, object?>>
{
    public void Add(string key, object? value) => Add(new KeyValuePair<string, object?>(key, value));

    /// <summary>Aggiunge solo se il valore c'è (come <c>encodeIfPresent</c>).</summary>
    public void AddIfPresent(string key, object? value)
    {
        if (value is not null) Add(key, value);
    }
}

/// <summary>
/// Letture prudenti da un JSON già aperto: ogni campo può mancare o essere di un altro tipo, e non deve far cadere niente.
/// I numeri si comportano come <c>NSNumber</c>: un intero vale anche come decimale, un decimale esatto anche come intero.
/// </summary>
internal static class JsonTree
{
    // MARK: Aprire

    public static object? Parse(byte[] data)
    {
        // un file salvato su Windows ha spesso il segno UTF-8 in testa: JSONSerialization lo salta, JsonDocument no
        var start = data.Length >= 3 && data[0] == 0xEF && data[1] == 0xBB && data[2] == 0xBF ? 3 : 0;
        try
        {
            using var document = JsonDocument.Parse(data.AsMemory(start), new JsonDocumentOptions { MaxDepth = 512 });
            return FromElement(document.RootElement);
        }
        catch (Exception e) when (e is JsonException or ArgumentException or InvalidOperationException)
        {
            return null;
        }
    }

    public static object? Parse(string text) => Parse(Encoding.UTF8.GetBytes(text));

    public static object? FromElement(JsonElement element)
    {
        switch (element.ValueKind)
        {
            case JsonValueKind.Object:
                var dict = new Dictionary<string, object?>(StringComparer.Ordinal);
                // come JSONSerialization: a chiave doppia vince l'ultima
                foreach (var property in element.EnumerateObject()) dict[property.Name] = FromElement(property.Value);
                return dict;
            case JsonValueKind.Array:
                var list = new List<object?>(element.GetArrayLength());
                foreach (var item in element.EnumerateArray()) list.Add(FromElement(item));
                return list;
            case JsonValueKind.String:
                return element.GetString();
            case JsonValueKind.Number:
                var raw = element.GetRawText();
                if (!raw.Contains('.') && !raw.Contains('e') && !raw.Contains('E') && element.TryGetInt64(out var whole)) return whole;
                return element.GetDouble();
            case JsonValueKind.True:
                return true;
            case JsonValueKind.False:
                return false;
            default:
                return JsonNull.Value;
        }
    }

    // MARK: Leggere

    public static Dictionary<string, object?>? Dict(object? value) => value as Dictionary<string, object?>;

    public static List<object?>? Array(object? value) => value as List<object?>;

    /// <summary>Gli oggetti di una lista, scartando quello che oggetto non è.</summary>
    public static List<Dictionary<string, object?>> Dicts(object? value) =>
        Array(value)?.OfType<Dictionary<string, object?>>().ToList() ?? [];

    /// <summary>Il valore sotto una chiave, o <c>null</c> se la chiave non c'è.</summary>
    public static object? Get(this Dictionary<string, object?>? dict, string key) =>
        dict is not null && dict.TryGetValue(key, out var value) ? value : null;

    /// <summary>Vero se la chiave c'è, anche col valore <c>null</c> (come <c>dict[key] != nil</c>).</summary>
    public static bool Has(this Dictionary<string, object?>? dict, string key) => dict is not null && dict.ContainsKey(key);

    /// <summary>Una stringa non vuota, senza spazi ai bordi.</summary>
    public static string? Text(object? value) => (value as string)?.Trimmed().NilIfEmpty();

    /// <summary>Un identificativo: i servizi lo scrivono a volte come numero e a volte come stringa.</summary>
    public static string? Id(object? value)
    {
        if (Text(value) is string text) return text;
        if (value is string) return null;
        if (value is long number) return number.ToString(CultureInfo.InvariantCulture);
        if (value is double d && double.IsFinite(d) && Math.Abs(d) < 1e15 && d == Math.Round(d)) return ((long)d).ToString(CultureInfo.InvariantCulture);
        return null;
    }

    /// <summary>Un intero, come <c>JSON.int</c>: anche scritto come testo, troncato se è decimale, mai assurdo.</summary>
    public static long? Long(object? value)
    {
        if (value is string text) return Numbers.ParseLong(text.Trimmed());
        if (value is long number) return number;
        if (value is bool flag) return flag ? 1 : 0;
        if (value is double d && double.IsFinite(d) && Math.Abs(d) < 1e15) return (long)d;
        return null;
    }

    /// <summary>Come <see cref="Long"/>, ma dentro i limiti di un <c>int</c>.</summary>
    public static int? Int(object? value) => Long(value) is long l && l is >= int.MinValue and <= int.MaxValue ? (int)l : null;

    /// <summary>Un numero decimale, come <c>value as? Double</c>: anche un intero lo è.</summary>
    public static double? Double(object? value) => value switch
    {
        double d => d,
        long l => l,
        _ => null,
    };

    public static bool? Bool(object? value) => value switch
    {
        bool flag => flag,
        long l when l is 0 or 1 => l == 1,
        double d when d is 0 or 1 => d == 1,
        _ => null,
    };

    /// <summary>Scende lungo un percorso di chiavi.</summary>
    public static object? Path(object? value, params string[] keys)
    {
        var current = value;
        foreach (var key in keys)
        {
            if (Dict(current) is not { } dict || !dict.TryGetValue(key, out var next)) return null;
            current = next;
        }
        return current;
    }

    /// <summary>
    /// Cerca in profondità il primo oggetto che supera la prova: serve quando una pagina sposta i dati di un livello.
    /// I rami elencati in <paramref name="skipping"/> non si aprono nemmeno.
    /// </summary>
    public static Dictionary<string, object?>? FirstDict(object? value, Func<Dictionary<string, object?>, bool> test, int depth = 12,
        IReadOnlySet<string>? skipping = null)
    {
        if (depth <= 0) return null;
        if (Dict(value) is { } dict)
        {
            if (test(dict)) return dict;
            foreach (var key in dict.Keys.Order(StringComparer.Ordinal))
            {
                if (skipping is not null && skipping.Contains(key)) continue;
                if (FirstDict(dict[key], test, depth - 1, skipping) is { } found) return found;
            }
        }
        else if (Array(value) is { } list)
        {
            foreach (var element in list)
                if (FirstDict(element, test, depth - 1, skipping) is { } found) return found;
        }
        return null;
    }

    // MARK: Scrivere

    /// <summary>JSON compatto con le chiavi in ordine (come <c>JSONSerialization</c> con <c>.sortedKeys</c>).</summary>
    public static string Compact(object? value)
    {
        var sb = new StringBuilder();
        WriteApple(sb, value, pretty: false, indent: 0);
        return sb.ToString();
    }

    /// <summary>
    /// JSON come lo scrive <c>JSONEncoder</c> con <c>[.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]</c>: due spazi,
    /// «chiave : valore», chiavi in ordine, le barre non si proteggono. Due salvataggi uguali danno due file uguali.
    /// </summary>
    public static string Pretty(object? value)
    {
        var sb = new StringBuilder();
        WriteApple(sb, value, pretty: true, indent: 0);
        return sb.ToString();
    }

    static IEnumerable<KeyValuePair<string, object?>> Fields(object value) => value switch
    {
        JsonFields fields => fields,
        Dictionary<string, object?> dict => dict,
        _ => [],
    };

    static void WriteApple(StringBuilder sb, object? value, bool pretty, int indent)
    {
        switch (value)
        {
            case null or JsonNull:
                sb.Append("null");
                break;
            case string text:
                WriteString(sb, text);
                break;
            case bool flag:
                sb.Append(flag ? "true" : "false");
                break;
            case JsonFields or Dictionary<string, object?>:
                var fields = Fields(value).OrderBy(f => f.Key, StringComparer.Ordinal).ToList();
                if (fields.Count == 0) { sb.Append(pretty ? "{\n\n" + new string(' ', indent) + "}" : "{}"); break; }
                sb.Append('{');
                for (var k = 0; k < fields.Count; k++)
                {
                    if (k > 0) sb.Append(',');
                    if (pretty) sb.Append('\n').Append(' ', indent + 2);
                    WriteString(sb, fields[k].Key);
                    sb.Append(pretty ? " : " : ":");
                    WriteApple(sb, fields[k].Value, pretty, indent + 2);
                }
                if (pretty) sb.Append('\n').Append(' ', indent);
                sb.Append('}');
                break;
            case System.Collections.IEnumerable list:
                var items = list.Cast<object?>().ToList();
                if (items.Count == 0) { sb.Append(pretty ? "[\n\n" + new string(' ', indent) + "]" : "[]"); break; }
                sb.Append('[');
                for (var k = 0; k < items.Count; k++)
                {
                    if (k > 0) sb.Append(',');
                    if (pretty) sb.Append('\n').Append(' ', indent + 2);
                    WriteApple(sb, items[k], pretty, indent + 2);
                }
                if (pretty) sb.Append('\n').Append(' ', indent);
                sb.Append(']');
                break;
            default:
                sb.Append(NumberText(value));
                break;
        }
    }

    static string NumberText(object value) => value switch
    {
        int i => i.ToString(CultureInfo.InvariantCulture),
        long l => l.ToString(CultureInfo.InvariantCulture),
        double d => double.IsFinite(d) ? d.ToString("R", CultureInfo.InvariantCulture) : "null",
        _ => Convert.ToString(value, CultureInfo.InvariantCulture) ?? "null",
    };

    static void WriteString(StringBuilder sb, string text)
    {
        sb.Append('"');
        foreach (var c in text)
        {
            switch (c)
            {
                case '"': sb.Append("\\\""); break;
                case '\\': sb.Append("\\\\"); break;
                case '\n': sb.Append("\\n"); break;
                case '\r': sb.Append("\\r"); break;
                case '\t': sb.Append("\\t"); break;
                case '\b': sb.Append("\\b"); break;
                case '\f': sb.Append("\\f"); break;
                default:
                    if (c < 0x20) sb.Append("\\u").Append(((int)c).ToString("x4", CultureInfo.InvariantCulture));
                    else sb.Append(c);
                    break;
            }
        }
        sb.Append('"');
    }

    /// <summary>Scrive l'albero con lo scrittore di System.Text.Json, coi campi nell'ordine in cui stanno.</summary>
    public static void Write(Utf8JsonWriter writer, object? value)
    {
        switch (value)
        {
            case null or JsonNull: writer.WriteNullValue(); break;
            case string text: writer.WriteStringValue(text); break;
            case bool flag: writer.WriteBooleanValue(flag); break;
            case int i: writer.WriteNumberValue(i); break;
            case long l: writer.WriteNumberValue(l); break;
            case double d: writer.WriteNumberValue(d); break;
            case JsonFields or Dictionary<string, object?>:
                writer.WriteStartObject();
                foreach (var (key, field) in Fields(value))
                {
                    writer.WritePropertyName(key);
                    Write(writer, field);
                }
                writer.WriteEndObject();
                break;
            case System.Collections.IEnumerable list:
                writer.WriteStartArray();
                foreach (var item in list) Write(writer, item);
                writer.WriteEndArray();
                break;
            default: writer.WriteNullValue(); break;
        }
    }
}
