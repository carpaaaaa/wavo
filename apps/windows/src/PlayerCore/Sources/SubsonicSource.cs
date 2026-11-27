// Traduzione di Packages/PlayerCore/Sources/PlayerCore/Sources/SubsonicSource.swift.
using System.Text.Json;
using System.Text.Json.Serialization;
using PlayerModels;

namespace PlayerCore;

/// <summary>
/// Un server personale che parla il protocollo Subsonic (o OpenSubsonic): la propria musica, dal proprio computer.
///
/// Ci si presenta a ogni richiesta con nome utente, un sale a caso e <c>md5(password + sale)</c>: la password non
/// viaggia mai. Il sale e il suo codice però valgono come una chiave per quel server: gli indirizzi fatti qui non si
/// scrivono nei registri e non si mettono dentro un <see cref="Track"/>, che viene condiviso con altri (per questo le
/// copertine si chiedono a parte, con <see cref="CoverArtUrl"/>).
/// </summary>
public sealed class SubsonicSource : PlaybackSource
{
    public sealed record Config(Uri BaseUrl, string Username, string Password);

    public const string ApiVersion = "1.16.1";

    public override string Id => "subsonic";
    public override string DisplayName { get; }

    readonly Config config;
    readonly IHttpClient http;
    readonly ClientIdentity identity;
    readonly Func<string> salt;

    /// <param name="salt">Da dove viene il sale; di serie dodici cifre esadecimali a caso, nuove a ogni richiesta.</param>
    public SubsonicSource(Config config, IHttpClient http, ClientIdentity identity, string displayName = "Subsonic", Func<string>? salt = null)
    {
        this.config = config; this.http = http; this.identity = identity; DisplayName = displayName; this.salt = salt ?? RandomSalt;
    }

    public static readonly Func<string> RandomSalt = () =>
    {
        const string digits = "0123456789abcdef";
        return new string(Enumerable.Range(0, 12).Select(_ => digits[Random.Shared.Next(16)]).ToArray());
    };

    /// <summary>Vero se il server risponde e le credenziali sono giuste.</summary>
    public async Task<bool> PingAsync(CancellationToken cancellationToken = default)
    {
        var answer = await CallAsync<Envelope>("ping", cancellationToken).ConfigureAwait(false);
        return answer.Response?.Status == "ok";
    }

    public override async Task<IReadOnlyList<Track>> SearchAsync(string query, int limit, CancellationToken cancellationToken = default) =>
        (await SongsAsync(query, limit, cancellationToken).ConfigureAwait(false)).Select(Track).OfType<Track>().ToList();

    public override async Task<Playable?> ResolveAsync(Track track, CancellationToken cancellationToken = default)
    {
        if (track.Refs.TryGetValue(Id, out var own)) return await PlayableAsync(own, track, cancellationToken).ConfigureAwait(false);
        var hits = await SongsAsync(SourceMatch.Query(track), 10, cancellationToken).ConfigureAwait(false);
        var match = SourceMatch.Pick(track, hits, song =>
            new TrackMatcher.Candidate(song.Title ?? "", song.Artist ?? "", song.Album, song.Duration?.Int is int s ? s * 1000 : null, song.Isrc?.First));
        if (match?.Id?.String is not { } songId || Address("stream", ("id", songId)) is not { } url) return null;
        return new Playable { Url = url, SourceId = Id, DurationMs = match.Duration?.Int is int d ? d * 1000 : null, Mime = match.ContentType };
    }

    public override string? Reference(Playable playable)
    {
        foreach (var pair in playable.Url.Query.TrimStart('?').Split('&', StringSplitOptions.RemoveEmptyEntries))
        {
            var equal = pair.IndexOf('=');
            var name = Uri.UnescapeDataString(equal < 0 ? pair : pair[..equal]);
            if (name == "id") return equal < 0 ? null : Uri.UnescapeDataString(pair[(equal + 1)..]);
        }
        return null;
    }

    public override Task<Playable?> PlayableAsync(string reference, Track track, CancellationToken cancellationToken = default)
    {
        if (reference.Length == 0 || Address("stream", ("id", reference)) is not { } url) return Task.FromResult<Playable?>(null);
        return Task.FromResult<Playable?>(new Playable { Url = url, SourceId = Id, DurationMs = track.DurationMs });
    }

    /// <summary>L'indirizzo di una copertina, da usare solo qui sul dispositivo: porta le credenziali.</summary>
    public Uri? CoverArtUrl(string coverId, int? size = null) =>
        Address("getCoverArt", ("id", coverId), ("size", size?.ToString(System.Globalization.CultureInfo.InvariantCulture)));

    // Rete

    /// <summary>Un indirizzo del server, con le credenziali di quella richiesta.</summary>
    internal Uri? Address(string method, params (string, string?)[] query)
    {
        var s = salt();
        var auth = new (string, string?)[] { ("u", config.Username), ("t", Md5.Hex(config.Password + s)), ("s", s),
            ("v", ApiVersion), ("c", identity.Name), ("f", "json") };
        var basis = config.BaseUrl.OriginalString.TrimEnd('/');
        return Web.Url($"{basis}/rest/{method}.view", auth.Concat(query).ToArray());
    }

    async Task<T> CallAsync<T>(string method, CancellationToken ct, params (string, string?)[] query)
    {
        var url = Address(method, query) ?? throw HttpError.BadUrl;
        var response = await http.GetAsync(url, identity, cancellationToken: ct).ConfigureAwait(false);
        if (response.StatusCode is < 200 or >= 300) throw HttpError.Status(response.StatusCode);
        // gli errori arrivano con stato 200, dentro la busta
        if (HttpClientExtensions.TryDecode<Envelope>(response.Data) is { Response: { } envelope } && envelope.Status != "ok")
            throw Failure.Server(envelope.Error?.Code ?? 0, envelope.Error?.Message ?? "");
        try { return HttpClientExtensions.Decode<T>(response.Data); }
        catch (Exception e) when (e is JsonException or NotSupportedException or ArgumentException) { throw Failure.BadResponse; }
    }

