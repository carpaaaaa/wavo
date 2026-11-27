// Traduzione di Packages/PlayerImport/Sources/PlayerImport/Files/AppleLibraryReader.swift, SpotifyExportReader.swift e
// TakeoutReader.swift.
using System.Text;

namespace PlayerImport;

/// <summary>
/// La libreria di Apple Music o iTunes come esce da «Esporta libreria»: una property list con tutti i brani e, a parte,
/// le playlist che li citano per numero.
/// </summary>
internal static class AppleLibraryReader
{
    /// <summary>Le playlist intelligenti che l'app crea da sola: non le ha fatte la persona.</summary>
    static readonly HashSet<string> BuiltInSmartNames =
    [
        "recently added", "recently played", "top 25 most played", "my top rated", "90's music", "90\u2019s music",
        "classical music", "music videos", "aggiunti di recente", "ascoltati di recente", "i 25 più ascoltati",
        "i miei preferiti", "musica anni '90", "musica anni \u201990", "musica classica", "video musicali",
    ];

    /// <summary>Le chiavi che segnano una voce come qualcosa che non è una canzone.</summary>
    static readonly string[] NotMusicFlags = ["Podcast", "Movie", "TV Show", "Has Video", "Music Video", "Audiobook", "iTunesU", "Home Video", "Voice Memo"];
    static readonly string[] NotMusicPlaylistFlags = ["Movies", "TV Shows", "Podcasts", "Audiobooks", "iTunesU", "Books", "Voice Memos"];
    static readonly string[] NotMusicKinds = ["video", "movie", "book", "audible", "podcast", "ringtone", "pdf", "stream"];

    public static bool LooksLikeLibrary(byte[] data)
    {
        var head = Encoding.UTF8.GetString(data, 0, Math.Min(4096, data.Length));
        return head.Contains("<plist", StringComparison.Ordinal) && (head.Contains("<key>Tracks</key>", StringComparison.Ordinal)
            || head.Contains("Library Persistent ID", StringComparison.Ordinal) || head.Contains("<key>Playlists</key>", StringComparison.Ordinal)
            || head.Contains("Major Version", StringComparison.Ordinal));
    }

    public static ImportBundle Read(byte[] data, string fileName)
    {
        if (JsonTree.Dict(PlistXmlReader.Parse(data)) is not { } root)
            return new ImportBundle(warnings: [$"{fileName}: the library file could not be read."]);
        if (JsonTree.Dict(root.Get("Tracks")) is not { } rawTracks)
            return new ImportBundle(warnings: [$"{fileName}: this property list is not a music library."]);

        // i brani per numero; quello che non è musica resta fuori e si conta
        var tracks = new Dictionary<long, ImportedTrack>();
        var loved = new HashSet<long>();
        var notMusic = new HashSet<long>();
        foreach (var (key, value) in rawTracks)
        {
            if (JsonTree.Dict(value) is not { } entry || (JsonTree.Long(entry.Get("Track ID")) ?? Numbers.ParseLong(key)) is not long id) continue;
            if (!IsMusic(entry) || JsonTree.Text(entry.Get("Name")) is not { } title) { notMusic.Add(id); continue; }
            tracks[id] = new ImportedTrack(title, JsonTree.Text(entry.Get("Artist")) ?? JsonTree.Text(entry.Get("Album Artist")) ?? "",
                album: JsonTree.Text(entry.Get("Album")), durationMs: ImportText.PlausibleMs(JsonTree.Long(entry.Get("Total Time"))),
                addedAt: entry.Get("Date Added") as DateTimeOffset?);
            if (JsonTree.Bool(entry.Get("Loved")) == true || JsonTree.Bool(entry.Get("Favorited")) == true) loved.Add(id);
        }
        var ordered = tracks.Keys.Order().ToList();

        var bundle = new ImportBundle();
        var favourites = ordered.Where(loved.Contains).Select(id => tracks[id]).ToList();
        if (favourites.Count > 0)
            bundle.Collections.Add(new ImportedCollection("Favorite Songs", CollectionKind.Liked, ImportOrigin.AppleLibrary, items: favourites));

        foreach (var playlist in JsonTree.Dicts(root.Get("Playlists")))
        {
            if (JsonTree.Text(playlist.Get("Name")) is not { } name || IsSystemPlaylist(playlist, name)) continue;
            var ids = JsonTree.Dicts(playlist.Get("Playlist Items")).Select(i => JsonTree.Long(i.Get("Track ID"))).OfType<long>().ToList();
            var items = ids.Where(tracks.ContainsKey).Select(id => tracks[id]).ToList();
            // una playlist di soli podcast o video non è da portare
            if (items.Count == 0 && ids.Count > 0) continue;
            var dropped = ids.Count - items.Count;
            bundle.Collections.Add(new ImportedCollection(name, CollectionKind.Playlist, ImportOrigin.AppleLibrary,
                description: JsonTree.Text(playlist.Get("Description")), items: items));
            if (dropped > 0) bundle.Warnings.Add($"{name}: {dropped} items that are not songs were skipped.");
        }

        if (ordered.Count > 0)
            bundle.Collections.Add(new ImportedCollection("Library", CollectionKind.Playlist, ImportOrigin.AppleLibrary,
                description: "Every song in the exported library.", items: ordered.Select(id => tracks[id]).ToList()));
        if (notMusic.Count > 0)
            bundle.Warnings.Add($"{fileName}: {notMusic.Count} items that are not songs (podcasts, videos, audiobooks) were left out.");
        if (bundle.Collections.Count == 0) bundle.Warnings.Add($"{fileName}: the library has no songs.");
        return bundle;
    }

