// Traduzione di Packages/PlayerImport/Sources/PlayerImport/Match/ImportMatcher.swift. In Swift è un actor; qui le mappe
// delle chiamate in corso stanno dietro un lucchetto, che non si tiene mai durante un'attesa.
using System.Threading.Channels;
using PlayerModels;

namespace PlayerImport;

/// <summary>Un confronto avviato: il progresso da ascoltare, il risultato da aspettare, e il modo di fermarlo.</summary>
public sealed class ImportRun
{
    readonly Task<IReadOnlyList<MatchedCollection>> task;
    readonly CancellationTokenSource stop;

    internal ImportRun(IAsyncEnumerable<ImportProgress> progress, Task<IReadOnlyList<MatchedCollection>> task, CancellationTokenSource stop)
    {
        Progress = progress; this.task = task; this.stop = stop;
    }

    /// <summary>Il progresso, in ordine; finisce quando finisce il confronto (anche se viene fermato).</summary>
    public IAsyncEnumerable<ImportProgress> Progress { get; }

    /// <summary>Le raccolte confrontate, nello stesso ordine. Lancia <see cref="OperationCanceledException"/> se è stato fermato.</summary>
    public Task<IReadOnlyList<MatchedCollection>> ResultAsync() => task;

    public void Cancel()
    {
        try { stop.Cancel(); }
        catch (ObjectDisposedException) { }
    }
}

/// <summary>
/// Cerca nel catalogo dell'app ogni brano importato.
///
/// Per ognuno: prima il codice ISRC; se manca, lo chiede al servizio di partenza; poi la ricerca per titolo e primo
/// artista, e infine per solo titolo. I candidati si pesano con <see cref="TrackMatcher"/>: sopra la soglia alta è lui,
/// fra le due soglie decide la persona, sotto non c'è. Un matcher vale per una sessione di importazione: le ricerche
/// uguali si fanno una volta sola.
/// </summary>
public sealed class ImportMatcher
{
    public sealed record Options
    {
        /// <summary>Quante ricerche al catalogo possono andare insieme.</summary>
        public int Concurrency { get; init; } = 4;
        /// <summary>Quanti candidati chiedere al catalogo per ogni ricerca.</summary>
        public int SearchLimit { get; init; } = 10;
        public bool RemoveDuplicates { get; init; } = true;
        /// <summary>Chiedere al servizio di partenza quello che manca (il codice ISRC) prima di cercare.</summary>
        public bool Enrich { get; init; } = true;
        public double Accept { get; init; } = TrackMatcher.Accept;
        public double Ask { get; init; } = TrackMatcher.Ask;
        /// <summary>
        /// Le attese, in secondi, prima di rifare una chiamata al catalogo andata male (troppe richieste, rete): una per
        /// ogni nuovo tentativo. Un catalogo che per un attimo dice di no non deve far finire un brano fra i mancanti.
        /// </summary>
        public IReadOnlyList<double> RetryDelays { get; init; } = [2, 6, 15];
        /// <summary>Come si aspetta: le prove lo cambiano per non aspettare davvero.</summary>
        public Func<double, CancellationToken, Task> Pause { get; init; } = (seconds, token) => Task.Delay(TimeSpan.FromSeconds(seconds), token);
    }

    readonly IImportCatalog catalog;
    readonly Options options;
    // le chiamate in corso o già finite, per chiave: chi arriva dopo aspetta la stessa
    readonly object gate = new();
    readonly Dictionary<string, Task<Track?>> isrcLookups = new(StringComparer.Ordinal);
    readonly Dictionary<string, Task<IReadOnlyList<Track>>> searches = new(StringComparer.Ordinal);
    readonly Dictionary<string, Task<ImportedTrack?>> enrichments = new(StringComparer.Ordinal);

    public ImportMatcher(IImportCatalog catalog, Options? options = null)
    {
        this.catalog = catalog; this.options = options ?? new Options();
    }

    // MARK: Avviare

