// Traduzione di Packages/PlayerImport/Sources/PlayerImport/Links/YouTubeTitles.swift.
namespace PlayerImport;

/// <summary>
/// I titoli dei brani delle playlist di Takeout, che portano solo le sigle dei video. Niente pagine lette di nascosto:
/// prima i brani della libreria dello stesso archivio (lì il titolo c'è), poi le API documentate di YouTube con una
/// chiave della persona (<c>videos.list</c>, cinquanta sigle per richiesta), e senza chiave l'oEmbed pubblico (nel
/// registro di oembed.com, non nella documentazione delle API di Google), un video alla volta. Un video privato o tolto
/// resta senza titolo: il confronto lo conta fra i mancanti.
/// </summary>
public sealed class YouTubeTitles
{
    const string DataHost = "www.googleapis.com";
    const string OembedHost = "www.youtube.com";
    const int Batch = 50;

    readonly HttpClient http;
    readonly ClientIdentity identity;
    readonly string? apiKey;
    readonly RequestPacer pacer;
    readonly ImportClock clock;

    /// <param name="apiKey">Una chiave delle YouTube Data API v3 (facoltativa). Senza, una richiesta oEmbed per video.</param>
    /// <param name="http">La rete; senza, quella di serie (<see cref="ImportHttp.Shared"/>).</param>
    public YouTubeTitles(ClientIdentity identity, HttpClient? http = null, string? apiKey = null, ImportClock? clock = null)
    {
        this.http = http ?? ImportHttp.Shared;
        this.identity = identity;
        this.apiKey = apiKey?.Trimmed().NilIfEmpty();
        this.clock = clock ?? ImportClock.SystemClock;
        pacer = new RequestPacer(apiKey is null ? 4 : 5, this.clock);
    }

    /// <summary>Le sigle dei brani della libreria di Takeout, con il loro titolo: valgono anche per le playlist.</summary>
    public static Dictionary<string, ImportedTrack> Library(ImportBundle bundle)
    {
        var known = new Dictionary<string, ImportedTrack>(StringComparer.Ordinal);
        foreach (var collection in bundle.Collections.Where(c => c.Origin == ImportOrigin.YouTubeTakeout))
            foreach (var track in collection.Items)
                if (track.SourceService == ImportService.YouTube && track.Title.Trimmed().Length > 0 && track.SourceId is { } id)
                    known.TryAdd(id, track);
        return known;
    }

    /// <summary>Quante voci senza titolo ha il pacco.</summary>
    public static int UntitledCount(ImportBundle bundle) => bundle.Collections.Sum(c => c.Items.Count(NeedsTitle));

    internal static bool NeedsTitle(ImportedTrack track) =>
        track.Title.Trimmed().Length == 0 && track.SourceService == ImportService.YouTube && track.SourceId is not null;