    static bool IsMusic(Dictionary<string, object?> entry)
    {
        if (NotMusicFlags.Any(flag => JsonTree.Bool(entry.Get(flag)) == true)) return false;
        var kind = (JsonTree.Text(entry.Get("Kind")) ?? "").ToLowerInvariant();
        if (NotMusicKinds.Any(k => kind.Contains(k, StringComparison.Ordinal))) return false;
        if (kind.EndsWith(" app", StringComparison.Ordinal)) return false;
        var genre = (JsonTree.Text(entry.Get("Genre")) ?? "").ToLowerInvariant();
        return genre != "podcast" && genre != "voice memo";
    }

    /// <summary>La libreria intera, le viste di sistema, le cartelle e le playlist intelligenti di serie.</summary>
    static bool IsSystemPlaylist(Dictionary<string, object?> playlist, string name)
    {
        if (JsonTree.Bool(playlist.Get("Master")) == true || playlist.Has("Distinguished Kind")) return true;
        // una cartella ripete i brani delle playlist che contiene
        if (JsonTree.Bool(playlist.Get("Folder")) == true) return true;
        if (NotMusicPlaylistFlags.Any(flag => JsonTree.Bool(playlist.Get(flag)) == true)) return true;
        if (JsonTree.Bool(playlist.Get("Music")) == true || JsonTree.Bool(playlist.Get("Purchased Music")) == true
            || JsonTree.Bool(playlist.Get("Party Shuffle")) == true) return true;
        if (playlist.Has("Smart Info") && BuiltInSmartNames.Contains(name.ToLowerInvariant())) return true;
        return false;
    }
}

