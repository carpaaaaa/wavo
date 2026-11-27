// Traduzione di Packages/PlayerCore/Sources/PlayerCore/Sources/InternetArchiveSource.swift.
using System.Text.Json;
using System.Text.Json.Serialization;
using PlayerModels;

namespace PlayerCore;

/// <summary>
/// L'archivio pubblico di archive.org: concerti, dischi di pubblico dominio, registrazioni libere.
///
/// Si cerca fra gli oggetti audio (<c>advancedsearch.php</c>), poi per ogni oggetto si legge l'elenco dei file
/// (<c>/metadata/&lt;identificativo&gt;</c>) e si sceglie quale suonare. Ogni registrazione sta di solito in più formati,
/// uno caricato da chi l'ha messa e gli altri ricavati dall'archivio: di serie si prende l'MP3 a bitrate variabile, che
/// suona dappertutto e pesa poco; il FLAC solo se le impostazioni lo chiedono.
/// </summary>
public sealed class InternetArchiveSource : PlaybackSource
{
    public const string Host = "https://archive.org";

    /// <param name="PreferFlac">Vero per preferire il FLAC quando c'è.</param>
    /// <param name="MaxItems">Quanti oggetti aprire per una ricerca o per trovare un brano: ognuno costa una richiesta.</param>
    /// <param name="OnlyOpenLicence">
    /// Vero (di serie) per cercare solo dove la musica si può ascoltare liberamente: oggetti con una licenza aperta
    /// dichiarata, concerti dal vivo scambiabili, dischi di pubblico dominio. Sull'archivio c'è anche chi carica dischi
    /// di altri senza permesso: quelli restano fuori.
    /// </param>
    public sealed record Settings(bool PreferFlac = false, int MaxItems = 3, bool OnlyOpenLicence = true);

    public override string Id => "archive";
    public override string DisplayName { get; }

    readonly IHttpClient http;
    readonly ClientIdentity identity;
    readonly Settings settings;

    public InternetArchiveSource(IHttpClient http, ClientIdentity identity, Settings? settings = null, string displayName = "Internet Archive")
    {
        this.http = new PoliteHttpClient(http);
        this.identity = identity;
        this.settings = settings ?? new Settings();
        DisplayName = displayName;
    }

    public override async Task<IReadOnlyList<Track>> SearchAsync(string query, int limit, CancellationToken cancellationToken = default)
    {
        var found = await FilesAsync(query, Math.Min(limit, settings.MaxItems), cancellationToken).ConfigureAwait(false);
        return found.Select(f => f.Track).Take(limit).ToList();
    }

    public override async Task<Playable?> ResolveAsync(Track track, CancellationToken cancellationToken = default)
    {
        // un brano che viene da qui dice già quale file è
        var own = track.Refs.TryGetValue(Id, out var r) ? r : (track.Key.StartsWith("ia:", StringComparison.Ordinal) ? track.Key[3..] : null);
        if (own is not null) return await PlayableAsync(own, track, cancellationToken).ConfigureAwait(false);
        var found = await FilesAsync(SourceMatch.Query(track), settings.MaxItems, cancellationToken).ConfigureAwait(false);
        var match = SourceMatch.Pick(track, found, f => TrackMatcher.Candidate.From(f.Track));
        return match is null ? null : new Playable { Url = match.Url, SourceId = Id, DurationMs = match.Track.DurationMs, Mime = match.Mime };
    }

    public override string? Reference(Playable playable)
    {
        // …/download/<identificativo>/<file>
        const string prefix = Host + "/download/";
        var text = playable.Url.AbsoluteUri;
        if (!text.StartsWith(prefix, StringComparison.Ordinal)) return null;
        try { return Uri.UnescapeDataString(text[prefix.Length..]); } catch (UriFormatException) { return null; }
    }

