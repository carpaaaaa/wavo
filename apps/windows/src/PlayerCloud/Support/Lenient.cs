// I campi che Swift legge con `try?`: uno scritto male vale come assente, invece di far cadere tutta la risposta.
using System.Text.Json;
using System.Text.Json.Serialization;
using PlayerModels;

namespace PlayerCloud;

/// <summary>Legge il campo col suo tipo; se non ha la forma attesa vale il valore vuoto del tipo.</summary>
sealed class LenientConverter<T> : JsonConverter<T>
{
    public override T? Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        using var document = JsonDocument.ParseValue(ref reader);
        try
        {
            return document.RootElement.Deserialize<T>(options);
        }
        catch (Exception error) when (error is JsonException or FormatException or InvalidOperationException or NotSupportedException)
        {
            return default;
        }
    }

    public override void Write(Utf8JsonWriter writer, T value, JsonSerializerOptions options) => JsonSerializer.Serialize(writer, value, options);
}

/// <summary>
/// Un indirizzo scritto da un altro client (la figura di un brano, per esempio): uno vuoto, scritto male o di un altro
/// tipo vale nessun indirizzo, come <c>URL(string:)</c> che restituisce nil in Swift.
/// </summary>
sealed class LenientUrlConverter : JsonConverter<Uri?>
{
    public override bool HandleNull => true;

    public override Uri? Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        if (reader.TokenType != JsonTokenType.String)
        {
            reader.Skip();
            return null;
        }
        return Urls.Parse(reader.GetString());
    }

    public override void Write(Utf8JsonWriter writer, Uri? value, JsonSerializerOptions options)
    {
        if (value is null) writer.WriteNullValue();
        else writer.WriteStringValue(value.OriginalString);
    }
}

/// <summary>Una posizione che può arrivare con la virgola (la fine esatta di un brano): qui vale al millisecondo.</summary>
sealed class RoundedIntConverter : JsonConverter<int>
{
    public override int Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        if (reader.TokenType != JsonTokenType.Number) throw new JsonException("Expected a number.");
        return reader.TryGetInt32(out var whole) ? whole : checked((int)Coding.RoundedLong(reader.GetDouble()));
    }

    public override void Write(Utf8JsonWriter writer, int value, JsonSerializerOptions options) => writer.WriteNumberValue(value);
}

static class Urls
{
    /// <summary>Come <c>URL(string:)</c> di Swift: nullo per un testo vuoto o che non è un indirizzo.</summary>
    public static Uri? Parse(string? text)
    {
        if (string.IsNullOrEmpty(text) || text.Any(char.IsWhiteSpace)) return null;
        return Uri.TryCreate(text, UriKind.RelativeOrAbsolute, out var url) ? url : null;
    }
}

/// <summary>
/// Un brano letto da una risposta senza farla cadere tutta: le istantanee le scrivono i client, e una scritta male
/// da un altro client (una copertina che non è un indirizzo, per esempio) non deve nascondere un elenco intero.
/// </summary>
static class TolerantTrack
{
    public static Track Read(JsonElement element)
    {
        if (TryStrict(element) is { } track) return track;
        if (element.ValueKind != JsonValueKind.Object) throw new JsonException("A track snapshot must be an object.");
        // Si tiene quello che si capisce: chiave, titolo, nomi degli artisti, album, durata.
        var artists = new List<ArtistRef>();
        if (element.TryGetProperty("artists", out var list) && list.ValueKind == JsonValueKind.Array)
            foreach (var artist in list.EnumerateArray())
                if (artist.ValueKind == JsonValueKind.Object && artist.TryGetProperty("name", out var name) && name.ValueKind == JsonValueKind.String)
                    artists.Add(new ArtistRef(name.GetString()!));
        AlbumRef? album = null;
        if (element.TryGetProperty("album", out var a) && a.ValueKind == JsonValueKind.Object && a.TryGetProperty("title", out var title) && title.ValueKind == JsonValueKind.String)
            album = new AlbumRef(title.GetString()!);
        int? duration = null;
        if (element.TryGetProperty("duration_ms", out var d) && d.ValueKind == JsonValueKind.Number)
            duration = (int)Coding.RoundedLong(d.GetDouble());
        return new Track
        {
            Key = Text(element, "key") ?? "",
            Title = Text(element, "title") ?? "",
            Artists = artists,
            Album = album,
            DurationMs = duration,
            Isrc = Text(element, "isrc"),
        };
    }

    static string? Text(JsonElement element, string name) =>
        element.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.String ? value.GetString() : null;

    /// <summary>Il brano letto per intero, se tutto ha la forma che Swift pretende; se no nullo.</summary>
    static Track? TryStrict(JsonElement element)
    {
        if (element.ValueKind != JsonValueKind.Object) return null;
        // Un indirizzo vuoto in Swift non è un URL: la lettura stretta fallisce.
        foreach (var field in new[] { "artwork", "preview" })
            if (element.TryGetProperty(field, out var url) && url.ValueKind == JsonValueKind.String && Urls.Parse(url.GetString()) is null) return null;
        try
        {
            var track = element.Deserialize<Track>(Json.Options);
            if (track is null || track.Key is null || track.Title is null) return null;
            if (track.Artists is not null && track.Artists.Any(artist => artist?.Name is null)) return null;
            if (track.Album is { Title: null }) return null;
            if (track.Artists is null || track.Refs is null)
                track = track with { Artists = track.Artists ?? [], Refs = track.Refs ?? new Dictionary<string, string>() };
            return track;
        }
        catch (Exception error) when (error is JsonException or FormatException or InvalidOperationException or NotSupportedException)
        {
            return null;
        }
    }
}

/// <summary>Il brano di un campo, letto con <see cref="TolerantTrack"/>.</summary>
sealed class TolerantTrackConverter : JsonConverter<Track>
{
    public override Track Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        using var document = JsonDocument.ParseValue(ref reader);
        return TolerantTrack.Read(document.RootElement);
    }

    public override void Write(Utf8JsonWriter writer, Track value, JsonSerializerOptions options) => JsonSerializer.Serialize(writer, value, options);
}

/// <summary>Un elenco di brani, ognuno letto con <see cref="TolerantTrack"/>.</summary>
sealed class TolerantTrackListConverter : JsonConverter<ValueList<Track>>
{
    public override ValueList<Track> Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        using var document = JsonDocument.ParseValue(ref reader);
        if (document.RootElement.ValueKind != JsonValueKind.Array) throw new JsonException("Expected a list of tracks.");
        return document.RootElement.EnumerateArray().Select(TolerantTrack.Read).ToValueList();
    }

    public override void Write(Utf8JsonWriter writer, ValueList<Track> value, JsonSerializerOptions options) =>
        JsonSerializer.Serialize(writer, value, options);
}