    /// <summary>Mette i titoli dove mancano. <paramref name="progress"/> riceve quanti video sono stati cercati e quanti in tutto.</summary>
    public async Task<ImportBundle> FillAsync(ImportBundle bundle, IReadOnlyDictionary<string, ImportedTrack>? library = null,
        Action<int, int>? progress = null, CancellationToken cancellationToken = default)
    {
        library ??= new Dictionary<string, ImportedTrack>();
        // prima la libreria, poi la rete per quello che resta, ogni sigla una volta sola
        var wanted = new List<string>();
        var seen = new HashSet<string>(StringComparer.Ordinal);
        foreach (var collection in bundle.Collections)
            foreach (var track in collection.Items.Where(NeedsTitle))
                if (!library.ContainsKey(track.SourceId!) && seen.Add(track.SourceId!)) wanted.Add(track.SourceId!);

        var found = new Dictionary<string, ImportedTrack>(library, StringComparer.Ordinal);
        var unresolved = 0;
        int? stoppedAt = null;
        progress?.Invoke(0, wanted.Count);
        if (apiKey is not null)
        {
            var done = 0;
            for (var start = 0; start < wanted.Count; start += Batch)
            {
                cancellationToken.ThrowIfCancellationRequested();
                var ids = wanted.GetRange(start, Math.Min(Batch, wanted.Count - start));
                foreach (var (id, track) in await VideosAsync(ids, apiKey, cancellationToken).ConfigureAwait(false)) found[id] = track;
                done += ids.Count;
                progress?.Invoke(done, wanted.Count);
            }
        }
        else
        {
            for (var index = 0; index < wanted.Count; index++)
            {
                cancellationToken.ThrowIfCancellationRequested();
                try
                {
                    if (await OembedAsync(wanted[index], cancellationToken).ConfigureAwait(false) is { } track) found[wanted[index]] = track;
                }
                catch (ImportException e) when (e.Error is ImportError.RateLimited)
                {
                    // YouTube ha smesso di rispondere: si tiene quello che c'è e lo si dice
                    stoppedAt = index;
                    break;
                }
                progress?.Invoke(index + 1, wanted.Count);
            }
        }

        var output = new ImportBundle(warnings: bundle.Warnings);
        foreach (var collection in bundle.Collections)
        {
            var items = collection.Items.Select(original =>
            {
                if (!NeedsTitle(original)) return original;
                if (!found.TryGetValue(original.SourceId!, out var known)) { unresolved++; return original; }
                return known with
                {
                    AddedAt = original.AddedAt ?? known.AddedAt,
                    SourceService = original.SourceService,
                    SourceId = original.SourceId,
                    SourceUrl = original.SourceUrl,
                };
            }).ToList();
            output.Collections.Add(collection with { Items = items });
        }
        if (stoppedAt is int stopped)
            output.Warnings.Add($"YouTube stopped answering after {stopped} of {wanted.Count} videos, so the rest were left out. Import again later to add them.");
        else if (unresolved > 0)
            output.Warnings.Add(unresolved == 1 ? "1 YouTube video is private or was removed, so its title couldn't be found."
                : $"{unresolved} YouTube videos are private or were removed, so their titles couldn't be found.");
        return output;
    }

    // MARK: Rete

    /// <summary><c>videos.list</c> con la chiave: titolo, canale e durata, fino a cinquanta per volta.</summary>
    async Task<Dictionary<string, ImportedTrack>> VideosAsync(List<string> ids, string key, CancellationToken cancellationToken)
    {
        var endpoint = $"https://{DataHost}/youtube/v3/videos";
        var url = Urls.Parse(endpoint + "?" + Urls.Query([("part", "snippet,contentDetails"), ("id", string.Join(",", ids)), ("maxResults", Batch.ToString(System.Globalization.CultureInfo.InvariantCulture)),
            ("key", key)])) ?? throw new ImportException(new ImportError.InvalidId(string.Join(",", ids)));
        await pacer.WaitAsync(cancellationToken).ConfigureAwait(false);
        var response = await ImportHttp.GetAsync(http, url, identity, cancellationToken: cancellationToken).ConfigureAwait(false);
        switch (response.Status)
        {
            case >= 200 and < 300: break;
            case 400 or 401 or 403:
                var message = JsonTree.Text(JsonTree.Dict(JsonTree.Dict(JsonTree.Parse(response.Body)).Get("error")).Get("message")) ?? "The YouTube API key was refused.";
                throw new ImportException(new ImportError.Forbidden(message));
            case 429: throw new ImportException(new ImportError.RateLimited(null));
            default: throw new ImportException(new ImportError.Http(response.Status, endpoint));
        }
        var output = new Dictionary<string, ImportedTrack>(StringComparer.Ordinal);
        foreach (var entry in JsonTree.Dicts(JsonTree.Dict(JsonTree.Parse(response.Body)).Get("items")))
        {
            if (JsonTree.Text(entry.Get("id")) is not { } id || JsonTree.Dict(entry.Get("snippet")) is not { } snippet
                || Track(JsonTree.Text(snippet.Get("title")), JsonTree.Text(snippet.Get("channelTitle"))) is not { } track) continue;
            output[id] = track with
            {
                DurationMs = JsonTree.Text(JsonTree.Dict(entry.Get("contentDetails")).Get("duration")) is { } duration ? IsoDurationMs(duration) : null,
            };
        }
        return output;
    }