    /// <summary>Avvia il confronto di tutte le raccolte e torna subito: il progresso arriva dal flusso.</summary>
    public ImportRun Start(ImportBundle bundle, CancellationToken cancellationToken = default)
    {
        var channel = Channel.CreateUnbounded<ImportProgress>(new UnboundedChannelOptions { SingleReader = true, SingleWriter = true });
        var stop = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        var collections = bundle.Collections.ToList();
        var task = Task.Run(async () =>
        {
            try
            {
                return await MatchAsync(collections, p => channel.Writer.TryWrite(p), stop.Token).ConfigureAwait(false);
            }
            finally
            {
                channel.Writer.TryComplete();
            }
        }, CancellationToken.None);
        return new ImportRun(channel.Reader.ReadAllAsync(), task, stop);
    }

    public async Task<MatchedCollection> MatchAsync(ImportedCollection collection, Action<ImportProgress>? progress = null,
        CancellationToken cancellationToken = default) =>
        (await MatchAsync([collection], progress, cancellationToken).ConfigureAwait(false))[0];

    /// <summary>
    /// Confronta più raccolte; il progresso conta i brani di tutte insieme e arriva in ordine, ma da un filo qualunque:
    /// chi lo mostra lo riporta da sé sul filo dell'interfaccia.
    /// </summary>
    public async Task<IReadOnlyList<MatchedCollection>> MatchAsync(IReadOnlyList<ImportedCollection> collections, Action<ImportProgress>? progress = null,
        CancellationToken cancellationToken = default)
    {
        // prima i doppioni, così il totale è quello vero
        var prepared = collections.Select(c => options.RemoveDuplicates ? ImportDeduplicator.Deduplicate(c.Items) : (c.Items.ToList(), 0)).ToList();
        var total = prepared.Sum(p => p.Item1.Count);
        var done = 0;
        var result = new List<MatchedCollection>();

        for (var c = 0; c < collections.Count; c++)
        {
            var tracks = prepared[c].Item1;
            var outcomes = new (ImportedTrack Track, MatchOutcome Outcome)?[tracks.Count];
            using var group = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
            var running = new List<Task<(int Index, ImportedTrack Enriched, MatchOutcome Outcome)>>();
            Task<(int, ImportedTrack, MatchOutcome)> Launch(int index) => Task.Run(async () =>
            {
                var (enriched, outcome) = await OutcomeAsync(tracks[index], group.Token).ConfigureAwait(false);
                return (index, enriched, outcome);
            }, CancellationToken.None);

            var next = 0;
            // una finestra che scorre: mai più di «Concurrency» brani in lavorazione
            while (next < Math.Min(Math.Max(1, options.Concurrency), tracks.Count)) running.Add(Launch(next++));
            if (tracks.Count > 0) progress?.Invoke(new ImportProgress(done, total, tracks[0].Title));
            try
            {
                while (running.Count > 0)
                {
                    var finished = await Task.WhenAny(running).ConfigureAwait(false);
                    running.Remove(finished);
                    var (index, enriched, outcome) = await finished.ConfigureAwait(false);
                    outcomes[index] = (enriched, outcome);
                    done++;
                    var current = tracks[index].Title;
                    if (next < tracks.Count)
                    {
                        current = tracks[next].Title;
                        running.Add(Launch(next++));
                    }
                    progress?.Invoke(new ImportProgress(done, total, current));
                }
            }
            catch
            {
                // come un gruppo di compiti Swift: chi resta si ferma, e si aspetta che si sia fermato
                group.Cancel();
                try { await Task.WhenAll(running).ConfigureAwait(false); }
                catch { /* già fermati */ }
                throw;
            }
            result.Add(Assemble(collections[c], outcomes.OfType<(ImportedTrack, MatchOutcome)>().ToList(), prepared[c].Item2));
        }
        return result;
    }

    /// <summary>
    /// Riprova i brani ancora senza corrispondente (non quelli su cui la persona ha già deciso), per esempio quando il
    /// catalogo è cresciuto o era irraggiungibile. L'ordine non cambia. Torna una copia: l'originale resta com'era.
    /// </summary>
    public async Task<MatchedCollection> RematchAsync(MatchedCollection collection, CancellationToken cancellationToken = default)
    {
        var updated = collection.Copy();
        for (var index = 0; index < updated.Items.Count; index++)
        {
            var item = updated.Items[index];
            if (item.IsMatched || item.ChosenByPerson) continue;
            var (enriched, outcome) = await OutcomeAsync(item.Imported, cancellationToken).ConfigureAwait(false);
            updated.Items[index] = item with
            {
                Imported = enriched,
                Outcome = outcome,
                Track = outcome is MatchOutcome.Matched matched ? matched.Track : enriched.Snapshot(),
            };
        }
        return updated;
    }

