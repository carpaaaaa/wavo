// In Swift gli elenchi e i dizionari si confrontano per valore; qui servono due tipi che lo fanno, così i record che
// li contengono restano uguali quando lo è il loro contenuto (come le struct Hashable di Swift).
using System.Collections;
using System.Runtime.CompilerServices;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace PlayerCloud;

/// <summary>Un elenco che non cambia e si confronta per valore. Si scrive anche con <c>[a, b, c]</c>.</summary>
[CollectionBuilder(typeof(ValueList), nameof(ValueList.Create))]
[JsonConverter(typeof(ValueListConverterFactory))]
public sealed class ValueList<T> : IReadOnlyList<T>, IEquatable<ValueList<T>>
{
    readonly T[] items;

    public static readonly ValueList<T> Empty = new([]);

    public ValueList(IEnumerable<T> items) => this.items = items as T[] is { } array ? (T[])array.Clone() : items.ToArray();

    internal ValueList(T[] items, bool owned) => this.items = items;

    public int Count => items.Length;
    public T this[int index] => items[index];

    public IEnumerator<T> GetEnumerator() => ((IEnumerable<T>)items).GetEnumerator();
    IEnumerator IEnumerable.GetEnumerator() => items.GetEnumerator();

    public bool Equals(ValueList<T>? other) =>
        other is not null && (ReferenceEquals(this, other) || items.AsSpan().SequenceEqual(other.items, EqualityComparer<T>.Default));

    public override bool Equals(object? obj) => Equals(obj as ValueList<T>);

    public override int GetHashCode()
    {
        var hash = new HashCode();
        foreach (var item in items) hash.Add(item);
        return hash.ToHashCode();
    }

    public static bool operator ==(ValueList<T>? a, ValueList<T>? b) => a is null ? b is null : a.Equals(b);
    public static bool operator !=(ValueList<T>? a, ValueList<T>? b) => !(a == b);

    public override string ToString() => "[" + string.Join(", ", items) + "]";
}

public static class ValueList
{
    public static ValueList<T> Create<T>(ReadOnlySpan<T> items) => items.IsEmpty ? ValueList<T>.Empty : new ValueList<T>(items.ToArray(), owned: true);

    /// <summary>Un elenco da una sequenza qualunque.</summary>
    public static ValueList<T> ToValueList<T>(this IEnumerable<T> items) => new(items);
}

/// <summary>Un dizionario con chiavi di testo che non cambia e si confronta per valore. Tiene l'ordine d'inserimento.</summary>
[JsonConverter(typeof(ValueMapConverterFactory))]
public sealed class ValueMap<TValue> : IReadOnlyDictionary<string, TValue>, IEquatable<ValueMap<TValue>>
{
    readonly Dictionary<string, TValue> map;
    readonly string[] order;

    public static readonly ValueMap<TValue> Empty = new([]);

    public ValueMap(IEnumerable<KeyValuePair<string, TValue>> pairs)
    {
        map = new Dictionary<string, TValue>(StringComparer.Ordinal);
        var keys = new List<string>();
        foreach (var (key, value) in pairs)
        {
            // Come in un oggetto JSON: una chiave ripetuta vale l'ultima volta.
            if (!map.ContainsKey(key)) keys.Add(key);
            map[key] = value;
        }
        order = keys.ToArray();
    }

    public static implicit operator ValueMap<TValue>(Dictionary<string, TValue> dictionary) => new(dictionary);

    public TValue this[string key] => map[key];
    public IEnumerable<string> Keys => order;
    public IEnumerable<TValue> Values => order.Select(k => map[k]);
    public int Count => order.Length;
    public bool ContainsKey(string key) => map.ContainsKey(key);
    public bool TryGetValue(string key, out TValue value) => map.TryGetValue(key, out value!);

    /// <summary>Lo stesso dizionario con un campo in più (o cambiato).</summary>
    public ValueMap<TValue> Setting(string key, TValue value) => new(this.Where(p => p.Key != key).Append(KeyValuePair.Create(key, value)));

    /// <summary>Lo stesso dizionario senza un campo.</summary>
    public ValueMap<TValue> Removing(string key) => ContainsKey(key) ? new(this.Where(p => p.Key != key)) : this;