    /// <summary>L'oEmbed pubblico di YouTube: titolo e nome del canale. 401 e 404 vogliono dire privato o tolto.</summary>
    async Task<ImportedTrack?> OembedAsync(string id, CancellationToken cancellationToken)
    {
        var endpoint = $"https://{OembedHost}/oembed";
        if (Urls.Parse(endpoint + "?" + Urls.Query([("url", $"https://www.youtube.com/watch?v={id}"), ("format", "json")])) is not { } url) return null;
        var waits = 0;
        while (true)
        {
            await pacer.WaitAsync(cancellationToken).ConfigureAwait(false);
            var response = await ImportHttp.GetAsync(http, url, identity, cancellationToken: cancellationToken).ConfigureAwait(false);
            switch (response.Status)
            {
                case >= 200 and < 300:
                    var dict = JsonTree.Dict(JsonTree.Parse(response.Body));
                    return Track(JsonTree.Text(dict.Get("title")), JsonTree.Text(dict.Get("author_name")));
                case 400 or 401 or 403 or 404:
                    return null;
                case 429 when waits < 3:
                    waits++;
                    await clock.Sleep(2 * waits, cancellationToken).ConfigureAwait(false);
                    break;
                case 429:
                    throw new ImportException(new ImportError.RateLimited(null));
                default:
                    throw new ImportException(new ImportError.Http(response.Status, endpoint));
            }
        }
    }

    // MARK: Forme

    /// <summary>
    /// Dal titolo del video e dal canale, titolo e artista. I canali «Artista - Topic» di YouTube Music danno il titolo
    /// pulito; per i video ufficiali si separa «Artista - Titolo» e si tolgono le etichette del video.
    /// </summary>
    internal static ImportedTrack? Track(string? rawTitle, string? rawChannel)
    {
        if (rawTitle?.Trimmed().NilIfEmpty() is not { } fullTitle) return null;
        var channel = (rawChannel ?? "").Trimmed();
        var topic = channel.EndsWith(" - Topic", StringComparison.Ordinal);
        if (topic) channel = channel[..^" - Topic".Length].Trimmed();
        var title = fullTitle;
        var artist = channel;
        if (!topic && ImportText.SplitDash(fullTitle) is (var splitArtist, var splitTitle))
        {
            artist = splitArtist; title = splitTitle;
        }
        if (!topic)
        {
            if (artist.EndsWith("VEVO", StringComparison.Ordinal)) artist = artist[..^4].Trimmed();
            title = VideoLabelsRemoved(title);
        }
        return new ImportedTrack(title, artist);
    }

    static readonly string[] VideoLabels = ["official music video", "official video", "official audio", "official lyric video", "lyric video",
        "lyrics", "audio", "visualizer", "official visualizer", "hd", "4k", "video oficial", "videoclip"];

    internal static string VideoLabelsRemoved(string title)
    {
        var output = title;
        foreach (var (open, close) in new[] { ('(', ')'), ('[', ']') })
        {
            var search = 0;
            while (search <= output.Length)
            {
                var start = output.IndexOf(open, search);
                if (start < 0) break;
                var end = output.IndexOf(close, start + 1);
                if (end < 0) break;
                var inside = output[(start + 1)..end].Trimmed().ToLowerInvariant();
                if (VideoLabels.Contains(inside) || (inside.Contains("official", StringComparison.Ordinal)
                    && new[] { "video", "audio", "visualizer" }.Any(w => inside.Contains(w, StringComparison.Ordinal))))
                {
                    output = output.Remove(start, end - start + 1);
                    search = Math.Min(start, output.Length);
                }
                else
                {
                    search = end + 1;
                }
            }
        }
        return string.Join(" ", output.Split(' ', StringSplitOptions.RemoveEmptyEntries));
    }

    /// <summary><c>PT3M45S</c> in millisecondi.</summary>
    internal static int? IsoDurationMs(string text)
    {
        if (!text.StartsWith("PT", StringComparison.Ordinal)) return null;
        var total = 0.0;
        var number = "";
        foreach (var c in text[2..])
        {
            if (char.IsNumber(c) || c == '.') { number += c; continue; }
            if (Numbers.ParseDouble(number) is not double value) return null;
            switch (c)
            {
                case 'H': total += value * 3600; break;
                case 'M': total += value * 60; break;
                case 'S': total += value; break;
                default: return null;
            }
            number = "";
        }
        return ImportText.PlausibleMs(total * 1000);
    }
}