    // MARK: Un brano

    async Task<(ImportedTrack, MatchOutcome)> OutcomeAsync(ImportedTrack original, CancellationToken cancellationToken)
    {
        cancellationToken.ThrowIfCancellationRequested();
        var track = original;
        if (track.Title.Trimmed().Length == 0) return (track, new MatchOutcome.Missing(MissingReason.NoTitle));

        // 1. il codice ISRC: se il catalogo lo conosce, è lui senza discussioni
        if (ImportText.Isrc(track.Isrc) is null && options.Enrich && track.SourceService is { } service && track.SourceId is { } id)
        {
            try
            {
                if (await EnrichmentAsync(service, id, cancellationToken).ConfigureAwait(false) is { } extra)
                    track = track with { Isrc = track.Isrc ?? extra.Isrc, DurationMs = track.DurationMs ?? extra.DurationMs, Album = track.Album ?? extra.Album };
            }
            catch
            {
                // quello che il servizio non sa dire non ferma la ricerca
            }
            cancellationToken.ThrowIfCancellationRequested();
        }
        if (ImportText.Isrc(track.Isrc) is { } code)
        {
            try
            {
                if (await LookupAsync(code, cancellationToken).ConfigureAwait(false) is { } hit) return (track, new MatchOutcome.Matched(hit, 1));
            }
            catch
            {
                // si passa alla ricerca
            }
            cancellationToken.ThrowIfCancellationRequested();
        }

        // 2. la ricerca: titolo ripulito e primo artista, poi solo il titolo
        var wanted = new TrackMatcher.Candidate(track.Title, track.Artist, track.Album, track.DurationMs, ImportText.Isrc(track.Isrc));
        var title = Normalize.CleanTitle(track.Title).NilIfEmpty() ?? track.Title;
        var artist = track.FirstArtist.Trimmed();
        string? failure = null;
        var candidates = new List<Track>();
        try
        {
            candidates = (await SearchAsync(title, artist, cancellationToken).ConfigureAwait(false)).ToList();
        }
        catch (Exception e)
        {
            cancellationToken.ThrowIfCancellationRequested();
            failure = e.Message;
        }
        var scored = Score(candidates, wanted);
        if ((scored.FirstOrDefault()?.Score ?? 0) < options.Accept && artist.Length > 0)
        {
            try
            {
                var known = candidates.Select(t => t.Key).ToHashSet(StringComparer.Ordinal);
                candidates.AddRange((await SearchAsync(title, "", cancellationToken).ConfigureAwait(false)).Where(t => !known.Contains(t.Key)));
                scored = Score(candidates, wanted);
            }
            catch (Exception e)
            {
                cancellationToken.ThrowIfCancellationRequested();
                failure ??= e.Message;
            }
        }

        if (scored.Count == 0)
            return (track, new MatchOutcome.Missing(failure is null ? MissingReason.NoResults : new MissingReason.LookupFailed(failure)));
        var best = scored[0];
        if (best.Score >= options.Accept) return (track, new MatchOutcome.Matched(best.Track, best.Score));
        // senza artista il punteggio non può salire: si lascia scegliere alla persona fra i titoli uguali
        var titleOnly = artist.Length == 0 && best.Score >= 0.45;
        if (best.Score >= options.Ask || titleOnly)
        {
            var floor = titleOnly ? 0.45 : 0.4;
            var shortlist = scored.Take(3).Where((s, offset) => offset == 0 || s.Score >= floor).ToList();
            return (track, new MatchOutcome.Uncertain(shortlist));
        }
        // la ricerca giusta (titolo e artista) non ha risposto: un candidato scarso del solo titolo non dice che il brano
        // manca, dice che non si è potuto controllare
        if (failure is not null) return (track, new MatchOutcome.Missing(new MissingReason.LookupFailed(failure)));
        return (track, new MatchOutcome.Missing(new MissingReason.LowScore(best.Score)));
    }

    /// <summary>I candidati col loro punteggio, dal più simile; a parità resta l'ordine del catalogo.</summary>
    static List<ScoredTrack> Score(List<Track> candidates, TrackMatcher.Candidate wanted) =>
        candidates.Select((track, offset) => (Offset: offset, Scored: new ScoredTrack(track, TrackMatcher.Score(wanted, TrackMatcher.Candidate.From(track)))))
            .OrderByDescending(s => s.Scored.Score).ThenBy(s => s.Offset).Select(s => s.Scored).ToList();

