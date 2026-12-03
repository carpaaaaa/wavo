// Traduzione di Packages/PlayerImport/Sources/PlayerImport/Match/ImportCatalog.swift e ImportDeduplicator.swift.
using PlayerModels;

namespace PlayerImport;

/// <summary>
/// Il catalogo dell'app visto da chi importa. L'app adatta qui il suo catalogo vero (su Mac lo fa
/// <c>CatalogoImportazione</c> sopra il catalogo di PlayerCore): questo modulo non dipende da PlayerCore.
/// </summary>
public interface IImportCatalog
{
    /// <summary>Il brano con questo codice ISRC, se il catalogo lo conosce.</summary>
    Task<Track?> TrackAsync(string isrc, CancellationToken cancellationToken = default);
    /// <summary>I candidati per un titolo e un artista. L'artista può essere vuoto: allora si cerca solo per titolo.</summary>
    Task<IReadOnlyList<Track>> SearchAsync(string title, string artist, int limit, CancellationToken cancellationToken = default);
    /// <summary>
    /// Quello che il servizio di partenza sa in più di un suo brano (di solito il codice ISRC), dal suo identificativo.
    /// Chi non lo sa fare torna <c>null</c>.
    /// </summary>
    Task<ImportedTrack?> EnrichAsync(string sourceService, string sourceId, CancellationToken cancellationToken = default);
}

/// <summary>Un catalogo finto, tutto in memoria: per le prove e per le anteprime dell'interfaccia.</summary>
/// <param name="enrichments">Con chiave <c>servizio:identificativo</c>.</param>
/// <param name="delay">Quanto dura ogni chiamata, in secondi, per provare progresso e interruzione.</param>
/// <param name="failing">Se vero ogni ricerca fallisce, come un catalogo irraggiungibile.</param>
/// <param name="failingFirst">Le prime ricerche che falliscono, come un catalogo che per un po' dice «troppe richieste».</param>
public sealed class InMemoryImportCatalog(IReadOnlyList<Track> tracks, IReadOnlyDictionary<string, ImportedTrack>? enrichments = null, double delay = 0,
    bool failing = false, int failingFirst = 0) : IImportCatalog
{
    readonly object gate = new();
    int failuresLeft = failingFirst;
    readonly IReadOnlyDictionary<string, ImportedTrack> enrichments = enrichments ?? new Dictionary<string, ImportedTrack>();
    int isrcLookups, searches, enrichCalls, maxInFlight, inFlight;

    /// <summary>Quante volte è stato chiamato, e quante ricerche ha avuto in corso insieme.</summary>
    public int IsrcLookups { get { lock (gate) return isrcLookups; } }
    public int Searches { get { lock (gate) return searches; } }
    public int EnrichCalls { get { lock (gate) return enrichCalls; } }
    public int MaxInFlight { get { lock (gate) return maxInFlight; } }

    public async Task<Track?> TrackAsync(string isrc, CancellationToken cancellationToken = default)
    {
        lock (gate) isrcLookups++;
        await WorkAsync(cancellationToken).ConfigureAwait(false);
        var wanted = isrc.ToUpperInvariant();
        return tracks.FirstOrDefault(t => t.Isrc?.ToUpperInvariant() == wanted);
    }

    public async Task<IReadOnlyList<Track>> SearchAsync(string title, string artist, int limit, CancellationToken cancellationToken = default)
    {
        lock (gate) searches++;
        await WorkAsync(cancellationToken).ConfigureAwait(false);
        if (failing) throw new ImportException(new ImportError.Transport("catalogue unreachable"));
        lock (gate)
        {
            if (failuresLeft > 0) { failuresLeft--; throw new ImportException(new ImportError.RateLimited(null)); }
        }
        var wantedTitle = Normalize.Tokens(title).ToHashSet();
        var wantedArtist = Normalize.Tokens(artist).ToHashSet();
        var ranked = new List<(Track Track, double Score, int Offset)>();
        foreach (var track in tracks)
        {
            var titleWords = Normalize.Tokens(track.Title).ToHashSet();
            var shared = titleWords.Intersect(wantedTitle).Count();
            if (shared == 0) continue;
            var score = (double)shared / Math.Max(titleWords.Count, wantedTitle.Count);
            if (wantedArtist.Count > 0)
            {
                if (!Normalize.Tokens(track.ArtistLine).ToHashSet().Overlaps(wantedArtist)) continue;
                score += 1;
            }
            ranked.Add((track, score, ranked.Count));
        }
        return ranked.OrderByDescending(r => r.Score).ThenBy(r => r.Offset).Take(Math.Max(0, limit)).Select(r => r.Track).ToList();
    }

    public async Task<ImportedTrack?> EnrichAsync(string sourceService, string sourceId, CancellationToken cancellationToken = default)
    {
        lock (gate) enrichCalls++;
        await WorkAsync(cancellationToken).ConfigureAwait(false);
        return enrichments.TryGetValue($"{sourceService}:{sourceId}", out var extra) ? extra : null;
    }

    async Task WorkAsync(CancellationToken cancellationToken)
    {
        lock (gate)
        {
            inFlight++;
            maxInFlight = Math.Max(maxInFlight, inFlight);
        }
        try
        {
            if (delay > 0) await Task.Delay(TimeSpan.FromSeconds(delay), cancellationToken).ConfigureAwait(false);
        }
        finally
        {
            lock (gate) inFlight--;
        }
    }
}

/// <summary>
/// Toglie i doppioni dentro una raccolta lasciando l'ordine com'è: resta sempre il primo. Due brani sono lo stesso se
/// hanno lo stesso codice ISRC, lo stesso identificativo nel servizio di partenza, oppure stesso titolo e stesso primo
/// artista (confrontati senza maiuscole, accenti e code innocue) con durate a non più di due secondi.
/// </summary>
public static class ImportDeduplicator
{
    public const int DurationTolerance = 2000;

    public static (List<ImportedTrack> Kept, int Removed) Deduplicate(IReadOnlyList<ImportedTrack> tracks)
    {
        var kept = new List<ImportedTrack>(tracks.Count);
        var codes = new HashSet<string>(StringComparer.Ordinal);
        var sources = new HashSet<string>(StringComparer.Ordinal);
        var named = new Dictionary<string, List<int?>>(StringComparer.Ordinal);

        foreach (var track in tracks)
        {
            var code = ImportText.Isrc(track.Isrc);
            var source = track.SourceId is { } id && track.SourceService is { } service ? $"{service}:{id}" : null;
            var name = NameKey(track);
            var duplicate = (code is not null && codes.Contains(code)) || (source is not null && sources.Contains(source));
            if (!duplicate && named.TryGetValue(name, out var durations))
            {
                // senza durata da una delle due parti non c'è modo di distinguerli: valgono come uguali
                duplicate = durations.Any(other => track.DurationMs is not int a || other is not int b || Math.Abs(a - b) <= DurationTolerance);
            }
            if (duplicate) continue;
            kept.Add(track);
            if (code is not null) codes.Add(code);
            if (source is not null) sources.Add(source);
            if (!named.TryGetValue(name, out var list)) named[name] = list = [];
            list.Add(track.DurationMs);
        }
        return (kept, tracks.Count - kept.Count);
    }

    internal static string NameKey(ImportedTrack track)
    {
        var title = Normalize.Key(track.Title).NilIfEmpty() ?? track.Title.ToLowerInvariant();
        return title + "|" + Normalize.Fold(track.FirstArtist);
    }
}
