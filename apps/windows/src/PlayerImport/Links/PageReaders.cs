// Traduzione di Packages/PlayerImport/Sources/PlayerImport/Links/AppleMusicPageReader.swift e SpotifyPageReader.swift.
using System.Text;

namespace PlayerImport;

/// <summary>
/// La pagina pubblica di una playlist o di un album di Apple Music. È una pagina fatta per le persone: dentro ha due
/// blocchi di dati (uno per i motori di ricerca, uno per la pagina stessa) e si prende il meglio dei due. Il risultato
/// va sempre riguardato.
/// </summary>
public sealed class AppleMusicPageReader(HttpClient http, ClientIdentity identity)
{
    public async Task<ImportBundle> ReadAsync(ParsedLink link, CancellationToken cancellationToken = default)
    {
        if (link.Service != MusicService.AppleMusic || link.Kind is not (LinkKind.Playlist or LinkKind.Album))
            throw new ImportException(new ImportError.UnsupportedLinkKind(link.Service, link.Kind));
        if (link.CanonicalUrl.Host != "music.apple.com" || link.CanonicalUrl.Scheme != "https")
            throw new ImportException(new ImportError.InvalidId(link.Id));
        var response = await ImportHttp.GetAsync(http, link.CanonicalUrl, identity, "text/html", cancellationToken: cancellationToken).ConfigureAwait(false);
        return response.Status switch
        {
            >= 200 and < 300 => Parse(response.Text, link.Kind, link.CanonicalUrl),
            404 => throw new ImportException(ImportError.NotFound),
            429 => throw new ImportException(new ImportError.RateLimited(response.RetryAfter)),
            _ => throw new ImportException(new ImportError.Http(response.Status, link.CanonicalUrl.OriginalString)),
        };
    }

    /// <summary>Quello che uno dei due blocchi sa dire.</summary>
    sealed class Reading
    {
        public string? Name;
        public string? Artist;
        public int? Declared;
        public readonly List<ImportedTrack> Tracks = [];
    }

    /// <summary>Legge la pagina. Non lancia: se non trova niente torna un avviso e nessuna raccolta.</summary>
    public static ImportBundle Parse(string html, LinkKind kind, Uri? pageUrl)
    {
        var page = ServerData(html, kind);
        var search = LinkedData(html, kind);
        // il blocco della pagina ha gli artisti brano per brano; quello per i motori di ricerca no
        var best = page.Tracks.Count > 0 ? page : search;
        if (best.Tracks.Count == 0)
            return new ImportBundle(warnings: [$"The public page of this {kind.RawValue()} could not be read: its shape has changed or it is not public. Import a file instead."]);

        var name = page.Name ?? search.Name ?? (kind == LinkKind.Album ? "Album" : "Playlist");
        var declared = page.Declared ?? search.Declared;
        IReadOnlyList<ImportedAlbum> albums = [];
        if (kind == LinkKind.Album)
        {
            var id = pageUrl is null ? null : Urls.LastPathComponent(pageUrl);
            albums = [new ImportedAlbum(name, page.Artist ?? search.Artist ?? "", declared ?? best.Tracks.Count,
                SourceService: id is null ? null : ImportService.Itunes, SourceId: id, SourceUrl: pageUrl)];
        }
        var bundle = new ImportBundle();
        var completeness = ImportCompleteness.BestEffort;
        if (declared is int d && best.Tracks.Count < d)
        {
            completeness = ImportCompleteness.Partial;
            bundle.Warnings.Add($"{name}: the public page shows {best.Tracks.Count} of {d} tracks, so this import is incomplete.");
        }
        if (best.Tracks.Any(t => t.Artist.Length == 0))
            bundle.Warnings.Add($"{name}: the public page gave no artist for some tracks. They are kept, but will need to be confirmed by hand.");
        bundle.Collections.Add(new ImportedCollection(name, kind == LinkKind.Album ? CollectionKind.Albums : CollectionKind.Playlist, ImportOrigin.ApplePage,
            items: best.Tracks, albums: albums, completeness: completeness, declaredCount: declared, sourceUrl: pageUrl));
        return bundle;
    }

    static string? JoinedTitles(object? links) =>
        string.Join(", ", JsonTree.Dicts(links).Select(l => JsonTree.Text(l.Get("title"))).OfType<string>()).NilIfEmpty();

    // MARK: Il blocco della pagina

