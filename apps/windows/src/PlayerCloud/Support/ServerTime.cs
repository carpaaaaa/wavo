// Traduzione di Packages/PlayerCloud/Sources/PlayerCloud/Support/ServerTime.swift.
using System.Text.Json;
using System.Text.Json.Serialization;

namespace PlayerCloud;

/// <summary>
/// Un istante come lo scrive il server: millisecondi dall'epoch Unix. Tiene il numero esatto (serve uguale per i
/// parametri <c>since</c>) e lo dà anche come data.
/// </summary>
[JsonConverter(typeof(ServerTimeConverter))]
public readonly record struct ServerTime(long Milliseconds) : IComparable<ServerTime>
{
    public ServerTime(DateTimeOffset date) : this(Coding.RoundedLong((date - DateTimeOffset.UnixEpoch).TotalMilliseconds)) { }

    public DateTimeOffset Date => DateTimeOffset.UnixEpoch.AddTicks(Milliseconds * TimeSpan.TicksPerMillisecond);

    public int CompareTo(ServerTime other) => Milliseconds.CompareTo(other.Milliseconds);

    public static bool operator <(ServerTime a, ServerTime b) => a.Milliseconds < b.Milliseconds;
    public static bool operator >(ServerTime a, ServerTime b) => a.Milliseconds > b.Milliseconds;
    public static bool operator <=(ServerTime a, ServerTime b) => a.Milliseconds <= b.Milliseconds;
    public static bool operator >=(ServerTime a, ServerTime b) => a.Milliseconds >= b.Milliseconds;

    public override string ToString() => Coding.Invariant(Milliseconds);
}

sealed class ServerTimeConverter : JsonConverter<ServerTime>
{
    public override ServerTime Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        if (reader.TokenType != JsonTokenType.Number) throw new JsonException("A server time must be a number.");
        // Un numero con la virgola (un client che codifica le date con le frazioni): si arrotonda come fa il server.
        return reader.TryGetInt64(out var whole) ? new ServerTime(whole) : new ServerTime(Coding.RoundedLong(reader.GetDouble()));
    }

    public override void Write(Utf8JsonWriter writer, ServerTime value, JsonSerializerOptions options) => writer.WriteNumberValue(value.Milliseconds);
}

/// <summary>
/// Un valore scelto da un elenco che il server può allungare: quello che non si conosce ancora resta com'è scritto,
/// invece di far fallire la lettura di tutta la risposta.
/// </summary>
public interface IOpenValue<TSelf> where TSelf : struct, IOpenValue<TSelf>
{
    string RawValue { get; }
    static abstract TSelf Create(string rawValue);
}

/// <summary>Legge e scrive un valore aperto come la sua stringa.</summary>
public sealed class OpenValueConverter<T> : JsonConverter<T> where T : struct, IOpenValue<T>
{
    public override T Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        if (reader.TokenType != JsonTokenType.String) throw new JsonException($"Expected a string for {typeof(T).Name}.");
        return T.Create(reader.GetString()!);
    }

    public override void Write(Utf8JsonWriter writer, T value, JsonSerializerOptions options) => writer.WriteStringValue(value.RawValue ?? "");
}
