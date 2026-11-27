// Traduzione di Packages/PlayerCore/Sources/PlayerCore/Queue/PlaybackQueue.swift.
using System.Text.Json;
using System.Text.Json.Serialization;
using PlayerModels;

namespace PlayerCore;

/// <summary>La ripetizione della coda: spenta, tutta, un brano solo. Nel Swift: <c>PlaybackQueue.RepeatMode</c>.</summary>
[JsonConverter(typeof(JsonStringEnumConverter<RepeatMode>))]
public enum RepeatMode
{
    [JsonStringEnumMemberName("off")] Off,
    [JsonStringEnumMemberName("all")] All,
    [JsonStringEnumMemberName("one")] One,
}

/// <summary>
/// La coda di riproduzione: cosa suona, cosa viene dopo, cosa è già passato.
///
/// Dentro ci sono due file distinte. Il <em>contesto</em> è quello da cui si è partiti (un album, una playlist): ha un
/// suo ordine e ci si muove avanti e indietro. I brani <em>messi in coda a mano</em> («riproduci dopo», «aggiungi alla
/// coda») passano sempre davanti al resto del contesto, e una volta suonati non tornano.
///
/// Ogni comando la cambia e dice a chi lo ha dato che cosa fare (suonare un brano, ricominciare quello in corso,
/// chiedere altri brani). Non suona niente e non aspetta niente, quindi si prova tutto senza audio. Nel Swift è un
/// valore: qui è una classe, e una copia indipendente si fa con <see cref="Clone"/>. Si salva in JSON tutta intera.
/// </summary>
[JsonConverter(typeof(PlaybackQueueConverter))]
public sealed class PlaybackQueue : IEquatable<PlaybackQueue>
{
    /// <summary>Un posto nella coda. Lo stesso brano può starci due volte: per questo ogni posto ha un numero suo.</summary>
    /// <param name="IsUserQueued">Vero se è stato messo in coda a mano, falso se viene dal contesto.</param>
    public sealed record Item(
        [property: JsonPropertyName("id")] int Id,
        [property: JsonPropertyName("track")] Track Track,
        [property: JsonPropertyName("isUserQueued")] bool IsUserQueued);

    /// <summary>Cosa fare dopo un «avanti» o dopo la fine di un brano.</summary>
    public abstract record Advance
    {
        Advance() { }

        /// <summary>Suona questo.</summary>
        public sealed record Play(Item Item) : Advance;
        /// <summary>Ripeti quello in corso dall'inizio (ripetizione di un brano solo).</summary>
        public sealed record Replay(Item Item) : Advance;
        public sealed record NeedsAutoplayCase : Advance;
        public sealed record EndedCase : Advance;

        /// <summary>
        /// Il contesto è finito e la riproduzione automatica è accesa: procurarsi altri brani e darli a
        /// <see cref="ContinueWithAutoplay"/>. Finché non arrivano, la coda resta com'è.
        /// </summary>
        public static readonly Advance NeedsAutoplay = new NeedsAutoplayCase();
        /// <summary>Non c'è altro: fermarsi.</summary>
        public static readonly Advance Ended = new EndedCase();
    }

    /// <summary>Cosa fare dopo un «indietro».</summary>
    public abstract record Previous
    {
        Previous() { }

        /// <summary>Suona questo.</summary>
        public sealed record Play(Item Item) : Previous;
        public sealed record RestartCase : Previous;
        public sealed record NothingCase : Previous;

        /// <summary>Ricomincia il brano in corso.</summary>
        public static readonly Previous Restart = new RestartCase();
        /// <summary>Non c'è niente da suonare.</summary>
        public static readonly Previous Nothing = new NothingCase();
    }

    /// <summary>Dopo tanti secondi dall'inizio, «indietro» ricomincia il brano invece di andare a quello prima.</summary>
    public const double RestartThreshold = 3;
    /// <summary>Quanti brani passati si ricordano.</summary>
    public const int HistoryLimit = 200;

