// Traduzione di Packages/PlayerCore/Sources/PlayerCore/Discovery/Discovery.swift.
using PlayerModels;

namespace PlayerCore;

/// <summary>
/// Chi trova musica nuova: la radio di un brano (dopo questo, quest'altro), i brani «perché ascolti X», gli artisti
/// vicini, la scelta fatta sui gusti.
///
/// Parla solo col catalogo (richieste pubbliche, dal computer) e non ricorda niente di chi ascolta: cosa evitare e cosa
/// piace glielo dice chi lo chiama. Tiene a mente per un'ora le risposte del catalogo, così una domanda ripetuta non
/// costa una richiesta nuova, e per ogni domanda spende al massimo qualche richiesta.
///
/// La regola che conta: <b>non rimette mai un brano che è in <c>avoiding</c></b>. Il confronto è per canzone
/// (<see cref="SongIdentity"/>), non per codice: la stessa canzone in un'altra edizione conta come già suonata.
/// </summary>
public sealed class Discovery
{
    readonly ICatalogProvider catalog;
    readonly TimeSpan ttl;
    readonly IRandomNumberGenerator generator;
    readonly object gate = new();

    sealed record Stamped<T>(DateTimeOffset At, T Value);
    readonly Dictionary<string, Stamped<IReadOnlyList<Artist>>> relatedCache = new();
    readonly Dictionary<string, Stamped<IReadOnlyList<Track>>> topCache = new();
    readonly Dictionary<string, Stamped<IReadOnlyList<Track>>> radioCache = new();
    Stamped<IReadOnlyList<Track>>? chartCache;
    /// <summary>Nome piegato → identificativo dell'artista nel catalogo (vuoto: cercato e non trovato).</summary>
    readonly Dictionary<string, string> idCache = new();

    /// <summary>Quante richieste al catalogo spende una domanda, al massimo.</summary>
    sealed class Budget(int left)
    {
        int left = left;

        public bool Take()
        {
            if (left <= 0) return false;
            left--;
            return true;
        }
    }

    /// <param name="ttl">Per quanto tenere a mente le risposte del catalogo; di serie un'ora.</param>
    /// <param name="seed">Per le prove, perché l'ordine casuale sia sempre lo stesso.</param>
    public Discovery(ICatalogProvider catalog, TimeSpan? ttl = null, ulong? seed = null)
    {
        this.catalog = catalog;
        this.ttl = ttl ?? TimeSpan.FromHours(1);
        generator = new SplitMix64(seed ?? SystemRandomNumberGenerator.Shared.Next());
    }

    List<T> Shuffled<T>(IEnumerable<T> items)
    {
        lock (gate) return generator.Shuffled(items);
    }

    // Radio

