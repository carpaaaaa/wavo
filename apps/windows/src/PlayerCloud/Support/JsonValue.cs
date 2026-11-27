// Traduzione di Packages/PlayerCloud/Sources/PlayerCloud/Support/JSONValue.swift.
using System.Globalization;
using System.Text.Json;
using System.Text.Json.Serialization;
using PlayerModels;

namespace PlayerCloud;

/// <summary>Che tipo di valore JSON è un <see cref="JsonValue"/>.</summary>
public enum JsonKind { Null, Bool, Number, String, Array, Object }

/// <summary>
/// Un valore JSON qualunque. Serve dove il server conserva quello che riceve senza guardarci dentro (la vetrina del
/// profilo, i dati di una notifica, le istantanee di album e artisti) e per non perdere i campi che un client più
/// nuovo potrebbe aver aggiunto. Due valori sono uguali se lo è il loro contenuto, come in Swift.
/// </summary>
[JsonConverter(typeof(JsonValueConverter))]
public sealed class JsonValue : IEquatable<JsonValue>
{
    // Oltre 2^53 un numero con la virgola non è più un intero esatto.
    const double MaxExactInteger = 9_007_199_254_740_992;

    readonly bool boolean;
    readonly double number;
    readonly string? text;
    readonly ValueList<JsonValue>? array;
    readonly ValueMap<JsonValue>? obj;

    JsonValue(JsonKind kind, bool boolean = false, double number = 0, string? text = null, ValueList<JsonValue>? array = null,
              ValueMap<JsonValue>? obj = null)
    {
        Kind = kind; this.boolean = boolean; this.number = number; this.text = text; this.array = array; this.obj = obj;
    }

    public JsonKind Kind { get; }

    public static readonly JsonValue Null = new(JsonKind.Null);
    public static JsonValue Bool(bool value) => new(JsonKind.Bool, boolean: value);
    public static JsonValue Number(double value) => new(JsonKind.Number, number: value);
    public static JsonValue String(string value) => new(JsonKind.String, text: value);
    public static JsonValue Array(IEnumerable<JsonValue> values) => new(JsonKind.Array, array: new ValueList<JsonValue>(values));
    public static JsonValue Array(params JsonValue[] values) => new(JsonKind.Array, array: new ValueList<JsonValue>(values));
    public static JsonValue Object(IEnumerable<KeyValuePair<string, JsonValue>> fields) => new(JsonKind.Object, obj: new ValueMap<JsonValue>(fields));
    public static JsonValue Object(params (string Key, JsonValue Value)[] fields) =>
        new(JsonKind.Object, obj: new ValueMap<JsonValue>(fields.Select(f => KeyValuePair.Create(f.Key, f.Value))));

    public string? StringValue => Kind == JsonKind.String ? text : null;
    public bool? BoolValue => Kind == JsonKind.Bool ? boolean : null;
    public double? DoubleValue => Kind == JsonKind.Number ? number : null;

    /// <summary>Il numero come intero, solo se lo è davvero (niente virgola, niente oltre 2^53).</summary>
    public int? IntValue
    {
        get
        {
            if (Kind != JsonKind.Number || Math.Round(number, MidpointRounding.AwayFromZero) != number || Math.Abs(number) >= MaxExactInteger) return null;
            if (number > int.MaxValue || number < int.MinValue) return null;
            return (int)number;
        }
    }

    public ValueList<JsonValue>? ArrayValue => Kind == JsonKind.Array ? array : null;
    public ValueMap<JsonValue>? ObjectValue => Kind == JsonKind.Object ? obj : null;
    public bool IsNull => Kind == JsonKind.Null;

    /// <summary>Il campo di un oggetto, o nullo se non c'è o se questo non è un oggetto.</summary>
    public JsonValue? this[string key] => obj is not null && obj.TryGetValue(key, out var value) ? value : null;

    /// <summary>Qualunque valore visto come JSON generico (per esempio un brano dentro la vetrina del profilo).</summary>
    public static JsonValue Encoding<T>(T value) =>
        JsonSerializer.Deserialize<JsonValue>(JsonSerializer.SerializeToUtf8Bytes(value, Json.Options), Json.Options) ?? Null;

    /// <summary>Il percorso inverso: il JSON generico letto come un tipo preciso. Lancia se non ha la forma giusta.</summary>
    public T Decoded<T>() =>
        JsonSerializer.Deserialize<T>(JsonSerializer.SerializeToUtf8Bytes(this, Json.Options), Json.Options)
        ?? throw new JsonException("The value is null.");

    /// <summary>Il testo JSON compatto di questo valore.</summary>
    public string ToJson() => JsonSerializer.Serialize(this, Json.Options);