    async Task<List<Song>> SongsAsync(string query, int limit, CancellationToken ct)
    {
        var answer = await CallAsync<SearchEnvelope>("search3", ct, ("query", query),
            ("songCount", limit.ToString(System.Globalization.CultureInfo.InvariantCulture)), ("albumCount", "0"), ("artistCount", "0")).ConfigureAwait(false);
        return answer.Response?.SearchResult3?.Song ?? [];
    }

    /// <summary>Gli errori di un server Subsonic.</summary>
    public sealed class Failure : Exception, IEquatable<Failure>
    {
        /// <summary>Vero per un errore detto dal server (40: nome o password sbagliati); falso per una risposta illeggibile.</summary>
        public bool IsServer { get; }
        public int Code { get; }
        public string ServerMessage { get; }

        Failure(bool isServer, int code, string message) : base(isServer ? $"Server error {code}: {message}" : "Bad response")
        {
            IsServer = isServer; Code = code; ServerMessage = message;
        }

        /// <summary>Il server ha risposto con un errore suo (40: nome o password sbagliati).</summary>
        public static Failure Server(int code, string message) => new(true, code, message);
        public static Failure BadResponse => new(false, 0, "");

        public bool Equals(Failure? other) => other is not null && IsServer == other.IsServer && Code == other.Code && ServerMessage == other.ServerMessage;
        public override bool Equals(object? obj) => Equals(obj as Failure);
        public override int GetHashCode() => HashCode.Combine(IsServer, Code, ServerMessage);
    }

    // Dalle risposte ai modelli

    internal sealed class Envelope
    {
        [JsonPropertyName("subsonic-response"), JsonRequired] public EnvelopeResponse? Response { get; set; }
    }

    internal sealed class EnvelopeResponse
    {
        [JsonPropertyName("status")] public string? Status { get; set; }
        [JsonPropertyName("error")] public Problem? Error { get; set; }
    }

    internal sealed class Problem
    {
        [JsonPropertyName("code")] public int? Code { get; set; }
        [JsonPropertyName("message")] public string? Message { get; set; }
    }

    internal sealed class SearchEnvelope
    {
        [JsonPropertyName("subsonic-response"), JsonRequired] public SearchResponse? Response { get; set; }
    }

    internal sealed class SearchResponse
    {
        [JsonPropertyName("searchResult3")] public SearchResult? SearchResult3 { get; set; }
    }

    internal sealed class SearchResult
    {
        [JsonPropertyName("song")] public List<Song>? Song { get; set; }
    }

    /// <summary>Il codice ISRC: i server più nuovi danno un elenco, i più vecchi niente.</summary>
    [JsonConverter(typeof(CodesConverter))]
    internal sealed class Codes(List<string> values)
    {
        public List<string> Values { get; } = values;
        public string? First => Values.FirstOrDefault(v => v.Length > 0);
    }

    internal sealed class CodesConverter : JsonConverter<Codes>
    {
        public override Codes Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
        {
            using var doc = JsonDocument.ParseValue(ref reader);
            var root = doc.RootElement;
            if (root.ValueKind == JsonValueKind.String) return new Codes([root.GetString() ?? ""]);
            if (root.ValueKind == JsonValueKind.Array && root.EnumerateArray().All(e => e.ValueKind == JsonValueKind.String))
                return new Codes(root.EnumerateArray().Select(e => e.GetString() ?? "").ToList());
            return new Codes([]);
        }

        public override void Write(Utf8JsonWriter writer, Codes value, JsonSerializerOptions options)
        {
            writer.WriteStartArray();
            foreach (var v in value.Values) writer.WriteStringValue(v);
            writer.WriteEndArray();
        }
    }

    internal sealed class Song
    {
        [JsonPropertyName("id")] public Loose? Id { get; set; }
        [JsonPropertyName("title")] public string? Title { get; set; }
        [JsonPropertyName("artist")] public string? Artist { get; set; }
        [JsonPropertyName("album")] public string? Album { get; set; }
        [JsonPropertyName("duration")] public Loose? Duration { get; set; }
        [JsonPropertyName("coverArt")] public Loose? CoverArt { get; set; }
        [JsonPropertyName("contentType")] public string? ContentType { get; set; }
        [JsonPropertyName("isrc")] public Codes? Isrc { get; set; }
    }

    internal static Track? Track(Song song)
    {
        if (song.Id is not { } idValue || song.Title is not { Length: > 0 } title) return null;
        var id = idValue.String;
        var artist = song.Artist ?? "";
        int? durationMs = song.Duration?.Int is int s ? s * 1000 : null;
        var isrc = song.Isrc?.First;
        var refs = new Dictionary<string, string> { ["subsonic"] = id };
        if (song.CoverArt is { } cover) refs["subsonic.cover"] = cover.String;
        // l'identificativo vale solo su quel server: la chiave è il codice ISRC, o l'impronta di titolo e artista
        return new Track
        {
            Key = TrackKey.Best(isrc, null, title, artist, durationMs),
            Title = title,
            Artists = artist.Length == 0 ? [] : [new ArtistRef(artist)],
            Album = song.Album is { } album ? new AlbumRef(album) : null,
            DurationMs = durationMs,
            Isrc = isrc,
            Refs = refs,
        };
    }
}