    /// <summary>
    /// Altri brani con cui andare avanti dopo <paramref name="seed"/>: della stessa aria, di artisti vicini, qualcuno dai
    /// gusti di chi ascolta. Mai uno in <paramref name="avoiding"/> (chiavi di <see cref="SongIdentity"/>), mai lo stesso
    /// artista due volte di fila, e gli artisti in <paramref name="recentArtists"/> (chiavi di
    /// <see cref="SongIdentity.ArtistKey"/>) solo se non c'è altro. Torna meno di <paramref name="count"/> brani, o
    /// nessuno, solo se il catalogo non risponde o è finito tutto.
    /// </summary>
    public async Task<IReadOnlyList<Track>> MoreAsync(Track seed, IReadOnlySet<string> avoiding, int count, IReadOnlyList<ArtistRef>? taste = null,
        IReadOnlySet<string>? recentArtists = null, CancellationToken cancellationToken = default)
    {
        if (count <= 0) return [];
        var recent = recentArtists ?? new HashSet<string>();
        var budget = new Budget(18);
        var avoid = new HashSet<string>(avoiding) { SongIdentity.Key(seed) };

        var main = new List<Track>();
        string? seedId = null;
        if (seed.Artists.Count > 0) seedId = await UsableIdAsync(seed.Artists[0], budget, cancellationToken).ConfigureAwait(false);
        if (seedId is not null)
        {
            main.AddRange(await RadioAsync(seedId, budget, cancellationToken).ConfigureAwait(false));
            // qualche artista vicino, per non dipendere solo dalla radio
            var near = Shuffled(await RelatedAsync(seedId, budget, cancellationToken).ConfigureAwait(false));
            foreach (var artist in near.Take(4)) main.AddRange((await TopAsync(artist.Id, budget, cancellationToken).ConfigureAwait(false)).Take(4));
        }

        // un po' dei gusti di chi ascolta, perché la radio non si allontani troppo da quello che gli piace
        var extra = new List<Track>();
        var seedArtist = SongIdentity.ArtistKey(seed);
        foreach (var reference in Shuffled(taste ?? []).Take(2))
        {
            if (Normalize.Fold(Normalize.FirstArtist(reference.Name)) == seedArtist) continue;
            if (await UsableIdAsync(reference, budget, cancellationToken).ConfigureAwait(false) is { } id)
                extra.AddRange((await RadioAsync(id, budget, cancellationToken).ConfigureAwait(false)).Take(20));
        }

        var pool = Weave(main, extra, 4);
        var picked = Select(pool, avoid, recent, count);

        // non basta: si allarga agli artisti dei vicini
        if (picked.Count < count && seedId is not null)
        {
            foreach (var artist in Shuffled(await RelatedAsync(seedId, budget, cancellationToken).ConfigureAwait(false)).Take(3))
            {
                foreach (var next in Shuffled(await RelatedAsync(artist.Id, budget, cancellationToken).ConfigureAwait(false)).Take(3))
                    pool.AddRange((await TopAsync(next.Id, budget, cancellationToken).ConfigureAwait(false)).Take(5));
            }
            picked = Select(pool, avoid, recent, count);
        }
        // ancora poco: le classifiche del momento
        if (picked.Count < count)
        {
            pool.AddRange(await ChartTracksAsync(budget, cancellationToken).ConfigureAwait(false));
            picked = Select(pool, avoid, recent, count);
        }
        return Spread(picked);
    }

    // Per la Home

    /// <summary>«Perché ascolti X»: brani di artisti vicini a lui, uno o due per artista, mai di X stesso.</summary>
    public async Task<IReadOnlyList<Track>> BecauseYouListenAsync(ArtistRef reference, IReadOnlySet<string>? avoiding = null, int count = 12,
        CancellationToken cancellationToken = default)
    {
        var budget = new Budget(10);
        if (await UsableIdAsync(reference, budget, cancellationToken).ConfigureAwait(false) is not { } id) return [];
        // niente brani dell'artista stesso: sono già «suoi»
        var own = SongIdentity.ArtistKey(new Track { Key = "", Title = "", Artists = [reference] });
        var pool = new List<Track>();
        foreach (var artist in (await RelatedAsync(id, budget, cancellationToken).ConfigureAwait(false)).Take(8))
        {
            if (Normalize.Fold(Normalize.FirstArtist(artist.Name)) == own) continue;
            pool.AddRange((await TopAsync(artist.Id, budget, cancellationToken).ConfigureAwait(false)).Take(3));
        }
        return Spread(Select(pool, avoiding ?? new HashSet<string>(), new HashSet<string>(), count));
    }

    /// <summary>Una scelta sui gusti: la radio dei primi artisti, mescolata un artista alla volta.</summary>
    public async Task<IReadOnlyList<Track>> MixAsync(IReadOnlyList<ArtistRef> taste, IReadOnlySet<string>? avoiding = null, int count = 16,
        CancellationToken cancellationToken = default)
    {
        var budget = new Budget(8);
        var lists = new List<IReadOnlyList<Track>>();
        foreach (var reference in taste.Take(4))
        {
            if (await UsableIdAsync(reference, budget, cancellationToken).ConfigureAwait(false) is { } id)
                lists.Add((await RadioAsync(id, budget, cancellationToken).ConfigureAwait(false)).Take(12).ToList());
        }
        return Spread(Select(RoundRobin(lists), avoiding ?? new HashSet<string>(), new HashSet<string>(), count));
    }

