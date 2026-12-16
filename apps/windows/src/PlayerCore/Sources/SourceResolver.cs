// Traduzione di Packages/PlayerCore/Sources/PlayerCore/Sources/SourceResolver.swift.
using System.Text.Json;
using System.Text.Json.Serialization;
using PlayerModels;

namespace PlayerCore;

/// <summary>
/// Trova l'audio di un brano chiedendo alle sorgenti accese, nell'ordine scelto dall'utente.
/// <list type="bullet">
/// <item>Ogni sorgente ha un tempo massimo (sei secondi di serie): una lenta non ferma le altre.</item>
/// <item>Chi ha risposto si ricorda su disco per trenta giorni (chiave del brano → sorgente e suo riferimento), così la
/// volta dopo si va dritti lì. Un «non ce l'ho» si ricorda per sei ore; un errore o un ritardo solo per due minuti
/// e solo in memoria, perché di solito è la rete, non la sorgente.</item>
/// <item>Le sorgenti di sole anteprime vanno sempre in fondo, qualunque ordine si scelga, e la risposta lo dice.</item>
/// </list>
/// Le sorgenti si registrano anche da fuori di questo modulo: qualunque tipo che rispetta <see cref="IPlaybackSource"/>.
/// </summary>
public sealed class SourceResolver
{
    /// <summary>Le scelte dell'utente, da salvare dove l'app tiene le sue impostazioni.</summary>
    /// <param name="Order">Gli identificativi delle sorgenti, nell'ordine in cui chiedere.</param>
    /// <param name="Disabled">Le sorgenti spente.</param>
    public sealed record Settings(
        [property: JsonPropertyName("order")] IReadOnlyList<string> Order,
        [property: JsonPropertyName("disabled"), JsonConverter(typeof(TextSetConverter))] IReadOnlySet<string> Disabled)
    {
        public Settings() : this([], new HashSet<string>()) { }

        public bool Equals(Settings? other) => other is not null && Order.SequenceEqual(other.Order) && Disabled.SetEquals(other.Disabled);
        public override int GetHashCode() => HashCode.Combine(Order.Count, Disabled.Count);
    }

    /// <summary>Un insieme di testi in JSON: un elenco, come un <c>Set</c> del Swift. Da solo il lettore JSON non sa riempire un <c>IReadOnlySet</c>.</summary>
    internal sealed class TextSetConverter : JsonConverter<IReadOnlySet<string>>
    {
        public override IReadOnlySet<string> Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options) =>
            JsonSerializer.Deserialize<HashSet<string>>(ref reader, options) ?? throw new JsonException("The set is null.");

