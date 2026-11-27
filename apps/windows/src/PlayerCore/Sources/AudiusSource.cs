// Traduzione di Packages/PlayerCore/Sources/PlayerCore/Sources/AudiusSource.swift.
using System.Text.Json.Serialization;
using PlayerModels;

namespace PlayerCore;

/// <summary>
/// Musica pubblicata dagli artisti stessi su una rete aperta. Prima si chiede a api.audius.co quali nodi rispondono
/// (<c>data: [indirizzi]</c>), poi a uno di quelli si cerca e si chiede l'audio. Il nodo si ricorda per un'ora.
///
/// È anche un catalogo suo: <see cref="SearchAsync"/> dà i suoi brani, con chiave <c>au:&lt;id&gt;</c>.
/// </summary>
public sealed class AudiusSource : PlaybackSource
{
    public const string Discovery = "https://api.audius.co";

    public override string Id => "audius";
    public override string DisplayName { get; }

    readonly IHttpClient http;
    readonly ClientIdentity identity;
    readonly HostMemory hosts;

    public AudiusSource(IHttpClient http, ClientIdentity identity, string displayName = "Audius", Func<double>? now = null)
    {
        this.http = new PoliteHttpClient(http);
        this.identity = identity;
        DisplayName = displayName;
        hosts = new HostMemory(now ?? Pause.Uptime);
    }

    public override async Task<IReadOnlyList<Track>> SearchAsync(string query, int limit, CancellationToken cancellationToken = default) =>
        (await FindAsync(query, limit, cancellationToken).ConfigureAwait(false)).Select(Track).OfType<Track>().ToList();

    public override async Task<Playable?> ResolveAsync(Track track, CancellationToken cancellationToken = default)
    {
        // un brano che viene da qui porta già il suo identificativo: non serve cercarlo
        var own = track.Refs.TryGetValue(Id, out var r) ? r : (track.Key.StartsWith("au:", StringComparison.Ordinal) ? track.Key[3..] : null);
        if (own is not null) return await PlayableAsync(own, track, cancellationToken).ConfigureAwait(false);
        var hits = await FindAsync(SourceMatch.Query(track), 10, cancellationToken).ConfigureAwait(false);
        var match = SourceMatch.Pick(track, hits.Where(h => h.IsPlayable), item =>
            new TrackMatcher.Candidate(item.Title ?? "", item.User?.Name ?? "", DurationMs: item.Duration?.Int is int s ? s * 1000 : null, Isrc: item.Isrc));
        if (match?.Id?.String is not { } matchId) return null;
        if (await StreamUrlAsync(matchId, cancellationToken).ConfigureAwait(false) is not { } url) return null;
        return new Playable { Url = url, SourceId = Id, DurationMs = match.Duration?.Int is int d ? d * 1000 : null, Mime = "audio/mpeg" };
    }

    public override string? Reference(Playable playable)
    {
        // …/v1/tracks/<id>/stream
        var parts = playable.Url.AbsolutePath.Split('/', StringSplitOptions.RemoveEmptyEntries);
        var i = Array.IndexOf(parts, "tracks");
        if (i < 0 || i + 2 >= parts.Length || parts[i + 2] != "stream") return null;
        return Uri.UnescapeDataString(parts[i + 1]);
    }

    public override async Task<Playable?> PlayableAsync(string reference, Track track, CancellationToken cancellationToken = default)
    {
        if (await StreamUrlAsync(reference, cancellationToken).ConfigureAwait(false) is not { } url) return null;
        return new Playable { Url = url, SourceId = Id, DurationMs = track.DurationMs, Mime = "audio/mpeg" };
    }

    // Rete

    /// <summary>L'indirizzo dell'audio: il nodo risponde con un rimando al file vero, che il lettore segue da sé.</summary>
    async Task<Uri?> StreamUrlAsync(string trackId, CancellationToken ct)
    {
        if (trackId.Length == 0 || !trackId.All(char.IsAsciiLetterOrDigit)) return null;
        var host = await hosts.CurrentAsync(http, identity, ct).ConfigureAwait(false);
        return Web.Url($"{host}/v1/tracks/{trackId}/stream", ("app_name", identity.Name));
    }

