// Traduzione di Packages/PlayerImport/Sources/PlayerImport/Files/TableReader.swift.
namespace PlayerImport;

/// <summary>
/// Quali colonne di un file dicono cosa. Le intestazioni cambiano da uno strumento di esportazione all'altro: si
/// confrontano senza maiuscole, spazi né punteggiatura.
/// </summary>
internal sealed class TableColumns
{
    /// <summary>Nomi che da soli bastano a dire «questa è un'intestazione».</summary>
    public static readonly HashSet<string> StrictTitleKeys = ["title", "trackname", "tracktitle", "songtitle", "songname", "song", "track"];

    public int? Title;
    /// <summary>Vero quando la colonna del titolo ha un nome che non lascia dubbi.</summary>
    public bool TitleIsStrict;
    public List<int> Artists = [];
    public int? AlbumArtist;
    public int? Album;
    public int? Duration;
    public ImportText.DurationUnit DurationUnit = ImportText.DurationUnit.Auto;
    public int? Isrc;
    public int? Added;
    public int? Source;
    public string? SourceHint;
    public int? Playlist;
    public int? Type;

    public TableColumns(IReadOnlyList<string> header)
    {
        var keys = header.Select(ImportText.ColumnKey).ToList();
        int? First(params string[] names)
        {
            foreach (var name in names)
            {
                var index = keys.IndexOf(name);
                if (index >= 0) return index;
            }
            return null;
        }

        Title = First("trackname", "tracktitle", "songtitle", "songname", "title", "song", "track", "name");
        TitleIsStrict = Title is int t && StrictTitleKeys.Contains(keys[t]);
        Album = First("albumname", "albumtitle", "album", "release");
        AlbumArtist = First("albumartistnames", "albumartistname", "albumartist");
        Isrc = First("isrc", "trackisrc", "isrccode");
        Added = First("addedat", "dateadded", "addeddate", "timeadded", "added");
        Playlist = First("playlistname", "playlisttitle", "playlist");
        Type = First("type");

        // «Artist Name 1», «Artist Name 2»…: una colonna per nome, nell'ordine dei numeri
        var numbered = new List<(long Number, int Index)>();
        for (var index = 0; index < keys.Count; index++)
        {
            foreach (var prefix in new[] { "artistname", "artist" })
            {
                if (!keys[index].StartsWith(prefix, StringComparison.Ordinal)) continue;
                if (Numbers.ParseLong(keys[index][prefix.Length..]) is long number) { numbered.Add((number, index)); break; }
            }
        }
        if (numbered.Count > 0)
            Artists = numbered.OrderBy(n => n.Number).Select(n => n.Index).ToList();
        else if (First("artistnames", "artistname", "trackartist", "trackartists", "artist", "artists", "creator") is int single)
            Artists = [single];

        if (First("durationms", "trackdurationms", "lengthms", "milliseconds") is int ms)
        {
            Duration = ms; DurationUnit = ImportText.DurationUnit.Milliseconds;
        }
        else if (First("durationseconds", "durationsec", "durationinseconds", "lengthseconds", "seconds") is int seconds)
        {
            Duration = seconds; DurationUnit = ImportText.DurationUnit.Seconds;
        }
        else if (First("duration", "trackduration", "length", "time", "totaltime") is int any)
        {
            Duration = any; DurationUnit = ImportText.DurationUnit.Auto;
        }

        if (First("trackuri", "spotifyuri", "uri", "trackurl", "songurl", "url", "link", "spotifyid", "spotifytrackid", "deezerid",
                "applemusicid", "itunesid", "youtubeid", "youtubemusicid", "videoid", "trackid") is int source)
        {
            Source = source;
            SourceHint = SourceRef.Hint(keys[source]);
        }
    }

    /// <summary>Una colonna «Name» da sola può essere qualunque cosa: vale come titolo solo se accanto c'è l'artista.</summary>
    public bool LooksLikeTracks => Title is not null && (TitleIsStrict || Artists.Count > 0);
}

/// <summary>
/// CSV e simili, come escono dagli strumenti che esportano playlist. Una colonna col nome della playlist divide il file
/// in più raccolte; una colonna «Type» distingue preferiti, album e artisti.
/// </summary>
internal static class TableReader
{
    sealed class Group(string name, CollectionKind kind)
    {
        public string Name { get; } = name;
        public CollectionKind Kind { get; } = kind;
        public List<ImportedTrack> Items { get; } = [];
        public List<ImportedAlbum> Albums { get; } = [];
        public List<ImportedArtist> Artists { get; } = [];
    }