    /// <summary>Il brano in corso.</summary>
    public Item? Current { get; private set; }
    List<Item> history = [];
    List<Item> userQueue = [];
    /// <summary>I brani già suonati, il più recente in fondo.</summary>
    public IReadOnlyList<Item> History => history;
    /// <summary>I brani messi in coda a mano, nell'ordine in cui suoneranno.</summary>
    public IReadOnlyList<Item> UserQueue => userQueue;
    public RepeatMode RepeatMode { get; set; } = RepeatMode.Off;
    public bool IsShuffled { get; private set; }
    /// <summary>Vero se, finito il contesto, si vuole andare avanti con brani scelti dall'app (<see cref="Advance.NeedsAutoplay"/>).</summary>
    public bool Autoplay { get; set; }

    /// <summary>Il contesto nell'ordine in cui è nato.</summary>
    List<Item> original = [];
    /// <summary>Il contesto nell'ordine in cui suona (mescolato, se è acceso il casuale).</summary>
    List<Item> order = [];
    /// <summary>Dove si è arrivati nel contesto: il brano in corso, o l'ultimo suonato se ora suona un brano messo a mano.</summary>
    int? position;
    int nextId = 1;

    public PlaybackQueue() { }

    public PlaybackQueue(IReadOnlyList<Track> context, int startAt = 0)
    {
        SetContext(context, startAt);
    }

    /// <summary>Una copia indipendente, come quando in Swift si assegna il valore a un'altra variabile.</summary>
    public PlaybackQueue Clone() => new()
    {
        Current = Current, history = [.. history], userQueue = [.. userQueue], RepeatMode = RepeatMode, IsShuffled = IsShuffled,
        Autoplay = Autoplay, original = [.. original], order = [.. order], position = position, nextId = nextId,
    };

    // Leggere

    /// <summary>Il contesto nell'ordine in cui suona, tutto: anche i brani già passati.</summary>
    public IReadOnlyList<Item> Context => order;

    /// <summary>Il resto del contesto, dopo il brano in corso.</summary>
    public IReadOnlyList<Item> ContextUpcoming
    {
        get
        {
            var next = (position ?? -1) + 1;
            return next < order.Count ? order.Skip(next).ToList() : [];
        }
    }

    /// <summary>Quello che viene dopo: prima i brani messi in coda a mano, poi il resto del contesto.</summary>
    public IReadOnlyList<Item> UpNext => userQueue.Concat(ContextUpcoming).ToList();

    public bool IsEmpty => Current is null && UpNext.Count == 0;

    // Riempire

    /// <summary>
    /// Parte da un contesto nuovo (un album, una playlist) dal brano dato. I brani messi in coda a mano restano. Col
    /// casuale acceso il contesto si mescola subito, tenendo primo il brano scelto.
    /// </summary>
    public Item? SetContext(IReadOnlyList<Track> tracks, int startAt = 0, IRandomNumberGenerator? generator = null)
    {
        LeaveCurrent();
        original = tracks.Select(t => Make(t, false)).ToList();
        order = [.. original];
        if (order.Count == 0)
        {
            position = null;
            Current = null;
            return null;
        }
        position = Math.Min(Math.Max(0, startAt), order.Count - 1);
        if (IsShuffled) ShuffleKeepingPosition(generator ?? SystemRandomNumberGenerator.Shared);
        Current = position is int p ? order[p] : null;
        return Current;
    }

    /// <summary>Mette dei brani subito dopo quello in corso, davanti a tutto il resto.</summary>
    public IReadOnlyList<Item> PlayNext(IReadOnlyList<Track> tracks)
    {
        var items = tracks.Select(t => Make(t, true)).ToList();
        userQueue.InsertRange(0, items);
        return items;
    }

    /// <summary>Mette dei brani in fondo a quelli già messi a mano, comunque prima del resto del contesto.</summary>
    public IReadOnlyList<Item> AddToQueue(IReadOnlyList<Track> tracks)
    {
        var items = tracks.Select(t => Make(t, true)).ToList();
        userQueue.AddRange(items);
        return items;
    }