/// <summary>L'archivio dei dati dell'account che Spotify consegna a chi lo chiede: i file JSON, già estratti.</summary>
internal static class SpotifyExportReader
{
    /// <summary><c>YourLibrary.json</c>: brani salvati, album salvati, artisti seguiti.</summary>
    public static ImportBundle ReadLibrary(byte[] data, string fileName)
    {
        if (JsonTree.Dict(JsonTree.Parse(data)) is not { } root) return new ImportBundle(warnings: [$"{fileName}: the file could not be read."]);
        var bundle = new ImportBundle();
        var skipped = 0;

        var tracks = new List<ImportedTrack>();
        foreach (var entry in JsonTree.Dicts(root.Get("tracks")))
        {
            if (JsonTree.Text(entry.Get("track")) is not { } title) { skipped++; continue; }
            var source = JsonTree.Text(entry.Get("uri")) is { } uri ? SourceRef.Track(uri) : null;
            tracks.Add(new ImportedTrack(title, JsonTree.Text(entry.Get("artist")) ?? "", album: JsonTree.Text(entry.Get("album")),
                sourceService: source?.Service, sourceId: source?.Id, sourceUrl: source?.Url));
        }
        if (tracks.Count > 0) bundle.Collections.Add(new ImportedCollection("Liked Songs", CollectionKind.Liked, ImportOrigin.SpotifyExport, items: tracks));

        var albums = new List<ImportedAlbum>();
        foreach (var entry in JsonTree.Dicts(root.Get("albums")))
        {
            if (JsonTree.Text(entry.Get("album")) is not { } title) { skipped++; continue; }
            var id = JsonTree.Text(entry.Get("uri")) is { } uri ? BareId(uri, "album") : null;
            albums.Add(new ImportedAlbum(title, JsonTree.Text(entry.Get("artist")) ?? "", SourceService: id is null ? null : ImportService.Spotify,
                SourceId: id, SourceUrl: id is null ? null : Urls.Parse($"https://open.spotify.com/album/{id}")));
        }
        if (albums.Count > 0) bundle.Collections.Add(new ImportedCollection("Saved Albums", CollectionKind.Albums, ImportOrigin.SpotifyExport, albums: albums));

        var artists = new List<ImportedArtist>();
        foreach (var entry in JsonTree.Dicts(root.Get("artists")))
        {
            if (JsonTree.Text(entry.Get("name")) is not { } name) { skipped++; continue; }
            var id = JsonTree.Text(entry.Get("uri")) is { } uri ? BareId(uri, "artist") : null;
            artists.Add(new ImportedArtist(name, SourceService: id is null ? null : ImportService.Spotify, SourceId: id,
                SourceUrl: id is null ? null : Urls.Parse($"https://open.spotify.com/artist/{id}")));
        }
        if (artists.Count > 0)
            bundle.Collections.Add(new ImportedCollection("Followed Artists", CollectionKind.Artists, ImportOrigin.SpotifyExport, artists: artists));

        if (skipped > 0) bundle.Warnings.Add($"{fileName}: {skipped} entries without a name were skipped.");
        return bundle;
    }

    /// <summary><c>Playlist1.json</c> e seguenti: le playlist coi loro brani.</summary>
    public static ImportBundle ReadPlaylists(byte[] data, string fileName)
    {
        if (JsonTree.Dict(JsonTree.Parse(data)) is not { } root) return new ImportBundle(warnings: [$"{fileName}: the file could not be read."]);
        var bundle = new ImportBundle();
        var index = 0;
        foreach (var playlist in JsonTree.Dicts(root.Get("playlists")))
        {
            index++;
            var name = JsonTree.Text(playlist.Get("name")) ?? $"Playlist {index}";
            var items = new List<ImportedTrack>();
            int episodes = 0, unreadable = 0;
            foreach (var entry in JsonTree.Dicts(playlist.Get("items")))
            {
                var added = JsonTree.Text(entry.Get("addedDate")) is { } text ? ImportDates.Parse(text) : null;
                if (JsonTree.Dict(entry.Get("track")) is { } track)
                {
                    if (JsonTree.Text(track.Get("trackName")) is not { } title) { unreadable++; continue; }
                    var source = JsonTree.Text(track.Get("trackUri")) is { } uri ? SourceRef.Track(uri) : null;
                    items.Add(new ImportedTrack(title, JsonTree.Text(track.Get("artistName")) ?? "", album: JsonTree.Text(track.Get("albumName")),
                        addedAt: added, sourceService: source?.Service, sourceId: source?.Id, sourceUrl: source?.Url));
                }
                else if (JsonTree.Dict(entry.Get("localTrack")) is { } local && JsonTree.Text(local.Get("uri")) is { } uri && LocalTrack(uri) is { } file)
                {
                    items.Add(file with { AddedAt = added });
                }
                else if (JsonTree.Dict(entry.Get("episode")) is not null || JsonTree.Dict(entry.Get("audiobook")) is not null)
                {
                    // podcast e audiolibri non sono musica
                    episodes++;
                }
                else
                {
                    unreadable++;
                }
            }
            bundle.Collections.Add(new ImportedCollection(name, CollectionKind.Playlist, ImportOrigin.SpotifyExport,
                description: JsonTree.Text(playlist.Get("description")), items: items));
            if (episodes > 0) bundle.Warnings.Add($"{name}: {episodes} podcast episodes were skipped.");
            if (unreadable > 0) bundle.Warnings.Add($"{name}: {unreadable} entries could not be read and were skipped.");
        }
        return bundle;
    }

