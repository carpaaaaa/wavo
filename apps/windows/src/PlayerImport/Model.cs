// Traduzione di Packages/PlayerImport/Sources/PlayerImport/Model.swift. I tipi sono record immutabili: si cambiano con
// «with», così una copia non tocca mai l'originale (in Swift sono strutture, che si copiano da sole).
using System.Text.Json.Serialization;

namespace PlayerImport;

/// <summary>Un brano come lo racconta il servizio di partenza: quello che c'era scritto, senza aggiungere niente.</summary>
[JsonConverter(typeof(ImportedTrackConverter))]
public sealed record ImportedTrack
{
    public string Title { get; init; }
    /// <summary>Gli artisti in una riga, separati da virgola e spazio quando sono più di uno.</summary>
    public string Artist { get; init; }
    /// <summary>I nomi uno per uno, solo quando la sorgente li dà già separati: una virgola dentro un nome non si indovina.</summary>
    public IReadOnlyList<string>? ArtistNames { get; init; }
    public string? Album { get; init; }
    public int? DurationMs { get; init; }
    public string? Isrc { get; init; }
    public DateTimeOffset? AddedAt { get; init; }
    /// <summary>Il servizio a cui appartiene <see cref="SourceId"/>: vedi <see cref="ImportService"/>.</summary>
    public string? SourceService { get; init; }
    public string? SourceId { get; init; }
    public Uri? SourceUrl { get; init; }

    public ImportedTrack(string title, string artist, IReadOnlyList<string>? artistNames = null, string? album = null, int? durationMs = null,
        string? isrc = null, DateTimeOffset? addedAt = null, string? sourceService = null, string? sourceId = null, Uri? sourceUrl = null)
    {
        Title = title; Artist = artist; ArtistNames = artistNames; Album = album; DurationMs = durationMs; Isrc = isrc; AddedAt = addedAt;
        SourceService = sourceService; SourceId = sourceId; SourceUrl = sourceUrl;
    }

    /// <summary>Da una lista di nomi già separati: la riga si compone da sola.</summary>
    public ImportedTrack(string title, IEnumerable<string> artists, string? album = null, int? durationMs = null, string? isrc = null,
        DateTimeOffset? addedAt = null, string? sourceService = null, string? sourceId = null, Uri? sourceUrl = null)
    {
        var names = artists.Select(a => a.Trimmed()).Where(a => a.Length > 0).ToList();
        Title = title; Artist = string.Join(", ", names); ArtistNames = names.Count > 1 ? names : null; Album = album;
        DurationMs = durationMs; Isrc = isrc; AddedAt = addedAt; SourceService = sourceService; SourceId = sourceId; SourceUrl = sourceUrl;
    }

    /// <summary>Il primo artista, per le ricerche e per l'impronta.</summary>
    public string FirstArtist => ArtistNames is { Count: > 0 } names ? names[0] : ImportText.FirstArtist(Artist);

    public bool Equals(ImportedTrack? other) =>
        other is not null && Title == other.Title && Artist == other.Artist && SameList(ArtistNames, other.ArtistNames) && Album == other.Album &&
        DurationMs == other.DurationMs && Isrc == other.Isrc && AddedAt == other.AddedAt && SourceService == other.SourceService &&
        SourceId == other.SourceId && SourceUrl == other.SourceUrl;

    public override int GetHashCode() => HashCode.Combine(Title, Artist, Album, DurationMs, Isrc, SourceService, SourceId);

    internal static bool SameList<T>(IReadOnlyList<T>? a, IReadOnlyList<T>? b) =>
        ReferenceEquals(a, b) || (a is not null && b is not null && a.SequenceEqual(b));
}

/// <summary>Un album salvato in libreria.</summary>
/// <param name="ReleaseDate">La data di uscita come la scrive la sorgente: <c>2001-03-07</c> o solo l'anno.</param>
[JsonConverter(typeof(ImportedAlbumConverter))]
public sealed record ImportedAlbum(
    string Title,
    string Artist,
    int? TrackCount = null,
    string? ReleaseDate = null,
    string? Upc = null,
    DateTimeOffset? AddedAt = null,
    string? SourceService = null,
    string? SourceId = null,
    Uri? SourceUrl = null);