    /// <summary>Toglie un brano da quello che viene dopo. Falso se non c'è (il brano in corso non si toglie: si salta).</summary>
    public bool Remove(int id)
    {
        var u = userQueue.FindIndex(i => i.Id == id);
        if (u >= 0)
        {
            userQueue.RemoveAt(u);
            return true;
        }
        var o = order.FindIndex(i => i.Id == id);
        if (o < 0 || o <= (position ?? -1)) return false;
        order.RemoveAt(o);
        original.RemoveAll(i => i.Id == id);
        return true;
    }

    /// <summary>
    /// Sposta un brano di quello che viene dopo al posto <paramref name="index"/> (contato in <see cref="UpNext"/>).
    ///
    /// I brani messi a mano restano fra loro, davanti al contesto. Un brano del contesto trascinato in mezzo a quelli
    /// diventa uno di loro; trascinato più giù cambia solo posto nel contesto.
    /// </summary>
    public bool Move(int id, int index)
    {
        var u = userQueue.FindIndex(i => i.Id == id);
        if (u >= 0)
        {
            var queued = userQueue[u];
            userQueue.RemoveAt(u);
            userQueue.Insert(Math.Min(Math.Max(0, index), userQueue.Count), queued);
            return true;
        }
        var basis = (position ?? -1) + 1;
        var o = order.FindIndex(i => i.Id == id);
        if (o < 0 || o < basis) return false;
        var item = order[o];
        order.RemoveAt(o);
        if (index < userQueue.Count)
        {
            original.RemoveAll(i => i.Id == id);
            userQueue.Insert(Math.Max(0, index), item with { IsUserQueued = true });
            return true;
        }
        order.Insert(Math.Min(Math.Max(basis, basis + index - userQueue.Count), order.Count), item);
        // senza casuale l'ordine in cui suona è l'ordine del contesto: lo spostamento vale anche per quello
        if (!IsShuffled) original = [.. order];
        return true;
    }

    /// <summary>Toglie tutti i brani messi in coda a mano.</summary>
    public void ClearUserQueue() => userQueue.Clear();

    /// <summary>Svuota tutto. Restano le scelte (ripetizione, casuale, riproduzione automatica) e la numerazione dei posti.</summary>
    public void Clear()
    {
        Current = null;
        history = [];
        userQueue = [];
        original = [];
        order = [];
        position = null;
    }

    // Muoversi

    /// <summary>L'utente ha chiesto il brano dopo.</summary>
    public Advance SkipNext() => AdvanceBy(finished: false);

    /// <summary>Il brano in corso è finito da sé. Con la ripetizione di un brano solo lo si ripete; se no è come «avanti».</summary>
    public Advance TrackFinished() => AdvanceBy(finished: true);

    /// <summary>L'utente ha chiesto il brano prima. Oltre tre secondi dall'inizio si ricomincia quello in corso.</summary>
    /// <param name="elapsed">Da quanto suona il brano in corso, in secondi.</param>
    public Previous SkipPrevious(double elapsed)
    {
        if (Current is not { } current)
        {
            // dopo la fine: si torna all'ultimo brano del contesto
            if (position is not int last || last < 0 || last >= order.Count) return Previous.Nothing;
            Current = order[last];
            return new Previous.Play(order[last]);
        }
        if (elapsed > RestartThreshold) return Previous.Restart;
        if (current.IsUserQueued)
        {
            // si torna al brano del contesto da cui si era partiti; quello messo a mano torna in testa alla sua fila
            if (position is not int back || back < 0 || back >= order.Count) return Previous.Restart;
            userQueue.Insert(0, current);
            Current = order[back];
            return new Previous.Play(order[back]);
        }
        if (position is not int p) return Previous.Restart;
        if (p > 0) position = p - 1;
        else if (RepeatMode == RepeatMode.All && order.Count > 1) position = order.Count - 1;
        else return Previous.Restart;
        var item = order[position ?? 0];
        Current = item;
        return new Previous.Play(item);
    }