    // MARK: Chiamate al catalogo, una sola per chiave

    /// <summary>
    /// La chiamata condivisa per una chiave: la prima la fa partire, le altre la aspettano. Una chiamata fallita si
    /// toglie dalla mappa, così la volta dopo si riprova.
    /// </summary>
    async Task<T> SharedAsync<T>(Dictionary<string, Task<T>> calls, string key, Func<Task<T>> start, CancellationToken cancellationToken)
    {
        Task<T> task;
        lock (gate)
        {
            if (!calls.TryGetValue(key, out task!))
            {
                task = Task.Run(start, CancellationToken.None);
                calls[key] = task;
                task.ContinueWith(t =>
                {
                    lock (gate) if (calls.TryGetValue(key, out var same) && same == t) calls.Remove(key);
                }, CancellationToken.None, TaskContinuationOptions.NotOnRanToCompletion, TaskScheduler.Default);
            }
        }
        return await task.WaitAsync(cancellationToken).ConfigureAwait(false);
    }

    /// <summary>Una chiamata al catalogo, rifatta dopo le attese di <c>RetryDelays</c> finché riesce. Fermarsi resta fermarsi.</summary>
    async Task<T> RetryingAsync<T>(Func<Task<T>> call, CancellationToken cancellationToken)
    {
        for (var attempt = 0; ; attempt++)
        {
            try { return await call().ConfigureAwait(false); }
            catch (Exception e) when (e is not OperationCanceledException && !cancellationToken.IsCancellationRequested && attempt < options.RetryDelays.Count)
            {
                // il catalogo può dire quanto aspettare: non meno di quello
                var wait = options.RetryDelays[attempt];
                if (e is ImportException { Error: ImportError.RateLimited { RetryAfter: double after } }) wait = Math.Max(wait, Math.Min(after, 60));
                await options.Pause(wait, cancellationToken).ConfigureAwait(false);
            }
        }
    }

    Task<Track?> LookupAsync(string code, CancellationToken cancellationToken) =>
        SharedAsync(isrcLookups, code, () => RetryingAsync(() => catalog.TrackAsync(code, cancellationToken), cancellationToken), cancellationToken);

    Task<IReadOnlyList<Track>> SearchAsync(string title, string artist, CancellationToken cancellationToken)
    {
        var key = Normalize.Fold(title) + "|" + Normalize.Fold(artist) + "|" + title.ToLowerInvariant();
        return SharedAsync(searches, key, () => RetryingAsync(() => catalog.SearchAsync(title, artist, options.SearchLimit, cancellationToken), cancellationToken),
            cancellationToken);
    }

    Task<ImportedTrack?> EnrichmentAsync(string service, string id, CancellationToken cancellationToken) =>
        SharedAsync(enrichments, service + ":" + id, () => RetryingAsync(() => catalog.EnrichAsync(service, id, cancellationToken), cancellationToken),
            cancellationToken);

    // MARK: Comporre

    MatchedCollection Assemble(ImportedCollection collection, List<(ImportedTrack Imported, MatchOutcome Outcome)> outcomes, int removedBefore)
    {
        var items = new List<MatchedItem>();
        var keys = new HashSet<string>(StringComparer.Ordinal);
        var removed = removedBefore;
        foreach (var (imported, outcome) in outcomes)
        {
            Track track;
            if (outcome is MatchOutcome.Matched matched)
            {
                // due voci diverse nella sorgente che nel catalogo sono lo stesso brano
                if (options.RemoveDuplicates && !keys.Add(matched.Track.Key)) { removed++; continue; }
                track = matched.Track;
            }
            else
            {
                track = imported.Snapshot();
            }
            items.Add(new MatchedItem { Id = items.Count, Imported = imported, Outcome = outcome, Track = track });
        }
        return new MatchedCollection
        {
            Name = collection.Name, Kind = collection.Kind, Description = collection.Description, Origin = collection.Origin,
            Completeness = collection.Completeness, SourceUrl = collection.SourceUrl, Items = items, Albums = collection.Albums,
            Artists = collection.Artists, DuplicatesRemoved = removed,
        };
    }
}