    public override Task<Playable?> PlayableAsync(string reference, Track track, CancellationToken cancellationToken = default)
    {
        var slash = reference.IndexOf('/');
        if (slash < 0) return Task.FromResult<Playable?>(null);
        string identifier = reference[..slash], file = reference[(slash + 1)..];
        if (!IsIdentifier(identifier) || !IsFileName(file) || DownloadUrl(identifier, file) is not { } url) return Task.FromResult<Playable?>(null);
        return Task.FromResult<Playable?>(new Playable
        {
            Url = url, SourceId = Id, DurationMs = track.DurationMs, Mime = SourceMatch.Mime(SourceMatch.FileExtension(file)),
        });
    }

    // Rete

    internal sealed record Found(Track Track, Uri Url, string? Mime);

    /// <summary>I file audio dei primi oggetti che rispondono alla ricerca.</summary>
    async Task<List<Found>> FilesAsync(string query, int items, CancellationToken ct)
    {
        var url = SearchUrl(query, Math.Max(1, items), settings.OnlyOpenLicence) ?? throw HttpError.BadUrl;
        var docs = (await http.JsonAsync<SearchAnswer>(url, identity, cancellationToken: ct).ConfigureAwait(false)).Response?.Docs
            ?? throw new JsonException("The search answer has no documents.");
        var identifiers = docs.Select(d => d.Identifier).OfType<string>().Where(IsIdentifier).Take(Math.Max(1, items)).ToList();
        // gli oggetti si aprono insieme: sono pochi, e ognuno è una richiesta sola
        var batches = await Task.WhenAll(identifiers.Select(async identifier =>
        {
            try { return await ItemAsync(identifier, ct).ConfigureAwait(false); }
            catch (Exception) when (!ct.IsCancellationRequested) { return []; }
        })).ConfigureAwait(false);
        return batches.SelectMany(b => b).ToList();
    }

    async Task<List<Found>> ItemAsync(string identifier, CancellationToken ct)
    {
        var url = Uri.TryCreate($"{Host}/metadata/{identifier}", UriKind.Absolute, out var u) ? u : throw HttpError.BadUrl;
        var item = await http.JsonAsync<Item>(url, identity, cancellationToken: ct).ConfigureAwait(false);
        return Tracks(identifier, item, settings.PreferFlac);
    }

    /// <summary>Le raccolte che si possono ascoltare liberamente anche senza una licenza scritta su ogni oggetto.</summary>
    internal static readonly string[] OpenCollections = ["etree", "georgeblood", "78rpm", "oldtimeradio", "netlabels"];

    internal static Uri? SearchUrl(string query, int rows, bool onlyOpenLicence = false)
    {
        // le parole di chi cerca fra parentesi, senza i segni che per l'archivio sono comandi
        var words = new string(query.Select(c => "()[]{}:\"\\^~*?!+-/".Contains(c) ? ' ' : c).ToArray());
        var clean = string.Join(" ", words.Split(' ', StringSplitOptions.RemoveEmptyEntries));
        if (clean.Length == 0) return null;
        var question = $"({clean}) AND mediatype:audio";
        if (onlyOpenLicence)
            question += " AND (licenseurl:* OR " + string.Join(" OR ", OpenCollections.Select(c => $"collection:{c}")) + ")";
        return Web.Url(Host + "/advancedsearch.php", ("q", question), ("fl[]", "identifier,title,creator"),
            ("rows", rows.ToString(System.Globalization.CultureInfo.InvariantCulture)), ("output", "json"));
    }

    /// <summary>L'indirizzo di un file. I nomi dei file possono contenere di tutto (spazi, <c>%</c>, <c>#</c>): ogni pezzo va codificato.</summary>
    internal static Uri? DownloadUrl(string identifier, string file) =>
        Uri.TryCreate($"{Host}/download/{identifier}/{Web.Path(file)}", UriKind.Absolute, out var url) ? url : null;

    /// <summary>
    /// Gli identificativi dell'archivio sono lettere, cifre e <c>._-</c>, e cominciano con una lettera o una cifra: tutto
    /// il resto (un <c>..</c>, per dire) non finisce in un indirizzo.
    /// </summary>
    internal static bool IsIdentifier(string s)
    {
        if (s.Length == 0 || !char.IsAsciiLetterOrDigit(s[0]) || s.Length > 120) return false;
        return s.All(c => char.IsAsciiLetterOrDigit(c) || c is '.' or '_' or '-');
    }