/// <summary>Un artista seguito.</summary>
[JsonConverter(typeof(ImportedArtistConverter))]
public sealed record ImportedArtist(
    string Name,
    DateTimeOffset? AddedAt = null,
    string? SourceService = null,
    string? SourceId = null,
    Uri? SourceUrl = null);

[JsonConverter(typeof(JsonStringEnumConverter<CollectionKind>))]
public enum CollectionKind
{
    [JsonStringEnumMemberName("playlist")] Playlist,
    [JsonStringEnumMemberName("liked")] Liked,
    [JsonStringEnumMemberName("albums")] Albums,
    [JsonStringEnumMemberName("artists")] Artists,
}

/// <summary>Quanto ci si può fidare che la raccolta sia intera.</summary>
[JsonConverter(typeof(JsonStringEnumConverter<ImportCompleteness>))]
public enum ImportCompleteness
{
    /// <summary>Tutto quello che la sorgente aveva.</summary>
    [JsonStringEnumMemberName("complete")] Complete,
    /// <summary>Si sa che manca qualcosa (la pagina pubblica mostra solo l'inizio, per esempio).</summary>
    [JsonStringEnumMemberName("partial")] Partial,
    /// <summary>Letta da una pagina fatta per le persone: va riguardata.</summary>
    [JsonStringEnumMemberName("best_effort")] BestEffort,
}

/// <summary>I nomi grezzi dei valori, gli stessi del Swift e dei file.</summary>
public static class RawValues
{
    public static string RawValue(this CollectionKind kind) => kind switch
    {
        CollectionKind.Liked => "liked",
        CollectionKind.Albums => "albums",
        CollectionKind.Artists => "artists",
        _ => "playlist",
    };

    public static CollectionKind? ParseCollectionKind(string? raw) => raw switch
    {
        "playlist" => CollectionKind.Playlist,
        "liked" => CollectionKind.Liked,
        "albums" => CollectionKind.Albums,
        "artists" => CollectionKind.Artists,
        _ => null,
    };

    public static string RawValue(this ImportCompleteness completeness) => completeness switch
    {
        ImportCompleteness.Partial => "partial",
        ImportCompleteness.BestEffort => "best_effort",
        _ => "complete",
    };

    public static ImportCompleteness? ParseCompleteness(string? raw) => raw switch
    {
        "complete" => ImportCompleteness.Complete,
        "partial" => ImportCompleteness.Partial,
        "best_effort" => ImportCompleteness.BestEffort,
        _ => null,
    };
}

/// <summary>Una playlist, i brani preferiti, gli album salvati o gli artisti seguiti.</summary>
[JsonConverter(typeof(ImportedCollectionConverter))]
public sealed record ImportedCollection
{
    public string Name { get; init; }
    public CollectionKind Kind { get; init; }
    public string? Description { get; init; }
    /// <summary>I brani, nell'ordine della sorgente. Per un album letto da un link sono i suoi brani.</summary>
    public IReadOnlyList<ImportedTrack> Items { get; init; }
    /// <summary>Le voci di una raccolta di album.</summary>
    public IReadOnlyList<ImportedAlbum> Albums { get; init; }
    /// <summary>Le voci di una raccolta di artisti.</summary>
    public IReadOnlyList<ImportedArtist> Artists { get; init; }
    /// <summary>Da dove arriva: vedi <see cref="ImportOrigin"/>.</summary>
    public string Origin { get; init; }
    public ImportCompleteness Completeness { get; init; }
    /// <summary>Quante voci la sorgente dice di avere, quando lo dice.</summary>
    public int? DeclaredCount { get; init; }
    public Uri? SourceUrl { get; init; }
    /// <summary>La copertina, quando la sorgente la dà (le API sì, i file esportati quasi mai). Solo indirizzi https.</summary>
    public Uri? ArtworkUrl { get; init; }

    public ImportedCollection(string name, CollectionKind kind, string origin, string? description = null, IReadOnlyList<ImportedTrack>? items = null,
        IReadOnlyList<ImportedAlbum>? albums = null, IReadOnlyList<ImportedArtist>? artists = null,
        ImportCompleteness completeness = ImportCompleteness.Complete, int? declaredCount = null, Uri? sourceUrl = null, Uri? artworkUrl = null)
    {
        Name = name; Kind = kind; Origin = origin; Description = description; Items = items ?? []; Albums = albums ?? []; Artists = artists ?? [];
        Completeness = completeness; DeclaredCount = declaredCount; SourceUrl = sourceUrl; ArtworkUrl = artworkUrl;
    }