    static Reading ServerData(string html, LinkKind kind)
    {
        var reading = new Reading();
        if (HtmlScripts.Body("serialized-server-data", html) is not { } body || JsonTree.Parse(Encoding.UTF8.GetBytes(body)) is not { } root
            || JsonTree.FirstDict(root, d => JsonTree.Array(d.Get("sections")) is not null) is not { } holder) return reading;
        var sections = JsonTree.Dicts(holder.Get("sections"));

        // l'intestazione: titolo, quanti brani, e per un album l'artista
        var headerSection = sections.FirstOrDefault(s => (JsonTree.Text(s.Get("itemKind")) ?? "").ToLowerInvariant().Contains("header", StringComparison.Ordinal));
        if (headerSection is not null && JsonTree.Dicts(headerSection.Get("items")).FirstOrDefault() is { } header)
        {
            reading.Name = JsonTree.Text(header.Get("title"));
            reading.Declared = JsonTree.Int(header.Get("trackCount"));
            reading.Artist = JoinedTitles(header.Get("subtitleLinks"));
        }

        var lockups = sections.Where(s => JsonTree.Text(s.Get("itemKind")) == "trackLockup").SelectMany(s => JsonTree.Dicts(s.Get("items"))).ToList();
        if (lockups.Count == 0)
        {
            // il nome della sezione è cambiato: si prendono le voci che dicono di essere canzoni
            lockups = sections.SelectMany(s => JsonTree.Dicts(s.Get("items")))
                .Where(i => JsonTree.Text(JsonTree.Path(i, "contentDescriptor", "kind")) == "song").ToList();
        }
        foreach (var entry in lockups)
        {
            if (JsonTree.Text(entry.Get("title")) is not { } title) continue;
            var artist = JsonTree.Text(entry.Get("artistName")) ?? JoinedTitles(entry.Get("subtitleLinks"))
                ?? (kind == LinkKind.Album ? reading.Artist : null) ?? "";
            var track = new ImportedTrack(title, artist,
                album: kind == LinkKind.Album ? reading.Name : JsonTree.Text(JsonTree.Dicts(entry.Get("tertiaryLinks")).FirstOrDefault().Get("title")),
                durationMs: ImportText.PlausibleMs(JsonTree.Long(entry.Get("duration"))));
            if (JsonTree.Id(JsonTree.Path(entry, "contentDescriptor", "identifiers", "storeAdamID")) is { } id && id.All(char.IsNumber))
                track = track with { SourceService = ImportService.Itunes, SourceId = id };
            track = track with { SourceUrl = Urls.Parse(JsonTree.Text(JsonTree.Path(entry, "contentDescriptor", "url"))) };
            reading.Tracks.Add(track);
        }
        return reading;
    }

    // MARK: Il blocco per i motori di ricerca

    static string? ArtistName(object? byArtist) =>
        JsonTree.Text((JsonTree.Dicts(byArtist).FirstOrDefault() ?? JsonTree.Dict(byArtist)).Get("name"));

    static Reading LinkedData(string html, LinkKind kind)
    {
        var reading = new Reading();
        var wanted = kind == LinkKind.Album ? "MusicAlbum" : "MusicPlaylist";
        var found = HtmlScripts.Bodies("application/ld+json", html)
            .Select(b => JsonTree.Parse(Encoding.UTF8.GetBytes(b)))
            .Where(b => b is not null)
            .Select(b => JsonTree.FirstDict(b, d => JsonTree.Text(d.Get("@type")) == wanted, depth: 4))
            .FirstOrDefault(d => d is not null);
        if (found is null) return reading;
        reading.Name = JsonTree.Text(found.Get("name"));
        reading.Declared = JsonTree.Int(found.Get("numTracks"));
        reading.Artist = ArtistName(found.Get("byArtist"));
        foreach (var entry in JsonTree.Dicts(found.Has("track") ? found.Get("track") : found.Get("tracks")))
        {
            if (JsonTree.Text(entry.Get("name")) is not { } title) continue;
            var own = ArtistName(entry.Get("byArtist"));
            var track = new ImportedTrack(title, own ?? (kind == LinkKind.Album ? reading.Artist : null) ?? "",
                album: kind == LinkKind.Album ? reading.Name : null,
                durationMs: JsonTree.Text(entry.Get("duration")) is { } duration ? ImportDates.IsoDurationMs(duration) : null);
            if (Urls.Parse(JsonTree.Text(entry.Get("url"))) is { } url)
            {
                track = track with { SourceUrl = url };
                // l'indirizzo di una canzone finisce col suo numero di catalogo
                var id = Urls.LastPathComponent(url);
                if (id.Length > 0 && id.All(char.IsAsciiDigit) && url.AbsolutePath.Contains("/song/", StringComparison.Ordinal))
                    track = track with { SourceService = ImportService.Itunes, SourceId = id };
            }
            reading.Tracks.Add(track);
        }
        return reading;
    }
}

/// <summary>
/// La pagina pubblica di incorporamento di una playlist o di un album di Spotify: quella che chiunque apre senza
/// accedere. Porta il nome e al massimo cento brani. Si legge solo quello che la pagina mostra.
/// </summary>
public sealed class SpotifyPageReader(HttpClient http, ClientIdentity identity)
{
    /// <summary>Oltre questo numero la pagina tace: una playlist più lunga arriva monca, e lo si dice.</summary>
    public const int PageLimit = 100;

    static readonly HashSet<string> Private = ["settings", "session", "config"];

    public Task<ImportBundle> PlaylistAsync(string id, CancellationToken cancellationToken = default) => ReadAsync(LinkKind.Playlist, id, cancellationToken);