        public override void Write(Utf8JsonWriter writer, IReadOnlySet<string> value, JsonSerializerOptions options)
        {
            writer.WriteStartArray();
            foreach (var text in value) writer.WriteStringValue(text);
            writer.WriteEndArray();
        }
    }

    public sealed record SourceInfo(string Id, string DisplayName, bool IsEnabled, bool IsPreviewOnly);

    public enum Outcome
    {
        Found,
        NotFound,
        TimedOut,
        Failed,
        /// <summary>Non chiesta: aveva già detto di no, o aveva appena dato errore.</summary>
        Skipped,
    }

    public sealed record Attempt(string SourceId, Outcome Outcome);

    public sealed record Resolution
    {
        /// <summary>L'audio, o <c>null</c> se nessuna sorgente ce l'ha.</summary>
        public Playable? Playable { get; init; }
        /// <summary>Chi ha risposto.</summary>
        public string? SourceId { get; init; }
        public string? SourceName { get; init; }
        /// <summary>Vero se è solo un'anteprima: chi mostra lo deve dire.</summary>
        public bool IsPreview { get; init; }
        /// <summary>Vero se si è andati dritti alla sorgente ricordata.</summary>
        public bool FromMemory { get; init; }
        /// <summary>Le sorgenti provate, in ordine, e com'è andata con ognuna.</summary>
        public IReadOnlyList<Attempt> Attempts { get; init; } = [];

        public bool Equals(Resolution? other) =>
            other is not null && Equals(Playable, other.Playable) && SourceId == other.SourceId && SourceName == other.SourceName &&
            IsPreview == other.IsPreview && FromMemory == other.FromMemory && Attempts.SequenceEqual(other.Attempts);

        public override int GetHashCode() => HashCode.Combine(SourceId, IsPreview, FromMemory, Attempts.Count);
    }

    internal sealed class Memory
    {
        internal sealed class Success
        {
            [JsonPropertyName("source")] public string Source { get; set; } = "";
            [JsonPropertyName("reference")] public string? Reference { get; set; }
            [JsonPropertyName("savedAt"), JsonConverter(typeof(UnixSecondsConverter))] public DateTimeOffset SavedAt { get; set; }
        }

        [JsonPropertyName("schema")] public int Schema { get; set; } = 1;
        [JsonPropertyName("successes")] public Dictionary<string, Success> Successes { get; set; } = new();
        /// <summary>Chiave del brano → sorgente → quando ha detto di no (secondi dal 1970).</summary>
        [JsonPropertyName("misses")] public Dictionary<string, Dictionary<string, double>> Misses { get; set; } = new();
    }

    public static readonly TimeSpan SuccessLifetime = TimeSpan.FromDays(30);
    public static readonly TimeSpan MissLifetime = TimeSpan.FromHours(6);
    internal static readonly TimeSpan ErrorLifetime = TimeSpan.FromSeconds(120);
    internal const int MemoryLimit = 5000;

    readonly object gate = new();
    readonly List<IPlaybackSource> sources;
    HashSet<string> disabled = new();
    readonly double timeout;
    readonly IReadOnlyDictionary<string, double> timeouts;
    readonly string? file;
    readonly Func<DateTimeOffset> now;
    readonly Sleeper sleep;
    readonly Memory memory;
    readonly Dictionary<string, DateTimeOffset> errors = new();
    readonly Dictionary<string, Task<Resolution>> running = new();

    /// <param name="sources">Le sorgenti, nell'ordine in cui chiedere.</param>
    /// <param name="cacheDirectory">Dove ricordare chi ha risposto; senza, si ricorda solo finché l'app è aperta.</param>
    /// <param name="timeout">Il tempo massimo per ogni sorgente, in secondi.</param>
    /// <param name="timeouts">
    /// Tempi diversi per alcune sorgenti (per identificativo): una che la prima volta deve aprire una pagina, per
    /// esempio, ha bisogno di più tempo delle altre.
    /// </param>
    public SourceResolver(IEnumerable<IPlaybackSource>? sources = null, string? cacheDirectory = null, double timeout = 6,
        IReadOnlyDictionary<string, double>? timeouts = null, Func<DateTimeOffset>? now = null, Sleeper? sleep = null)
    {
        this.sources = sources?.ToList() ?? [];
        this.timeout = timeout;
        this.timeouts = timeouts ?? new Dictionary<string, double>();
        this.now = now ?? (() => DateTimeOffset.UtcNow);
        this.sleep = sleep ?? Pause.Sleep;
        file = cacheDirectory is null ? null : Path.Combine(cacheDirectory, "sources-memory.json");
        var saved = file is null ? null : DiskJson.Read<Memory>(file);
        memory = saved?.Schema == 1 ? saved : new Memory();
    }

    // Le sorgenti

    /// <summary>Aggiunge una sorgente in fondo (o al posto dato). Una con lo stesso <c>Id</c> prende il posto di quella di prima.</summary>
    public void Register(IPlaybackSource source, int? index = null)
    {
        lock (gate)
        {
            var existing = sources.FindIndex(s => s.Id == source.Id);
            if (existing >= 0) sources[existing] = source;
            else if (index is int i && i >= 0 && i < sources.Count) sources.Insert(i, source);
            else sources.Add(source);
        }
    }

    public void Unregister(string id)
    {
        lock (gate) sources.RemoveAll(s => s.Id == id);
    }

    public void SetEnabled(bool enabled, string id)
    {
        lock (gate)
        {
            if (enabled) disabled.Remove(id); else disabled.Add(id);
        }
    }

    /// <summary>Mette le sorgenti nell'ordine dato; quelle non nominate restano in fondo, nell'ordine che avevano.</summary>
    public void SetOrder(IReadOnlyList<string> ids)
    {
        lock (gate)
        {
            var named = ids.Select(id => sources.FirstOrDefault(s => s.Id == id)).OfType<IPlaybackSource>().ToList();
            var rest = sources.Where(s => !ids.Contains(s.Id)).ToList();
            sources.Clear();
            sources.AddRange(named);
            sources.AddRange(rest);
        }
    }

    public Settings CurrentSettings
    {
        get { lock (gate) return new Settings(sources.Select(s => s.Id).ToList(), new HashSet<string>(disabled)); }
    }

    public void Apply(Settings settings)
    {
        SetOrder(settings.Order);
        lock (gate) disabled = new HashSet<string>(settings.Disabled);
    }

    /// <summary>Le sorgenti nell'ordine in cui si chiederanno davvero: le anteprime in fondo.</summary>
    public IReadOnlyList<SourceInfo> List()
    {
        lock (gate)
        {
            var all = sources.Where(s => !s.IsPreviewOnly).Concat(sources.Where(s => s.IsPreviewOnly));
            return all.Select(s => new SourceInfo(s.Id, s.DisplayName, !disabled.Contains(s.Id), s.IsPreviewOnly)).ToList();
        }
    }

    List<IPlaybackSource> EnabledInOrder()
    {
        lock (gate)
        {
            var on = sources.Where(s => !disabled.Contains(s.Id)).ToList();
            return on.Where(s => !s.IsPreviewOnly).Concat(on.Where(s => s.IsPreviewOnly)).ToList();
        }
    }

    // Trovare l'audio

    /// <summary>L'audio di un brano. Non lancia mai: se nessuna sorgente ce l'ha, <c>Playable</c> è <c>null</c> e <c>Attempts</c> dice perché.</summary>
    public async Task<Resolution> ResolveAsync(Track track, CancellationToken cancellationToken = default)
    {
        Task<Resolution> task;
        var owner = false;
        lock (gate)
        {
            // il brano dopo si cerca in anticipo, e intanto può chiederlo anche lo schermo: una ricerca sola
            if (!running.TryGetValue(track.Key, out task!))
            {
                task = Task.Run(() => WorkAsync(track));
                running[track.Key] = task;
                owner = true;
            }
        }
        try
        {
            return await task.WaitAsync(cancellationToken).ConfigureAwait(false);
        }
        finally
        {
            if (owner)
            {
                var mine = task;
                void Release() { lock (gate) if (running.TryGetValue(track.Key, out var t) && t == mine) running.Remove(track.Key); }
                if (task.IsCompleted) Release();
                else _ = task.ContinueWith(_ => Release(), TaskScheduler.Default);
            }
        }
    }

    /// <summary>Dimentica chi aveva (o non aveva) un brano: la prossima volta si chiede a tutte.</summary>
    public void Forget(Track track)
    {
        lock (gate)
        {
            memory.Successes.Remove(track.Key);
            memory.Misses.Remove(track.Key);
            foreach (var source in sources) errors.Remove(track.Key + "|" + source.Id);
            Persist();
        }
    }

    /// <summary>
    /// Dimentica solo gli errori e i ritardi di un brano (non i «non ce l'ho»): chi preme play di nuovo vuole che si
    /// riprovi subito, non fra due minuti. Su Windows il sito si apre a freddo e il primo tentativo può scadere.
    /// </summary>
    public void ForgetErrors(Track track)
    {
        lock (gate)
        {
            foreach (var source in sources) errors.Remove(track.Key + "|" + source.Id);
        }
    }

    /// <summary>La ricerca nei cataloghi propri delle sorgenti accese, una dopo l'altra; chi dà errore si salta.</summary>
    public async Task<IReadOnlyList<(SourceInfo Source, IReadOnlyList<Track> Tracks)>> SearchAsync(string query, int limit,
        CancellationToken cancellationToken = default)
    {
        var out_ = new List<(SourceInfo, IReadOnlyList<Track>)>();
        foreach (var source in EnabledInOrder().Where(s => !s.IsPreviewOnly))
        {
            IReadOnlyList<Track> tracks;
            try { tracks = await Deadline.RunAsync(timeout, ct => source.SearchAsync(query, limit, ct), sleep, cancellationToken).ConfigureAwait(false); }
            catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested) { throw; }
            catch (Exception) { tracks = []; }
            if (tracks.Count == 0) continue;
            out_.Add((new SourceInfo(source.Id, source.DisplayName, true, false), tracks));
        }
        return out_;
    }

    async Task<Resolution> WorkAsync(Track track)
    {
        var key = track.Key;
        // un brano che una sorgente dice suo si chiede solo a lei (se è accesa): le altre lo cercherebbero per titolo e
        // al massimo troverebbero un'altra canzone
        List<IPlaybackSource> all;
        HashSet<string> off;
        lock (gate)
        {
            all = sources.ToList();
            off = new HashSet<string>(disabled);
        }
        if (all.FirstOrDefault(s => s.Claims(track)) is { } owner)
        {
            if (off.Contains(owner.Id)) return new Resolution { Attempts = [new Attempt(owner.Id, Outcome.Skipped)] };
            var (outcome, playable) = await AskAsync(owner, track, null).ConfigureAwait(false);
            var only = new List<Attempt> { new(owner.Id, outcome) };
            if (playable is not null) return Found(playable, owner, track, false, only);
            return new Resolution { Attempts = only };
        }

        var order = EnabledInOrder();
        var attempts = new List<Attempt>();
        var tried = new HashSet<string>();

        // chi aveva risposto l'altra volta, se è ancora accesa e non è un'anteprima: un'anteprima ricordata non deve
        // passare davanti a una sorgente che nel frattempo potrebbe avere il brano intero
        IPlaybackSource? remembered = null;
        string? reference = null;
        lock (gate)
        {
            if (memory.Successes.TryGetValue(key, out var hit) && now() - hit.SavedAt < SuccessLifetime &&
                order.FirstOrDefault(s => s.Id == hit.Source) is { IsPreviewOnly: false } source)
            {
                remembered = source;
                reference = hit.Reference;
            }
        }
        if (remembered is not null)
        {
            tried.Add(remembered.Id);
            var (outcome, playable) = await AskAsync(remembered, track, reference).ConfigureAwait(false);
            attempts.Add(new Attempt(remembered.Id, outcome));
            if (playable is not null) return Found(playable, remembered, track, true, attempts);
            lock (gate)
            {
                memory.Successes.Remove(key);
                Note(outcome, key, remembered.Id);
            }
        }

        foreach (var source in order)
        {
            if (tried.Contains(source.Id)) continue;
            bool skip;
            lock (gate)
            {
                var date = now();
                skip = (memory.Misses.TryGetValue(key, out var bySource) && bySource.TryGetValue(source.Id, out var missed) &&
                        date - DateTimeOffset.UnixEpoch.AddSeconds(missed) < MissLifetime) ||
                       (errors.TryGetValue(key + "|" + source.Id, out var failed) && date - failed < ErrorLifetime);
            }
            if (skip) { attempts.Add(new Attempt(source.Id, Outcome.Skipped)); continue; }
            var (outcome, playable) = await AskAsync(source, track, null).ConfigureAwait(false);
            attempts.Add(new Attempt(source.Id, outcome));
            if (playable is not null) return Found(playable, source, track, false, attempts);
            lock (gate) Note(outcome, key, source.Id);
        }
        lock (gate) Persist();
        return new Resolution { Attempts = attempts };
    }

    /// <summary>Chiede a una sorgente, col suo tempo massimo. Col riferimento ricordato prova prima quello, che non costa ricerche.</summary>
    async Task<(Outcome, Playable?)> AskAsync(IPlaybackSource source, Track track, string? reference)
    {
        try
        {
            var seconds = timeouts.TryGetValue(source.Id, out var own) ? own : timeout;
            var playable = await Deadline.RunAsync(seconds, async ct =>
            {
                if (reference is not null && await source.PlayableAsync(reference, track, ct).ConfigureAwait(false) is { } direct) return direct;
                return await source.ResolveAsync(track, ct).ConfigureAwait(false);
            }, sleep).ConfigureAwait(false);
            return (playable is null ? Outcome.NotFound : Outcome.Found, playable);
        }
        catch (TimeoutError)
        {
            return (Outcome.TimedOut, null);
        }
        catch (Exception)
        {
            return (Outcome.Failed, null);
        }
    }

    void Note(Outcome outcome, string key, string source)
    {
        switch (outcome)
        {
            case Outcome.NotFound:
                if (!memory.Misses.TryGetValue(key, out var bySource)) memory.Misses[key] = bySource = new();
                bySource[source] = Seconds(now());
                break;
            case Outcome.TimedOut:
            case Outcome.Failed:
                errors[key + "|" + source] = now();
                break;
        }
    }

    Resolution Found(Playable playable, IPlaybackSource source, Track track, bool fromMemory, List<Attempt> attempts)
    {
        if (source.IsPreviewOnly) playable = playable with { IsPreview = true };
        lock (gate)
        {
            memory.Successes[track.Key] = new Memory.Success { Source = source.Id, Reference = source.Reference(playable), SavedAt = now() };
            if (memory.Misses.TryGetValue(track.Key, out var bySource)) bySource.Remove(source.Id);
            Persist();
        }
        return new Resolution
        {
            Playable = playable, SourceId = source.Id, SourceName = source.DisplayName, IsPreview = playable.IsPreview,
            FromMemory = fromMemory, Attempts = attempts,
        };
    }

    static double Seconds(DateTimeOffset date) => (date - DateTimeOffset.UnixEpoch).TotalSeconds;

    /// <summary>Scrive la memoria su disco, senza le voci scadute e senza lasciarla crescere all'infinito. Va chiamata col lucchetto.</summary>
    void Persist()
    {
        var date = now();
        foreach (var key in memory.Successes.Where(p => date - p.Value.SavedAt >= SuccessLifetime).Select(p => p.Key).ToList())
            memory.Successes.Remove(key);
        foreach (var (key, bySource) in memory.Misses.ToList())
        {
            var live = bySource.Where(p => date - DateTimeOffset.UnixEpoch.AddSeconds(p.Value) < MissLifetime).ToDictionary(p => p.Key, p => p.Value);
            if (live.Count == 0) memory.Misses.Remove(key); else memory.Misses[key] = live;
        }
        foreach (var key in errors.Where(p => date - p.Value >= ErrorLifetime).Select(p => p.Key).ToList()) errors.Remove(key);
        if (memory.Successes.Count > MemoryLimit)
        {
            var oldest = memory.Successes.OrderBy(p => p.Value.SavedAt).Take(memory.Successes.Count - MemoryLimit).Select(p => p.Key).ToList();
            foreach (var key in oldest) memory.Successes.Remove(key);
        }
        if (memory.Misses.Count > MemoryLimit) memory.Misses.Clear();
        if (file is not null) DiskJson.Write(memory, file);
    }
}