    /// <summary><c>spotify:album:&lt;id&gt;</c> → <c>&lt;id&gt;</c>.</summary>
    public static string? BareId(string uri, string kind)
    {
        var parts = uri.Split(':', StringSplitOptions.RemoveEmptyEntries);
        return parts.Length == 3 && parts[0] == "spotify" && parts[1] == kind && parts[2].Length > 0 ? parts[2] : null;
    }

    /// <summary>Un file della persona messo in playlist: <c>spotify:local:artista:album:titolo:secondi</c>, coi nomi codificati.</summary>
    public static ImportedTrack? LocalTrack(string uri)
    {
        var parts = uri.Split(':');
        if (parts.Length < 5 || parts[0] != "spotify" || parts[1] != "local") return null;
        static string Decode(string text)
        {
            var spaced = text.Replace('+', ' ');
            try { return Uri.UnescapeDataString(spaced).Trimmed(); }
            catch (UriFormatException) { return spaced.Trimmed(); }
        }
        var title = Decode(parts[4]);
        if (title.Length == 0) return null;
        var seconds = parts.Length > 5 ? Numbers.ParseLong(parts[5]) : null;
        return new ImportedTrack(title, Decode(parts[2]), album: Decode(parts[3]).NilIfEmpty(),
            durationMs: seconds is long s ? ImportText.PlausibleMs((double)s * 1000) : null);
    }
}

/// <summary>
/// Google Takeout per YouTube Music. I brani della libreria hanno titolo, album e artisti; le playlist invece portano
/// solo le sigle dei video, e un titolo non si inventa.
/// </summary>
internal static class TakeoutReader
{
    /// <summary><c>music library songs.csv</c> (e il file dei brani caricati, che ha le stesse colonne).</summary>
    public static ImportBundle ReadSongs(string text, string fileName)
    {
        var rows = DelimitedText.Records(text);
        if (rows.Count == 0) return new ImportBundle(warnings: [$"{fileName}: the file is empty."]);
        var keys = rows[0].Select(ImportText.ColumnKey).ToList();
        int? Index(string key) => keys.IndexOf(key) is var i and >= 0 ? i : null;
        var title = Index("songtitle");
        var album = Index("albumtitle");
        var video = Index("videoid");
        var link = Index("songurl");
        var duration = Index("durationseconds");
        // «Artist Name 1», «Artist Name 2»… oppure, nei file vecchi, una colonna sola «Artist Names»
        var numbered = keys.Select((key, index) => (key, index))
            .Where(p => p.key.StartsWith("artistname", StringComparison.Ordinal) && Numbers.ParseLong(p.key["artistname".Length..]) is not null)
            .OrderBy(p => Numbers.ParseLong(p.key["artistname".Length..])).Select(p => p.index).ToList();
        var single = Index("artistnames") ?? Index("artistname");

        var items = new List<ImportedTrack>();
        var skipped = 0;
        foreach (var row in rows.Skip(1))
        {
            string Cell(int? index) => index is int i && i < row.Count ? row[i].Trimmed() : "";
            var name = Cell(title);
            if (name.Length == 0) { skipped++; continue; }
            var names = numbered.Count == 0 ? ImportText.ArtistNames(Cell(single)) : numbered.Select(i => Cell(i)).Where(n => n.Length > 0).ToList();
            var track = new ImportedTrack(name, artists: names) with
            {
                Album = Cell(album).NilIfEmpty(),
                DurationMs = ImportText.DurationMs(Cell(duration), ImportText.DurationUnit.Seconds),
            };
            if ((SourceRef.Track(Cell(video), ImportService.YouTube) ?? SourceRef.Track(Cell(link))) is { } source)
                track = track with { SourceService = source.Service, SourceId = source.Id, SourceUrl = source.Url };
            items.Add(track);
        }

        var bundle = new ImportBundle();
        if (items.Count > 0)
        {
            var uploads = ImportText.Stem(fileName).ToLowerInvariant().Contains("upload", StringComparison.Ordinal);
            bundle.Collections.Add(new ImportedCollection(uploads ? "Uploaded Songs" : "Library Songs", uploads ? CollectionKind.Playlist : CollectionKind.Liked,
                ImportOrigin.YouTubeTakeout, items: items));
        }
        else
        {
            bundle.Warnings.Add($"{fileName}: no songs were found.");
        }
        if (skipped > 0) bundle.Warnings.Add($"{fileName}: {skipped} rows without a title were skipped.");
        return bundle;
    }