    public bool Equals(JsonValue? other)
    {
        if (other is null || Kind != other.Kind) return false;
        return Kind switch
        {
            JsonKind.Null => true,
            JsonKind.Bool => boolean == other.boolean,
            JsonKind.Number => number == other.number,
            JsonKind.String => text == other.text,
            JsonKind.Array => array!.Equals(other.array),
            _ => obj!.Equals(other.obj),
        };
    }

    public override bool Equals(object? obj) => Equals(obj as JsonValue);

    public override int GetHashCode() => Kind switch
    {
        JsonKind.Null => 0,
        JsonKind.Bool => boolean.GetHashCode(),
        JsonKind.Number => number.GetHashCode(),
        JsonKind.String => text!.GetHashCode(),
        JsonKind.Array => array!.GetHashCode(),
        _ => obj!.GetHashCode(),
    };

    public static bool operator ==(JsonValue? a, JsonValue? b) => a is null ? b is null : a.Equals(b);
    public static bool operator !=(JsonValue? a, JsonValue? b) => !(a == b);

    public override string ToString() => ToJson();

    internal static JsonValue Read(ref Utf8JsonReader reader)
    {
        switch (reader.TokenType)
        {
            case JsonTokenType.Null: return Null;
            case JsonTokenType.True: return Bool(true);
            case JsonTokenType.False: return Bool(false);
            case JsonTokenType.Number: return Number(reader.GetDouble());
            case JsonTokenType.String: return String(reader.GetString()!);
            case JsonTokenType.StartArray:
                {
                    var items = new List<JsonValue>();
                    while (reader.Read() && reader.TokenType != JsonTokenType.EndArray) items.Add(Read(ref reader));
                    return new JsonValue(JsonKind.Array, array: new ValueList<JsonValue>(items));
                }
            case JsonTokenType.StartObject:
                {
                    var fields = new List<KeyValuePair<string, JsonValue>>();
                    while (reader.Read() && reader.TokenType != JsonTokenType.EndObject)
                    {
                        var name = reader.GetString()!;
                        reader.Read();
                        fields.Add(KeyValuePair.Create(name, Read(ref reader)));
                    }
                    return new JsonValue(JsonKind.Object, obj: new ValueMap<JsonValue>(fields));
                }
            default:
                throw new JsonException($"Unexpected token {reader.TokenType}.");
        }
    }

    internal void Write(Utf8JsonWriter writer)
    {
        switch (Kind)
        {
            case JsonKind.Null: writer.WriteNullValue(); break;
            case JsonKind.Bool: writer.WriteBooleanValue(boolean); break;
            case JsonKind.Number:
                // I numeri interi escono senza virgola: il server li confronta e li ristampa così.
                if (Math.Round(number, MidpointRounding.AwayFromZero) == number && Math.Abs(number) < MaxExactInteger) writer.WriteNumberValue((long)number);
                else writer.WriteNumberValue(number);
                break;
            case JsonKind.String: writer.WriteStringValue(text); break;
            case JsonKind.Array:
                writer.WriteStartArray();
                foreach (var item in array!) item.Write(writer);
                writer.WriteEndArray();
                break;
            default:
                writer.WriteStartObject();
                foreach (var (key, value) in obj!)
                {
                    writer.WritePropertyName(key);
                    value.Write(writer);
                }
                writer.WriteEndObject();
                break;
        }
    }
}

/// <summary>Legge e scrive <see cref="JsonValue"/>. Un <c>null</c> del JSON diventa <see cref="JsonValue.Null"/>, non un riferimento nullo.</summary>
public sealed class JsonValueConverter : JsonConverter<JsonValue>
{
    public override bool HandleNull => true;

    public override JsonValue Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options) => JsonValue.Read(ref reader);

    public override void Write(Utf8JsonWriter writer, JsonValue value, JsonSerializerOptions options)
    {
        if (value is null) writer.WriteNullValue();
        else value.Write(writer);
    }
}

/// <summary>Piccoli aiuti per leggere e scrivere JSON come fa il resto del pacchetto.</summary>
static class Coding
{
    /// <summary>I byte JSON di un valore, con le regole di casa (<see cref="Json.Options"/>).</summary>
    public static byte[] Encode<T>(T value) => JsonSerializer.SerializeToUtf8Bytes(value, Json.Options);

    /// <summary>I byte JSON di un valore col suo tipo vero (i corpi delle richieste sono tipi privati).</summary>
    public static byte[] EncodeObject(object value) => JsonSerializer.SerializeToUtf8Bytes(value, value.GetType(), Json.Options);

    public static T Decode<T>(ReadOnlySpan<byte> data) =>
        JsonSerializer.Deserialize<T>(data, Json.Options) ?? throw new JsonException("The value is null.");

    /// <summary>Un numero letto come intero, arrotondato come fa Swift (a metà si va lontano dallo zero).</summary>
    public static long RoundedLong(double value) => (long)Math.Round(value, MidpointRounding.AwayFromZero);

    public static string Invariant(long value) => value.ToString(CultureInfo.InvariantCulture);
}