    /// <summary>Va dritto a un brano di quello che viene dopo, o a un altro brano del contesto. Nel Swift: <c>jump(to:)</c>.</summary>
    public Item? JumpTo(int id)
    {
        var u = userQueue.FindIndex(i => i.Id == id);
        if (u >= 0)
        {
            LeaveCurrent();
            var item = userQueue[u];
            userQueue.RemoveAt(u);
            Current = item;
            return item;
        }
        var o = order.FindIndex(i => i.Id == id);
        if (o < 0) return null;
        LeaveCurrent();
        position = o;
        Current = order[o];
        return order[o];
    }

    /// <summary>
    /// I brani arrivati dalla riproduzione automatica, dopo un <see cref="Advance.NeedsAutoplay"/>: si accodano al
    /// contesto e si passa al primo. Senza brani la coda finisce.
    /// </summary>
    public Advance ContinueWithAutoplay(IReadOnlyList<Track> tracks)
    {
        if (tracks.Count == 0)
        {
            LeaveCurrent();
            Current = null;
            return Advance.Ended;
        }
        var items = tracks.Select(t => Make(t, false)).ToList();
        original.AddRange(items);
        order.AddRange(items);
        var saved = Autoplay;
        Autoplay = false;
        try { return AdvanceBy(finished: false); }
        finally { Autoplay = saved; }
    }

    /// <summary>
    /// «Avanti» con la riproduzione automatica già risolta: se il contesto è finito chiede i brani a
    /// <paramref name="provider"/> e prosegue.
    /// </summary>
    public async Task<Advance> SkipNextAsync(IAutoplayProvider provider, CancellationToken cancellationToken = default)
    {
        var step = SkipNext();
        if (step is not Advance.NeedsAutoplayCase) return step;
        var more = await provider.TracksAsync(this, cancellationToken).ConfigureAwait(false);
        return ContinueWithAutoplay(more);
    }

    Advance AdvanceBy(bool finished)
    {
        if (finished && RepeatMode == RepeatMode.One && Current is { } playing) return new Advance.Replay(playing);
        if (userQueue.Count > 0)
        {
            LeaveCurrent();
            var queued = userQueue[0];
            userQueue.RemoveAt(0);
            Current = queued;
            return new Advance.Play(queued);
        }
        var next = (position ?? -1) + 1;
        if (next < order.Count)
        {
            LeaveCurrent();
            position = next;
            Current = order[next];
            return new Advance.Play(order[next]);
        }
        if (RepeatMode == RepeatMode.All && order.Count > 0)
        {
            LeaveCurrent();
            position = 0;
            Current = order[0];
            return new Advance.Play(order[0]);
        }
        if (Autoplay && Current is not null) return Advance.NeedsAutoplay;
        LeaveCurrent();
        Current = null;
        return Advance.Ended;
    }

    // Casuale

    /// <summary>
    /// Accende o spegne il casuale. Acceso: il brano in corso resta primo e tutti gli altri del contesto si mescolano
    /// (ognuno dei loro ordini possibili ha la stessa probabilità). Spento: torna l'ordine di prima, dal brano in corso.
    /// </summary>
    public void SetShuffle(bool on, IRandomNumberGenerator? generator = null)
    {
        if (on == IsShuffled) return;
        IsShuffled = on;
        if (on)
        {
            ShuffleKeepingPosition(generator ?? SystemRandomNumberGenerator.Shared);
        }
        else
        {
            int? pinned = position is int p && p >= 0 && p < order.Count ? order[p].Id : null;
            order = [.. original];
            position = pinned is int id ? original.FindIndex(i => i.Id == id) is var found && found >= 0 ? found : null : null;
        }
    }

    void ShuffleKeepingPosition(IRandomNumberGenerator generator)
    {
        if (position is not int p || p < 0 || p >= order.Count)
        {
            FisherYates(order, generator);
            return;
        }
        var pinned = order[p];
        order.RemoveAt(p);
        FisherYates(order, generator);
        order.Insert(0, pinned);
        position = 0;
    }

    /// <summary>
    /// Fisher-Yates: dall'ultimo al secondo, ogni posto si scambia con uno a caso fra quelli non ancora fissati, lui
    /// compreso. Così ogni ordine esce con la stessa probabilità (scambiare con un posto qualunque non lo garantisce).
    /// </summary>
    internal static void FisherYates<T>(IList<T> items, IRandomNumberGenerator generator)
    {
        if (items.Count <= 1) return;
        for (var i = items.Count - 1; i > 0; i--)
        {
            var j = generator.UpTo(i);
            if (i != j) (items[i], items[j]) = (items[j], items[i]);
        }
    }