    public IEnumerator<KeyValuePair<string, TValue>> GetEnumerator() => order.Select(k => KeyValuePair.Create(k, map[k])).GetEnumerator();
    IEnumerator IEnumerable.GetEnumerator() => GetEnumerator();

    /// <summary>Uguali se hanno le stesse chiavi con gli stessi valori, in qualunque ordine.</summary>
    public bool Equals(ValueMap<TValue>? other)
    {
        if (other is null) return false;
        if (ReferenceEquals(this, other)) return true;
        if (Count != other.Count) return false;
        foreach (var (key, value) in map)
            if (!other.map.TryGetValue(key, out var otherValue) || !EqualityComparer<TValue>.Default.Equals(value, otherValue)) return false;
        return true;
    }

    public override bool Equals(object? obj) => Equals(obj as ValueMap<TValue>);

    public override int GetHashCode()
    {
        // Indipendente dall'ordine, come l'uguaglianza.
        var hash = 0;
        foreach (var (key, value) in map) hash ^= HashCode.Combine(key, value);
        return hash;
    }

    public static bool operator ==(ValueMap<TValue>? a, ValueMap<TValue>? b) => a is null ? b is null : a.Equals(b);
    public static bool operator !=(ValueMap<TValue>? a, ValueMap<TValue>? b) => !(a == b);

    public override string ToString() => "{" + string.Join(", ", this.Select(p => $"{p.Key}: {p.Value}")) + "}";
}

public static class ValueMap
{
    public static ValueMap<TValue> Of<TValue>(params (string Key, TValue Value)[] pairs) => new(pairs.Select(p => KeyValuePair.Create(p.Key, p.Value)));
}

sealed class ValueListConverterFactory : JsonConverterFactory
{
    public override bool CanConvert(Type typeToConvert) => typeToConvert.IsGenericType && typeToConvert.GetGenericTypeDefinition() == typeof(ValueList<>);

    public override JsonConverter CreateConverter(Type typeToConvert, JsonSerializerOptions options) =>
        (JsonConverter)Activator.CreateInstance(typeof(ValueListConverter<>).MakeGenericType(typeToConvert.GetGenericArguments()[0]))!;
}

sealed class ValueListConverter<T> : JsonConverter<ValueList<T>>
{
    public override ValueList<T> Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        var items = JsonSerializer.Deserialize<List<T>>(ref reader, options) ?? [];
        return new ValueList<T>(items.ToArray(), owned: true);
    }

    public override void Write(Utf8JsonWriter writer, ValueList<T> value, JsonSerializerOptions options)
    {
        writer.WriteStartArray();
        foreach (var item in value) JsonSerializer.Serialize(writer, item, options);
        writer.WriteEndArray();
    }
}

sealed class ValueMapConverterFactory : JsonConverterFactory
{
    public override bool CanConvert(Type typeToConvert) => typeToConvert.IsGenericType && typeToConvert.GetGenericTypeDefinition() == typeof(ValueMap<>);

    public override JsonConverter CreateConverter(Type typeToConvert, JsonSerializerOptions options) =>
        (JsonConverter)Activator.CreateInstance(typeof(ValueMapConverter<>).MakeGenericType(typeToConvert.GetGenericArguments()[0]))!;
}

sealed class ValueMapConverter<TValue> : JsonConverter<ValueMap<TValue>>
{
    public override ValueMap<TValue> Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        if (reader.TokenType != JsonTokenType.StartObject) throw new JsonException("Expected an object.");
        var pairs = new List<KeyValuePair<string, TValue>>();
        while (reader.Read() && reader.TokenType != JsonTokenType.EndObject)
        {
            var key = reader.GetString()!;
            reader.Read();
            pairs.Add(KeyValuePair.Create(key, JsonSerializer.Deserialize<TValue>(ref reader, options)!));
        }
        return new ValueMap<TValue>(pairs);
    }

    public override void Write(Utf8JsonWriter writer, ValueMap<TValue> value, JsonSerializerOptions options)
    {
        writer.WriteStartObject();
        foreach (var (key, item) in value)
        {
            writer.WritePropertyName(key);
            JsonSerializer.Serialize(writer, item, options);
        }
        writer.WriteEndObject();
    }
}