    /// <summary>Artisti vicini a quelli dati, che chi ascolta non ha già (<paramref name="excluding"/>: identificativi e nomi piegati).</summary>
    public async Task<IReadOnlyList<Artist>> SimilarArtistsAsync(IReadOnlyList<ArtistRef> refs, IReadOnlySet<string>? excluding = null, int count = 12,
        CancellationToken cancellationToken = default)
    {
        var budget = new Budget(8);
        var lists = new List<IReadOnlyList<Artist>>();
        foreach (var reference in refs.Take(4))
        {
            if (await UsableIdAsync(reference, budget, cancellationToken).ConfigureAwait(false) is { } id)
                lists.Add(await RelatedAsync(id, budget, cancellationToken).ConfigureAwait(false));
        }
        var seen = new HashSet<string>(excluding ?? new HashSet<string>());
        var out_ = new List<Artist>();
        var round = 0;
        while (out_.Count < count && lists.Any(l => round < l.Count))
        {
            foreach (var list in lists)
            {
                if (round >= list.Count || out_.Count >= count) continue;
                var artist = list[round];
                var name = Normalize.Fold(artist.Name);
                if (seen.Contains(artist.Id) || seen.Contains(name)) continue;
                seen.Add(artist.Id); seen.Add(name);
                out_.Add(artist);
            }
            round++;
        }
        return out_;
    }

    /// <summary>I generi di un album, per sapere di che genere è quello che si ascolta.</summary>
    public async Task<IReadOnlyList<Genre>> GenresOfAlbumAsync(string id, CancellationToken cancellationToken = default)
    {
        try { return await catalog.GenresOfAlbumAsync(id, cancellationToken).ConfigureAwait(false); }
        catch (Exception) when (!cancellationToken.IsCancellationRequested) { return []; }
    }

    // Catalogo, con memoria

    bool Fresh<T>(Stamped<T>? hit) => hit is not null && DateTimeOffset.UtcNow - hit.At < ttl;

    async Task<T?> AskAsync<T>(Func<Task<T>> work, CancellationToken ct) where T : class
    {
        try { return await work().ConfigureAwait(false); }
        catch (Exception) when (!ct.IsCancellationRequested) { return null; }
    }

    async Task<IReadOnlyList<Artist>> RelatedAsync(string id, Budget budget, CancellationToken ct)
    {
        lock (gate) if (relatedCache.TryGetValue(id, out var hit) && Fresh(hit)) return hit.Value;
        if (!budget.Take() || await AskAsync(() => catalog.RelatedArtistsAsync(id, ct), ct).ConfigureAwait(false) is not { } value) return [];
        lock (gate) relatedCache[id] = new(DateTimeOffset.UtcNow, value);
        return value;
    }

    /// <summary>I brani più ascoltati di un artista (dieci).</summary>
    async Task<IReadOnlyList<Track>> TopAsync(string id, Budget budget, CancellationToken ct)
    {
        lock (gate) if (topCache.TryGetValue(id, out var hit) && Fresh(hit)) return hit.Value;
        if (!budget.Take() || await AskAsync(() => catalog.ArtistTopTracksAsync(id, 10, ct), ct).ConfigureAwait(false) is not { } value) return [];
        lock (gate) topCache[id] = new(DateTimeOffset.UtcNow, value);
        return value;
    }

    /// <summary>La radio di un artista (quaranta brani).</summary>
    async Task<IReadOnlyList<Track>> RadioAsync(string id, Budget budget, CancellationToken ct)
    {
        lock (gate) if (radioCache.TryGetValue(id, out var hit) && Fresh(hit)) return hit.Value;
        if (!budget.Take() || await AskAsync(() => catalog.ArtistRadioAsync(id, 40, ct), ct).ConfigureAwait(false) is not { } value) return [];
        lock (gate) radioCache[id] = new(DateTimeOffset.UtcNow, value);
        return value;
    }

    async Task<IReadOnlyList<Track>> ChartTracksAsync(Budget budget, CancellationToken ct)
    {
        lock (gate) if (Fresh(chartCache)) return generator.Shuffled(chartCache!.Value);
        if (!budget.Take() || await AskAsync(() => catalog.ChartsAsync(ct), ct).ConfigureAwait(false) is not { } charts) return [];
        lock (gate)
        {
            chartCache = new(DateTimeOffset.UtcNow, charts.Tracks);
            return generator.Shuffled(charts.Tracks);
        }
    }