    /// <summary>Un nome di file che resta dentro il suo oggetto: niente pezzi vuoti, <c>.</c> o <c>..</c>.</summary>
    internal static bool IsFileName(string s) => s.Length > 0 && s.Split('/').All(p => p.Length > 0 && p != "." && p != "..");

    // Dalle risposte ai modelli

    internal sealed class SearchAnswer
    {
        [JsonPropertyName("response"), JsonRequired] public SearchResponse? Response { get; set; }
    }

    internal sealed class SearchResponse
    {
        [JsonPropertyName("docs"), JsonRequired] public List<Doc>? Docs { get; set; }
    }

    internal sealed class Doc
    {
        [JsonPropertyName("identifier")] public string? Identifier { get; set; }
    }

    /// <summary>Un valore che l'archivio scrive ora come testo, ora come elenco di testi.</summary>
    [JsonConverter(typeof(TextsConverter))]
    internal sealed class Texts(List<string> values)
    {
        public List<string> Values { get; } = values;
        public string? First => Values.FirstOrDefault(v => v.Length > 0);
    }

    internal sealed class TextsConverter : JsonConverter<Texts>
    {
        public override Texts Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
        {
            using var doc = JsonDocument.ParseValue(ref reader);
            var root = doc.RootElement;
            if (root.ValueKind == JsonValueKind.Array)
            {
                var values = new List<string>();
                foreach (var e in root.EnumerateArray())
                {
                    // un elemento che non è testo né numero fa cadere tutto l'elenco, come nel Swift
                    if (Scalar(e) is not { } v) return new Texts([]);
                    values.Add(v);
                }
                return new Texts(values);
            }
            return new Texts(Scalar(root) is { } one ? [one] : []);
        }

        static string? Scalar(JsonElement e) => e.ValueKind switch
        {
            JsonValueKind.String => e.GetString(),
            JsonValueKind.Number => e.TryGetInt64(out var l) ? l.ToString(System.Globalization.CultureInfo.InvariantCulture)
                : e.GetDouble() is var d && d == Text.Round(d) ? ((long)d).ToString(System.Globalization.CultureInfo.InvariantCulture) : Text.Number(e.GetDouble()),
            JsonValueKind.True => "true",
            JsonValueKind.False => "false",
            _ => null,
        };

        public override void Write(Utf8JsonWriter writer, Texts value, JsonSerializerOptions options)
        {
            writer.WriteStartArray();
            foreach (var v in value.Values) writer.WriteStringValue(v);
            writer.WriteEndArray();
        }
    }

    internal sealed class Item
    {
        [JsonPropertyName("metadata")] public Metadata? Metadata { get; set; }
        [JsonPropertyName("files")] public List<File>? Files { get; set; }
    }

    internal sealed class Metadata
    {
        [JsonPropertyName("title")] public Texts? Title { get; set; }
        [JsonPropertyName("creator")] public Texts? Creator { get; set; }
    }

    internal sealed class File
    {
        [JsonPropertyName("name")] public string? Name { get; set; }
        [JsonPropertyName("source")] public string? Source { get; set; }
        [JsonPropertyName("format")] public string? Format { get; set; }
        [JsonPropertyName("original")] public string? Original { get; set; }
        [JsonPropertyName("length")] public Loose? Length { get; set; }
        [JsonPropertyName("title")] public Texts? Title { get; set; }
        [JsonPropertyName("creator")] public Texts? Creator { get; set; }
        [JsonPropertyName("artist")] public Texts? Artist { get; set; }
        [JsonPropertyName("album")] public Texts? Album { get; set; }
        [JsonPropertyName("track")] public Loose? Track { get; set; }
        [JsonPropertyName("private")] public Loose? Private { get; set; }
    }

