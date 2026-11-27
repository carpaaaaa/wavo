// La parte JSON di Packages/PlayerImport/Sources/PlayerImport/Model.swift: gli stessi nomi dei campi e le stesse
// tolleranze del Swift (un campo di un altro tipo diventa vuoto, invece di far cadere tutto).
using System.Text.Json;
using System.Text.Json.Serialization;

namespace PlayerImport;

/// <summary>Da e verso l'albero JSON, con le regole del Swift. Le date si scrivono sempre come testo ISO 8601.</summary>
internal static class ModelJson
{
    // MARK: Leggere come JSONDecoder

    static JsonException Shape(string what) => new($"The data is not in the expected shape ({what}).");

    static bool Missing(Dictionary<string, object?> dict, string key) => !dict.TryGetValue(key, out var value) || value is JsonNull;

    /// <summary>Un testo obbligatorio (<c>decode(String.self)</c>).</summary>
    public static string RequiredString(Dictionary<string, object?> dict, string key) =>
        dict.Get(key) as string ?? throw Shape(key);

    /// <summary>Un testo facoltativo, che però se c'è dev'essere un testo (<c>decodeIfPresent</c> senza <c>try?</c>).</summary>
    public static string? StrictOptionalString(Dictionary<string, object?> dict, string key) =>
        Missing(dict, key) ? null : dict.Get(key) as string ?? throw Shape(key);

    /// <summary>Un testo, o niente se manca o è d'altro tipo (<c>try? decodeIfPresent</c>).</summary>
    public static string? TryString(Dictionary<string, object?> dict, string key) => dict.Get(key) as string;

    /// <summary>Un intero esatto, come lo vuole <c>JSONDecoder</c>: un decimale non intero non vale.</summary>
    public static int? TryInt(object? value) => value switch
    {
        long l when l is >= int.MinValue and <= int.MaxValue => (int)l,
        double d when double.IsFinite(d) && d == Math.Floor(d) && d is >= int.MinValue and <= int.MaxValue => (int)d,
        _ => null,
    };

    public static int RequiredInt(Dictionary<string, object?> dict, string key) => TryInt(dict.Get(key)) ?? throw Shape(key);

    public static Uri? TryUrl(Dictionary<string, object?> dict, string key) => Urls.Parse(dict.Get(key) as string);

    public static List<string>? TryStrings(object? value) =>
        value is List<object?> list && list.All(v => v is string) ? list.Cast<string>().ToList() : null;

    static DateTimeOffset? ImportDate(Dictionary<string, object?> dict, string key)
    {
        var value = dict.Get(key);
        if (value is string text) return ImportDates.Parse(text);
        if (JsonTree.Double(value) is double seconds) return ImportDates.FromUnix(seconds);
        return null;
    }

    /// <summary>Una lista di elementi tutti leggibili, o un errore (<c>decodeIfPresent([T].self)</c>).</summary>
    static List<T> StrictList<T>(Dictionary<string, object?> dict, string key, Func<object?, T> element)
    {
        if (Missing(dict, key)) return [];
        if (dict.Get(key) is not List<object?> list) throw Shape(key);
        return list.Select(element).ToList();
    }

    static Dictionary<string, object?> Object(object? value, string what) => value as Dictionary<string, object?> ?? throw Shape(what);

    // MARK: Brani, album, artisti

    public static ImportedTrack Track(object? value)
    {
        var c = Object(value, "track");
        var title = RequiredString(c, "title");
        var names = TryStrings(c.Get("artists"));
        var artist = TryString(c, "artist") ?? (names is null ? null : string.Join(", ", names)) ?? "";
        return new ImportedTrack(title, artist, names, TryString(c, "album"), TryInt(c.Get("duration_ms")), TryString(c, "isrc"),
            ImportDate(c, "added_at"), TryString(c, "source_service"), TryString(c, "source_id"), TryUrl(c, "source_url"));
    }

    public static JsonFields Fields(ImportedTrack track)
    {
        var f = new JsonFields { { "title", track.Title }, { "artist", track.Artist } };
        f.AddIfPresent("artists", track.ArtistNames?.ToList());
        f.AddIfPresent("album", track.Album);
        f.AddIfPresent("duration_ms", track.DurationMs);
        f.AddIfPresent("isrc", track.Isrc);
        f.AddIfPresent("added_at", track.AddedAt is { } date ? ImportDates.Format(date) : null);
        f.AddIfPresent("source_service", track.SourceService);
        f.AddIfPresent("source_id", track.SourceId);
        f.AddIfPresent("source_url", track.SourceUrl?.OriginalString);
        return f;
    }

    public static ImportedAlbum Album(object? value)
    {
        var c = Object(value, "album");
        return new ImportedAlbum(RequiredString(c, "title"), TryString(c, "artist") ?? "", TryInt(c.Get("track_count")), TryString(c, "release_date"),
            TryString(c, "upc"), ImportDate(c, "added_at"), TryString(c, "source_service"), TryString(c, "source_id"), TryUrl(c, "source_url"));
    }

    public static JsonFields Fields(ImportedAlbum album)
    {
        var f = new JsonFields { { "title", album.Title }, { "artist", album.Artist } };
        f.AddIfPresent("track_count", album.TrackCount);
        f.AddIfPresent("release_date", album.ReleaseDate);
        f.AddIfPresent("upc", album.Upc);
        f.AddIfPresent("added_at", album.AddedAt is { } date ? ImportDates.Format(date) : null);
        f.AddIfPresent("source_service", album.SourceService);
        f.AddIfPresent("source_id", album.SourceId);
        f.AddIfPresent("source_url", album.SourceUrl?.OriginalString);
        return f;
    }