    // Dentro

    Item Make(Track track, bool userQueued) => new(nextId++, track, userQueued);

    /// <summary>Il brano in corso passa fra quelli già suonati.</summary>
    void LeaveCurrent()
    {
        if (Current is not { } current) return;
        history.Add(current);
        if (history.Count > HistoryLimit) history.RemoveRange(0, history.Count - HistoryLimit);
    }

    // Uguaglianza e JSON, come Equatable e Codable nel Swift: contano anche i campi interni

    public bool Equals(PlaybackQueue? other) =>
        other is not null && Equals(Current, other.Current) && history.SequenceEqual(other.history) && userQueue.SequenceEqual(other.userQueue) &&
        RepeatMode == other.RepeatMode && IsShuffled == other.IsShuffled && Autoplay == other.Autoplay && original.SequenceEqual(other.original) &&
        order.SequenceEqual(other.order) && position == other.position && nextId == other.nextId;

    public override bool Equals(object? obj) => Equals(obj as PlaybackQueue);
    public override int GetHashCode() => HashCode.Combine(Current?.Id, history.Count, userQueue.Count, order.Count, position, nextId);

    internal sealed class Saved
    {
        [JsonPropertyName("current")] public Item? Current { get; set; }
        [JsonPropertyName("history")] public List<Item> History { get; set; } = [];
        [JsonPropertyName("userQueue")] public List<Item> UserQueue { get; set; } = [];
        [JsonPropertyName("repeatMode")] public RepeatMode RepeatMode { get; set; }
        [JsonPropertyName("isShuffled")] public bool IsShuffled { get; set; }
        [JsonPropertyName("autoplay")] public bool Autoplay { get; set; }
        [JsonPropertyName("original")] public List<Item> Original { get; set; } = [];
        [JsonPropertyName("order")] public List<Item> Order { get; set; } = [];
        [JsonPropertyName("position")] public int? Position { get; set; }
        [JsonPropertyName("nextID")] public int NextId { get; set; } = 1;
    }

    internal Saved ToSaved() => new()
    {
        Current = Current, History = [.. history], UserQueue = [.. userQueue], RepeatMode = RepeatMode, IsShuffled = IsShuffled,
        Autoplay = Autoplay, Original = [.. original], Order = [.. order], Position = position, NextId = nextId,
    };

    internal static PlaybackQueue FromSaved(Saved s) => new()
    {
        Current = s.Current, history = s.History, userQueue = s.UserQueue, RepeatMode = s.RepeatMode, IsShuffled = s.IsShuffled,
        Autoplay = s.Autoplay, original = s.Original, order = s.Order, position = s.Position, nextId = s.NextId,
    };
}

internal sealed class PlaybackQueueConverter : JsonConverter<PlaybackQueue>
{
    public override PlaybackQueue Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options) =>
        PlaybackQueue.FromSaved(JsonSerializer.Deserialize<PlaybackQueue.Saved>(ref reader, options) ?? throw new JsonException("Empty queue."));

    public override void Write(Utf8JsonWriter writer, PlaybackQueue value, JsonSerializerOptions options) =>
        JsonSerializer.Serialize(writer, value.ToSaved(), options);
}

/// <summary>
/// Cosa suonare quando il contesto finisce: lo riempie l'app (brani simili, la radio di un artista…). Si usa così: a
/// <see cref="PlaybackQueue.Advance.NeedsAutoplay"/> si chiede qui, e la risposta va a
/// <see cref="PlaybackQueue.ContinueWithAutoplay"/>.
/// </summary>
public interface IAutoplayProvider
{
    /// <summary>I brani con cui andare avanti dopo quelli della coda; vuoto per fermarsi.</summary>
    Task<IReadOnlyList<Track>> TracksAsync(PlaybackQueue continuing, CancellationToken cancellationToken = default);
}