    /// <summary>
    /// Una playlist di Takeout. Il file porta solo le sigle dei video: ogni brano esce senza titolo, con la sigla come
    /// riferimento, e il titolo si cerca dopo (<see cref="YouTubeTitles"/>), solo per le playlist scelte. Niente si inventa.
    /// </summary>
    public static ImportBundle ReadPlaylist(string text, string fileName)
    {
        var rows = DelimitedText.Records(text);
        var name = ImportText.Stem(fileName);
        foreach (var suffix in new[] { "-videos", " videos", "_videos" })
            if (name.ToLowerInvariant().EndsWith(suffix, StringComparison.Ordinal)) name = name[..^suffix.Length];
        var items = new List<ImportedTrack>();
        var inVideos = false;
        int? titleColumn = null, addedColumn = null;
        for (var index = 0; index < rows.Count; index++)
        {
            var row = rows[index];
            var keys = row.Select(ImportText.ColumnKey).ToList();
            if (keys.Count > 0 && keys[0] == "videoid")
            {
                inVideos = true;
                var found = keys.FindIndex(k => k.Contains("creationtimestamp", StringComparison.Ordinal) || k == "timecreated"
                    || k.Contains("addedat", StringComparison.Ordinal));
                addedColumn = found >= 0 ? found : null;
                continue;
            }
            if (index == 0 && keys.Contains("playlistid"))
            {
                // formato vecchio: la prima riga descrive la playlist, e il suo nome sta nella seconda
                var found = keys.IndexOf("title");
                if (found < 0) found = keys.IndexOf("playlisttitleoriginal");
                titleColumn = found >= 0 ? found : null;
                continue;
            }
            if (index == 1 && titleColumn is int column && !inVideos)
            {
                if (column < row.Count && row[column].Trimmed().NilIfEmpty() is { } title) name = title;
                continue;
            }
            if (!inVideos || row.Count == 0 || SourceRef.Track(row[0].Trimmed(), ImportService.YouTube) is not { } source) continue;
            var track = new ImportedTrack("", "", sourceService: source.Service, sourceId: source.Id, sourceUrl: source.Url);
            if (addedColumn is int added && added < row.Count) track = track with { AddedAt = ImportDates.Parse(row[added].Trimmed()) };
            items.Add(track);
        }
        if (items.Count == 0) return new ImportBundle(warnings: [$"{fileName}: the playlist is empty."]);
        // «Liked music» e «Liked videos» sono i cuori di YouTube: vanno fra i preferiti
        var kind = name.ToLowerInvariant() == "liked music" ? CollectionKind.Liked : CollectionKind.Playlist;
        return new ImportBundle([new ImportedCollection(name, kind, ImportOrigin.YouTubeTakeout, items: items, completeness: ImportCompleteness.BestEffort)]);
    }
}