    /// <summary>Quante voci del suo genere contiene.</summary>
    public int Count => Kind switch
    {
        CollectionKind.Albums => Albums.Count,
        CollectionKind.Artists => Artists.Count,
        _ => Items.Count,
    };

    public bool Equals(ImportedCollection? other) =>
        other is not null && Name == other.Name && Kind == other.Kind && Description == other.Description && Items.SequenceEqual(other.Items) &&
        Albums.SequenceEqual(other.Albums) && Artists.SequenceEqual(other.Artists) && Origin == other.Origin &&
        Completeness == other.Completeness && DeclaredCount == other.DeclaredCount && SourceUrl == other.SourceUrl && ArtworkUrl == other.ArtworkUrl;

    public override int GetHashCode() => HashCode.Combine(Name, Kind, Origin, Items.Count, Albums.Count, Artists.Count);
}

/// <summary>Le copertine: si tengono solo gli indirizzi https, gli altri non si mostrano.</summary>
public static class ImportArtwork
{
    public static Uri? Checked(Uri? url) =>
        url is { IsAbsoluteUri: true } && url.Scheme.Equals("https", StringComparison.OrdinalIgnoreCase) && url.Host.Length > 0 ? url : null;

    internal static Uri? Checked(string? text) => Checked(Urls.Parse(text));
}

/// <summary>
/// Il risultato di una lettura: le raccolte e quello che non è andato liscio, detto in chiaro. Le due liste si
/// possono allungare (<see cref="Append"/>); per una copia indipendente c'è <see cref="Copy"/>.
/// </summary>
[JsonConverter(typeof(ImportBundleConverter))]
public sealed partial record ImportBundle
{
    public List<ImportedCollection> Collections { get; init; }
    public List<string> Warnings { get; init; }

    public ImportBundle(IEnumerable<ImportedCollection>? collections = null, IEnumerable<string>? warnings = null)
    {
        Collections = collections?.ToList() ?? [];
        Warnings = warnings?.ToList() ?? [];
    }

    public bool IsEmpty => Collections.Count == 0;
    public int TrackCount => Collections.Sum(c => c.Items.Count);

    public void Append(ImportBundle other)
    {
        Collections.AddRange(other.Collections);
        Warnings.AddRange(other.Warnings);
    }

    /// <summary>Una copia con liste sue: cambiarla non tocca questa.</summary>
    public ImportBundle Copy() => new(Collections, Warnings);

    public bool Equals(ImportBundle? other) =>
        other is not null && Collections.SequenceEqual(other.Collections) && Warnings.SequenceEqual(other.Warnings);

    public override int GetHashCode() => HashCode.Combine(Collections.Count, Warnings.Count);
}

/// <summary>I nomi dei servizi negli identificativi di sorgente. Sono gli stessi dei <c>refs</c> di un brano del catalogo.</summary>
public static class ImportService
{
    public const string Spotify = "spotify";
    public const string Deezer = "deezer";
    /// <summary>Gli identificativi dei brani di Apple Music sono quelli del catalogo iTunes.</summary>
    public const string Itunes = "itunes";
    public const string YouTube = "youtube";
}

/// <summary>Le provenienze di una raccolta: servizio, punto, strada.</summary>
public static class ImportOrigin
{
    public const string SpotifyExport = "spotify.export";
    public const string SpotifyApi = "spotify.api";
    public const string SpotifyPage = "spotify.page";
    public const string DeezerApi = "deezer.api";
    public const string ApplePage = "apple.page";
    public const string AppleLibrary = "apple.library";
    public const string YouTubeTakeout = "youtube.takeout";
    public const string YouTubeApi = "youtube.api";
    /// <summary>La libreria di YouTube Music letta dalla pagina del sito, con l'accesso del lettore.</summary>
    public const string YouTubeWeb = "youtube.web";
    /// <summary>La libreria di Apple Music sul Mac, col permesso di sistema (su Windows non c'è, ma il nome resta per i file).</summary>
    public const string AppleMusicLibrary = "apple.musickit";
    public const string Table = "file.csv";
    public const string M3u = "file.m3u";
    public const string Text = "file.text";
    public const string Json = "file.json";
}