    public static ImportBundle Read(string text, string fileName)
    {
        var rows = DelimitedText.Records(text);
        if (rows.Count == 0) return new ImportBundle(warnings: [$"{fileName}: the file is empty."]);
        var header = rows[0];
        var columns = new TableColumns(header);
        if (!columns.LooksLikeTracks)
            return new ImportBundle(warnings: [$"{fileName}: no title column was found (columns: {string.Join(", ", header)})."]);

        var order = new List<string>();
        var groups = new Dictionary<string, Group>(StringComparer.Ordinal);
        int skipped = 0, notMusic = 0;
        var fallbackName = ImportText.Stem(fileName);

        foreach (var row in rows.Skip(1))
        {
            string Cell(int? index) => index is int i && i < row.Count ? row[i].Trimmed() : "";
            var typeText = Cell(columns.Type).ToLowerInvariant();
            if (typeText.Contains("episode", StringComparison.Ordinal) || typeText.Contains("podcast", StringComparison.Ordinal)) { notMusic++; continue; }
            var kind = Kind(typeText);
            var playlistName = Cell(columns.Playlist);

            var names = columns.Artists.Count > 1
                ? columns.Artists.Select(i => Cell(i)).Where(n => n.Length > 0).ToList()
                : ImportText.ArtistNames(Cell(columns.Artists.Count > 0 ? columns.Artists[0] : null));
            if (names.Count == 0) names = ImportText.ArtistNames(Cell(columns.AlbumArtist));
            var artistLine = string.Join(", ", names);

            var name = kind switch
            {
                CollectionKind.Playlist => playlistName.Length == 0 ? fallbackName : playlistName,
                CollectionKind.Liked => playlistName.Length == 0 ? "Liked Songs" : playlistName,
                CollectionKind.Albums => "Saved Albums",
                _ => "Followed Artists",
            };
            var key = $"{kind.RawValue()}|{name}";
            if (!groups.TryGetValue(key, out var group))
            {
                group = new Group(name, kind);
                groups[key] = group;
                order.Add(key);
            }

            switch (kind)
            {
                case CollectionKind.Albums:
                {
                    var title = Cell(columns.Album).NilIfEmpty() ?? Cell(columns.Title);
                    if (title.Length == 0) { skipped++; continue; }
                    group.Albums.Add(new ImportedAlbum(title, artistLine));
                    break;
                }
                case CollectionKind.Artists:
                {
                    var artist = artistLine.NilIfEmpty() ?? Cell(columns.Title);
                    if (artist.Length == 0) { skipped++; continue; }
                    group.Artists.Add(new ImportedArtist(artist));
                    break;
                }
                default:
                {
                    var title = Cell(columns.Title);
                    if (title.Length == 0) { skipped++; continue; }
                    var track = names.Count > 1 ? new ImportedTrack(title, artists: names) : new ImportedTrack(title, artistLine);
                    track = track with
                    {
                        Album = Cell(columns.Album).NilIfEmpty(),
                        DurationMs = ImportText.DurationMs(Cell(columns.Duration), columns.DurationUnit),
                        Isrc = ImportText.Isrc(Cell(columns.Isrc)),
                        AddedAt = ImportDates.Parse(Cell(columns.Added)),
                    };
                    if (SourceRef.Track(Cell(columns.Source), columns.SourceHint) is { } source)
                        track = track with { SourceService = source.Service, SourceId = source.Id, SourceUrl = source.Url };
                    group.Items.Add(track);
                    break;
                }
            }
        }

        var bundle = new ImportBundle();
        foreach (var key in order)
        {
            var group = groups[key];
            if (group.Items.Count == 0 && group.Albums.Count == 0 && group.Artists.Count == 0) continue;
            bundle.Collections.Add(new ImportedCollection(group.Name, group.Kind, ImportOrigin.Table, items: group.Items, albums: group.Albums,
                artists: group.Artists));
        }
        if (skipped > 0) bundle.Warnings.Add($"{fileName}: {skipped} rows without a title were skipped.");
        if (notMusic > 0) bundle.Warnings.Add($"{fileName}: {notMusic} podcast episodes were skipped.");
        if (bundle.Collections.Count == 0 && bundle.Warnings.Count == 0) bundle.Warnings.Add($"{fileName}: the file has a header but no rows.");
        return bundle;
    }

    public static CollectionKind Kind(string type)
    {
        if (type.Contains("album", StringComparison.Ordinal)) return CollectionKind.Albums;
        if (type.Contains("artist", StringComparison.Ordinal)) return CollectionKind.Artists;
        if (type.Contains("favo", StringComparison.Ordinal) || type.Contains("like", StringComparison.Ordinal)
            || type.Contains("loved", StringComparison.Ordinal) || type.Contains("saved", StringComparison.Ordinal)) return CollectionKind.Liked;
        return CollectionKind.Playlist;
    }
}