    /// <summary>
    /// L'identificativo che il catalogo capisce per un artista: quello che porta, se è del suo catalogo, se no si cerca
    /// per nome. Solo un nome uguale vale: meglio nessun artista che un omonimo.
    /// </summary>
    async Task<string?> UsableIdAsync(ArtistRef reference, Budget budget, CancellationToken ct)
    {
        if (reference.Id is { } own && own.StartsWith(catalog.IdPrefix + ":", StringComparison.Ordinal)) return own;
        var name = Normalize.FirstArtist(reference.Name);
        var key = Normalize.Fold(name);
        if (key.Length == 0) return null;
        lock (gate) if (idCache.TryGetValue(key, out var hit)) return hit.Length == 0 ? null : hit;
        if (!budget.Take() || await AskAsync(() => catalog.SearchAsync(name, 5, ct), ct).ConfigureAwait(false) is not { } found) return null;
        var match = found.Artists.FirstOrDefault(a => Normalize.Fold(a.Name) == key);
        lock (gate) idCache[key] = match?.Id ?? "";
        return match?.Id;
    }

    // Scelta (senza rete: si prova da sola)

    /// <summary>
    /// Dal mucchio sceglie fino a <paramref name="count"/> brani nuovi, nell'ordine in cui vengono, con più giri sempre
    /// più larghi: prima un brano per artista e niente artisti recenti, poi due, poi anche i recenti, infine tre. Un
    /// brano la cui canzone è in <paramref name="avoiding"/> (o già scelta) non passa mai, in nessun giro.
    /// </summary>
    internal static List<Track> Select(IReadOnlyList<Track> pool, IReadOnlySet<string> avoiding, IReadOnlySet<string> recent, int count)
    {
        var seen = new HashSet<string>(avoiding);
        var out_ = new List<Track>();
        var perArtist = new Dictionary<string, int>();
        (int Cap, bool HonorRecent)[] passes = [(1, true), (2, true), (2, false), (3, false)];
        foreach (var pass in passes)
        {
            foreach (var track in pool)
            {
                if (out_.Count >= count) break;
                var identity = SongIdentity.Key(track);
                if (seen.Contains(identity)) continue;
                var artist = SongIdentity.ArtistKey(track);
                if (pass.HonorRecent && recent.Contains(artist)) continue;
                if (perArtist.GetValueOrDefault(artist) >= pass.Cap) continue;
                seen.Add(identity);
                perArtist[artist] = perArtist.GetValueOrDefault(artist) + 1;
                out_.Add(track);
            }
        }
        return out_;
    }

    /// <summary>Riordina perché lo stesso artista non stia mai due volte di fila, quando si può evitare.</summary>
    internal static List<Track> Spread(IReadOnlyList<Track> tracks)
    {
        var out_ = tracks.ToList();
        if (out_.Count <= 2) return out_;
        for (var i = 1; i < out_.Count; i++)
        {
            if (SongIdentity.ArtistKey(out_[i]) != SongIdentity.ArtistKey(out_[i - 1])) continue;
            var before = SongIdentity.ArtistKey(out_[i - 1]);
            for (var j = i + 1; j < out_.Count; j++)
            {
                if (SongIdentity.ArtistKey(out_[j]) == before) continue;
                (out_[i], out_[j]) = (out_[j], out_[i]);
                break;
            }
        }
        return out_;
    }

    /// <summary>Una voce di <paramref name="extra"/> ogni <paramref name="every"/> di <paramref name="main"/>.</summary>
    internal static List<Track> Weave(IReadOnlyList<Track> main, IReadOnlyList<Track> extra, int every)
    {
        if (extra.Count == 0) return main.ToList();
        var out_ = new List<Track>();
        var more = new Queue<Track>(extra);
        for (var position = 0; position < main.Count; position++)
        {
            out_.Add(main[position]);
            if ((position + 1) % every == 0 && more.Count > 0) out_.Add(more.Dequeue());
        }
        out_.AddRange(more);
        return out_;
    }

    /// <summary>Una voce da ogni elenco, a turno.</summary>
    internal static List<Track> RoundRobin(IReadOnlyList<IReadOnlyList<Track>> lists)
    {
        var out_ = new List<Track>();
        var round = 0;
        while (lists.Any(l => round < l.Count))
        {
            foreach (var list in lists) if (round < list.Count) out_.Add(list[round]);
            round++;
        }
        return out_;
    }
}