    public static ImportedArtist Artist(object? value)
    {
        var c = Object(value, "artist");
        return new ImportedArtist(RequiredString(c, "name"), ImportDate(c, "added_at"), TryString(c, "source_service"), TryString(c, "source_id"),
            TryUrl(c, "source_url"));
    }

    public static JsonFields Fields(ImportedArtist artist)
    {
        var f = new JsonFields { { "name", artist.Name } };
        f.AddIfPresent("added_at", artist.AddedAt is { } date ? ImportDates.Format(date) : null);
        f.AddIfPresent("source_service", artist.SourceService);
        f.AddIfPresent("source_id", artist.SourceId);
        f.AddIfPresent("source_url", artist.SourceUrl?.OriginalString);
        return f;
    }

    // MARK: Raccolte e pacchi

    public static ImportedCollection Collection(object? value)
    {
        var c = Object(value, "collection");
        return new ImportedCollection(
            name: RequiredString(c, "name"),
            kind: RawValues.ParseCollectionKind(TryString(c, "kind")) ?? CollectionKind.Playlist,
            origin: TryString(c, "origin") ?? ImportOrigin.Json,
            description: TryString(c, "description"),
            items: StrictList(c, "items", Track),
            albums: StrictList(c, "albums", Album),
            artists: StrictList(c, "artists", Artist),
            completeness: RawValues.ParseCompleteness(TryString(c, "completeness")) ?? ImportCompleteness.Complete,
            declaredCount: TryInt(c.Get("declared_count")),
            sourceUrl: TryUrl(c, "source_url"),
            artworkUrl: ImportArtwork.Checked(TryUrl(c, "artwork_url")));
    }

    public static JsonFields Fields(ImportedCollection collection)
    {
        var f = new JsonFields { { "name", collection.Name }, { "kind", collection.Kind.RawValue() } };
        f.AddIfPresent("description", collection.Description);
        f.Add("origin", collection.Origin);
        if (collection.Completeness != ImportCompleteness.Complete) f.Add("completeness", collection.Completeness.RawValue());
        f.AddIfPresent("declared_count", collection.DeclaredCount);
        f.AddIfPresent("source_url", collection.SourceUrl?.OriginalString);
        f.AddIfPresent("artwork_url", collection.ArtworkUrl?.OriginalString);
        if (collection.Items.Count > 0) f.Add("items", collection.Items.Select(Fields).ToList());
        if (collection.Albums.Count > 0) f.Add("albums", collection.Albums.Select(Fields).ToList());
        if (collection.Artists.Count > 0) f.Add("artists", collection.Artists.Select(Fields).ToList());
        return f;
    }

    public static ImportBundle Bundle(object? value)
    {
        var c = Object(value, "bundle");
        return new ImportBundle(StrictList(c, "collections", Collection), TryStrings(c.Get("warnings")) ?? []);
    }

    public static JsonFields Fields(ImportBundle bundle) => new()
    {
        { "collections", bundle.Collections.Select(Fields).ToList() },
        { "warnings", bundle.Warnings.ToList() },
    };

    /// <summary>Legge un valore con System.Text.Json passando dall'albero.</summary>
    public static T Read<T>(ref Utf8JsonReader reader, Func<object?, T> decode)
    {
        using var document = JsonDocument.ParseValue(ref reader);
        return decode(JsonTree.FromElement(document.RootElement));
    }
}

internal sealed class ImportedTrackConverter : JsonConverter<ImportedTrack>
{
    public override ImportedTrack Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options) => ModelJson.Read(ref reader, ModelJson.Track);
    public override void Write(Utf8JsonWriter writer, ImportedTrack value, JsonSerializerOptions options) => JsonTree.Write(writer, ModelJson.Fields(value));
}

internal sealed class ImportedAlbumConverter : JsonConverter<ImportedAlbum>
{
    public override ImportedAlbum Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options) => ModelJson.Read(ref reader, ModelJson.Album);
    public override void Write(Utf8JsonWriter writer, ImportedAlbum value, JsonSerializerOptions options) => JsonTree.Write(writer, ModelJson.Fields(value));
}

internal sealed class ImportedArtistConverter : JsonConverter<ImportedArtist>
{
    public override ImportedArtist Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options) => ModelJson.Read(ref reader, ModelJson.Artist);
    public override void Write(Utf8JsonWriter writer, ImportedArtist value, JsonSerializerOptions options) => JsonTree.Write(writer, ModelJson.Fields(value));
}

internal sealed class ImportedCollectionConverter : JsonConverter<ImportedCollection>
{
    public override ImportedCollection Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options) => ModelJson.Read(ref reader, ModelJson.Collection);
    public override void Write(Utf8JsonWriter writer, ImportedCollection value, JsonSerializerOptions options) => JsonTree.Write(writer, ModelJson.Fields(value));
}

internal sealed class ImportBundleConverter : JsonConverter<ImportBundle>
{
    public override ImportBundle Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options) => ModelJson.Read(ref reader, ModelJson.Bundle);
    public override void Write(Utf8JsonWriter writer, ImportBundle value, JsonSerializerOptions options) => JsonTree.Write(writer, ModelJson.Fields(value));
}