    async Task<List<Item>> FindAsync(string query, int limit, CancellationToken ct)
    {
        var host = await hosts.CurrentAsync(http, identity, ct).ConfigureAwait(false);
        var url = Web.Url($"{host}/v1/tracks/search", ("query", query), ("app_name", identity.Name),
            ("limit", limit.ToString(System.Globalization.CultureInfo.InvariantCulture))) ?? throw HttpError.BadUrl;
        try
        {
            return (await http.JsonAsync<Answer>(url, identity, cancellationToken: ct).ConfigureAwait(false)).Data ?? [];
        }
        catch
        {
            // il nodo ricordato può essere caduto: la prossima volta se ne chiede un altro
            hosts.Forget();
            throw;
        }
    }

    /// <summary>Il nodo a cui parlare, ricordato per un'ora.</summary>
    sealed class HostMemory(Func<double> now)
    {
        readonly object gate = new();
        string? host;
        double since;

        public async Task<string> CurrentAsync(IHttpClient http, ClientIdentity identity, CancellationToken ct)
        {
            lock (gate) if (host is not null && now() - since < 3600) return host;
            var found = Discovery;
            try
            {
                var list = (await http.JsonAsync<Hosts>(new Uri(Discovery), identity, cancellationToken: ct).ConfigureAwait(false)).Data;
                if (list?.FirstOrDefault(h => h.StartsWith("https://", StringComparison.Ordinal)) is { } first)
                    found = first.EndsWith('/') ? first[..^1] : first;
            }
            catch (Exception) when (!ct.IsCancellationRequested) { }
            lock (gate)
            {
                host = found;
                since = now();
            }
            return found;
        }

        public void Forget()
        {
            lock (gate) host = null;
        }
    }

    // Dalle risposte ai modelli

    internal sealed class Hosts
    {
        [JsonPropertyName("data")] public List<string>? Data { get; set; }
    }

    internal sealed class Answer
    {
        [JsonPropertyName("data")] public List<Item>? Data { get; set; }
    }

    internal sealed class Item
    {
        [JsonPropertyName("id")] public Loose? Id { get; set; }
        [JsonPropertyName("title")] public string? Title { get; set; }
        [JsonPropertyName("duration")] public Loose? Duration { get; set; }
        [JsonPropertyName("isrc")] public string? Isrc { get; set; }
        [JsonPropertyName("artwork")] public Artwork? Artwork { get; set; }
        [JsonPropertyName("user")] public User? User { get; set; }
        [JsonPropertyName("is_streamable")] public bool? IsStreamable { get; set; }
        [JsonPropertyName("is_available")] public bool? IsAvailable { get; set; }
        [JsonPropertyName("is_delete")] public bool? IsDelete { get; set; }
        [JsonPropertyName("is_stream_gated")] public bool? IsStreamGated { get; set; }

        /// <summary>Si può sentire: non cancellato, non a pagamento, e il nodo dice che l'audio c'è.</summary>
        [JsonIgnore]
        public bool IsPlayable => IsStreamable != false && IsAvailable != false && IsDelete != true && IsStreamGated != true;
    }

    internal sealed class User
    {
        [JsonPropertyName("id")] public Loose? Id { get; set; }
        [JsonPropertyName("name")] public string? Name { get; set; }
    }

    /// <summary>Le copertine per misura. Accanto alle misure c'è anche un elenco di nodi di riserva, che qui non serve.</summary>
    internal sealed class Artwork
    {
        [JsonPropertyName("150x150")] public string? Small { get; set; }
        [JsonPropertyName("480x480")] public string? Medium { get; set; }
        [JsonPropertyName("1000x1000")] public string? Large { get; set; }
    }

    internal static Track? Track(Item item)
    {
        if (!item.IsPlayable || item.Id is not { } idValue || item.Title is not { Length: > 0 } title) return null;
        var id = idValue.String;
        Uri? artwork = null;
        foreach (var candidate in new[] { item.Artwork?.Large, item.Artwork?.Medium, item.Artwork?.Small })
            if (candidate is not null && Uri.TryCreate(candidate, UriKind.Absolute, out var url)) { artwork = url; break; }
        var artist = item.User?.Name ?? "";
        return new Track
        {
            Key = TrackKey.Provider("au", id),
            Title = title,
            Artists = artist.Length == 0 ? [] : [new ArtistRef(artist, item.User?.Id is { } u ? $"au:{u.String}" : null)],
            DurationMs = item.Duration?.Int is int s ? s * 1000 : null,
            Isrc = item.Isrc is { Length: > 0 } isrc ? isrc : null,
            Artwork = artwork,
            Refs = new Dictionary<string, string> { ["audius"] = id },
        };
    }
}