    public Task<ImportBundle> AlbumAsync(string id, CancellationToken cancellationToken = default) => ReadAsync(LinkKind.Album, id, cancellationToken);

    async Task<ImportBundle> ReadAsync(LinkKind kind, string id, CancellationToken cancellationToken)
    {
        id = SpotifyWebApi.Checked(id);
        var url = Urls.Parse($"https://open.spotify.com/embed/{kind.RawValue()}/{id}") ?? throw new ImportException(new ImportError.InvalidId(id));
        var response = await ImportHttp.GetAsync(http, url, identity, "text/html", cancellationToken: cancellationToken).ConfigureAwait(false);
        return response.Status switch
        {
            >= 200 and < 300 => Parse(response.Text, kind, id),
            404 => throw new ImportException(ImportError.NotFound),
            429 => throw new ImportException(new ImportError.RateLimited(response.RetryAfter)),
            _ => throw new ImportException(new ImportError.Http(response.Status, url.OriginalString)),
        };
    }

    /// <summary>Legge la pagina. Non lancia: se la forma è cambiata torna un avviso e nessuna raccolta.</summary>
    public static ImportBundle Parse(string html, LinkKind kind, string id)
    {
        var changed = new ImportBundle(warnings: [$"The public page of this {kind.RawValue()} could not be read: its shape has changed. Import a file instead."]);
        if (HtmlScripts.Body("__NEXT_DATA__", html) is not { } body || JsonTree.Parse(Encoding.UTF8.GetBytes(body)) is not { } root) return changed;

        // I dati stanno in un punto preciso; se si sono spostati li si cerca lì attorno. La pagina porta anche
        // impostazioni e dati di sessione del suo lettore: quel ramo non si apre e non si usa.
        var page = JsonTree.Path(root, "props", "pageProps");
        var entity = JsonTree.Dict(JsonTree.Path(page, "state", "data", "entity"))
            ?? JsonTree.FirstDict(page, d => JsonTree.Array(d.Get("trackList")) is not null, skipping: Private);
        if (entity is null || JsonTree.Array(entity.Get("trackList")) is not { } list)
        {
            if (JsonTree.Int(JsonTree.Dict(page).Get("status")) is 404 or 403)
                return new ImportBundle(warnings: [$"This {kind.RawValue()} is not public or does not exist."]);
            return changed;
        }

        var name = JsonTree.Text(entity.Get("name")) ?? JsonTree.Text(entity.Get("title")) ?? (kind == LinkKind.Album ? "Album" : "Playlist");
        var owner = JsonTree.Text(entity.Get("subtitle"));
        var items = new List<ImportedTrack>();
        var notSongs = 0;
        foreach (var entry in JsonTree.Dicts(list))
        {
            var uri = JsonTree.Text(entry.Get("uri")) ?? "";
            if ((JsonTree.Text(entry.Get("entityType")) ?? "track") != "track" || uri.StartsWith("spotify:episode:", StringComparison.Ordinal)
                || JsonTree.Text(entry.Get("title")) is not { } title)
            {
                notSongs++;
                continue;
            }
            var track = new ImportedTrack(title, artists: ArtistNames(JsonTree.Text(entry.Get("subtitle")) ?? "")) with
            {
                DurationMs = ImportText.PlausibleMs(JsonTree.Long(entry.Get("duration"))),
                Album = kind == LinkKind.Album ? name : null,
            };
            if (SourceRef.Track(uri) is { } source) track = track with { SourceService = source.Service, SourceId = source.Id, SourceUrl = source.Url };
            items.Add(track);
        }

        var link = Urls.Parse($"https://open.spotify.com/{kind.RawValue()}/{id}");
        IReadOnlyList<ImportedAlbum> albums = kind == LinkKind.Album
            ? [new ImportedAlbum(name, owner ?? "", items.Count, SourceService: ImportService.Spotify, SourceId: id, SourceUrl: link)]
            : [];
        var bundle = new ImportBundle();
        var completeness = ImportCompleteness.BestEffort;
        if (list.Count >= PageLimit)
        {
            completeness = ImportCompleteness.Partial;
            bundle.Warnings.Add($"{name}: the public page shows only the first {PageLimit} tracks, so this import may be incomplete. Connect your own account or import a file to get everything.");
        }
        if (notSongs > 0) bundle.Warnings.Add($"{name}: {notSongs} entries that are not songs were skipped.");
        if (items.Count == 0) bundle.Warnings.Add($"{name}: the public page lists no songs.");
        bundle.Collections.Add(new ImportedCollection(name, kind == LinkKind.Album ? CollectionKind.Albums : CollectionKind.Playlist, ImportOrigin.SpotifyPage,
            items: items, albums: albums, completeness: completeness, sourceUrl: link));
        return bundle;
    }

    /// <summary>La pagina separa gli artisti con virgola e spazio non divisibile: così una virgola dentro un nome resta al suo posto.</summary>
    internal static List<string> ArtistNames(string subtitle) =>
        subtitle.Split(",\u00A0").Select(s => s.Replace('\u00A0', ' ').Trimmed()).Where(s => s.Length > 0).ToList();
}