    /// <summary>Quanto è buono un formato per suonarlo: più basso è meglio; <c>null</c> se non è audio da suonare.</summary>
    internal static int? Rank(string format, bool preferFlac)
    {
        var f = format.ToLowerInvariant();
        if (f.Contains("flac", StringComparison.Ordinal)) return preferFlac ? 0 : 6;
        if (f == "vbr mp3") return 1;
        if (f.Contains("mp3", StringComparison.Ordinal))
        {
            // «128Kbps MP3», «64Kbps MP3»: prima i più ricchi
            var digits = new string(f.TakeWhile(char.IsNumber).ToArray());
            var rate = Text.Int(digits) ?? 0;
            return rate >= 128 ? 2 : 4;
        }
        if (f.Contains("ogg vorbis", StringComparison.Ordinal)) return 3;
        if (f.Contains("mpeg-4 audio", StringComparison.Ordinal) || f.Contains("aac", StringComparison.Ordinal) ||
            f.Contains("apple lossless", StringComparison.Ordinal)) return 5;
        return null;
    }

    /// <summary>La durata come la scrive l'archivio: secondi («215.43») oppure «mm:ss», a volte «hh:mm:ss».</summary>
    internal static double? Seconds(string? raw)
    {
        if (raw is null) return null;
        var s = Text.TrimSpaces(raw);
        if (s.Length == 0) return null;
        if (!s.Contains(':')) return Text.Double(s) is double d && d > 0 ? d : null;
        var total = 0.0;
        foreach (var part in s.Split(':'))
        {
            if (Text.Double(part) is not double value || value < 0) return null;
            total = total * 60 + value;
        }
        return total > 0 ? total : null;
    }

    /// <summary>I brani di un oggetto: per ogni registrazione il file migliore fra i suoi formati.</summary>
    internal static List<Found> Tracks(string identifier, Item item, bool preferFlac)
    {
        var files = (item.Files ?? []).Where(f => f.Private?.Bool != true && IsFileName(f.Name ?? "")).ToList();
        // i file ricavati dicono da quale vengono: è quello che li tiene insieme
        var groups = new Dictionary<string, List<File>>();
        var order = new List<string>();
        foreach (var file in files)
        {
            if (file.Format is not { } format || Rank(format, preferFlac) is null || file.Name is not { } name) continue;
            var root = file.Original ?? name;
            if (!groups.TryGetValue(root, out var group)) { groups[root] = group = []; order.Add(root); }
            group.Add(file);
        }
        var byName = new Dictionary<string, File>();
        foreach (var f in files) if (f.Name is { } n) byName.TryAdd(n, f);
        var out_ = new List<Found>();
        foreach (var root in order)
        {
            var group = groups[root];
            File? best = null;
            foreach (var f in group)
                if (best is null || (Rank(f.Format ?? "", preferFlac) ?? 9) < (Rank(best.Format ?? "", preferFlac) ?? 9)) best = f;
            if (best?.Name is not { } name || DownloadUrl(identifier, name) is not { } url) continue;
            // titolo e durata stanno spesso solo sul file caricato, non su quelli ricavati
            byName.TryGetValue(root, out var source);
            var title = best.Title?.First ?? source?.Title?.First ?? SourceMatch.BaseName(root);
            var artist = best.Creator?.First ?? best.Artist?.First ?? source?.Creator?.First ?? source?.Artist?.First ?? item.Metadata?.Creator?.First ?? "";
            var album = best.Album?.First ?? source?.Album?.First ?? item.Metadata?.Title?.First;
            var duration = Seconds(best.Length?.String) ?? Seconds(source?.Length?.String);
            var reference = $"{identifier}/{name}";
            var track = new Track
            {
                Key = TrackKey.Provider("ia", reference),
                Title = title,
                Artists = artist.Length == 0 ? [] : [new ArtistRef(artist)],
                Album = album is null ? null : new AlbumRef(album, $"ia:{identifier}"),
                DurationMs = duration is double d ? Text.RoundInt(d * 1000) : null,
                Artwork = Uri.TryCreate($"{Host}/services/img/{identifier}", UriKind.Absolute, out var art) ? art : null,
                Refs = new Dictionary<string, string> { ["archive"] = reference },
            };
            out_.Add(new Found(track, url, SourceMatch.Mime(SourceMatch.FileExtension(name))));
        }
        return out_;
    }
}
