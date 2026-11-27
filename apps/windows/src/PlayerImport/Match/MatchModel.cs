// Traduzione di Packages/PlayerImport/Sources/PlayerImport/Match/MatchModel.swift. Il JSON ha la forma che Swift dà da
// sé agli enum con valori (<c>{"matched":{"_0":…,"score":…}}</c>), così un risultato salvato si rilegge su tutte e due.
using System.Text.Json;
using System.Text.Json.Serialization;
using PlayerModels;

namespace PlayerImport;

/// <summary>Un candidato del catalogo con quanto somiglia al brano importato (da 0 a 1).</summary>
public sealed record ScoredTrack(
    [property: JsonPropertyName("track")] Track Track,
    [property: JsonPropertyName("score")] double Score);

/// <summary>Perché un brano non è stato trovato.</summary>
[JsonConverter(typeof(MissingReasonConverter))]
public abstract record MissingReason
{
    MissingReason() { }

    /// <summary>La sorgente non dava nemmeno il titolo.</summary>
    public sealed record NoTitleCase : MissingReason;
    /// <summary>Il catalogo non ha proposto niente.</summary>
    public sealed record NoResultsCase : MissingReason;
    /// <summary>Il migliore dei candidati somiglia troppo poco (o è un'altra versione: dal vivo contro in studio).</summary>
    public sealed record LowScore(double Best) : MissingReason;
    /// <summary>Il catalogo non ha risposto: si potrà riprovare.</summary>
    public sealed record LookupFailed(string Why) : MissingReason;
    /// <summary>La persona ha guardato i candidati e ha detto che non è nessuno di quelli.</summary>
    public sealed record DeclinedCase : MissingReason;

    public static readonly MissingReason NoTitle = new NoTitleCase();
    public static readonly MissingReason NoResults = new NoResultsCase();
    public static readonly MissingReason Declined = new DeclinedCase();

    public string Text => this switch
    {
        NoTitleCase => "The source gave no title.",
        NoResultsCase => "Nothing like it in the catalogue.",
        LowScore => "The closest results are a different song or a different version.",
        LookupFailed f => $"The catalogue could not be reached ({f.Why}).",
        _ => "None of the suggestions was the right one.",
    };
}

/// <summary>Com'è andata per un brano.</summary>
[JsonConverter(typeof(MatchOutcomeConverter))]
public abstract record MatchOutcome
{
    MatchOutcome() { }

    /// <summary>Trovato, con quanta sicurezza.</summary>
    public sealed record Matched(Track Track, double Score) : MatchOutcome;

    /// <summary>Forse: i tre migliori candidati, dal più simile. Decide la persona.</summary>
    public sealed record Uncertain(IReadOnlyList<ScoredTrack> Candidates) : MatchOutcome
    {
        public bool Equals(Uncertain? other) => other is not null && Candidates.SequenceEqual(other.Candidates);
        public override int GetHashCode() => Candidates.Count;
    }

    public sealed record Missing(MissingReason Reason) : MatchOutcome;
}

/// <summary>Un brano della raccolta dopo il confronto col catalogo.</summary>
public sealed record MatchedItem
{
    /// <summary>La posizione nella raccolta, da zero.</summary>
    [JsonPropertyName("id")] public required int Id { get; init; }
    [JsonPropertyName("imported")] public required ImportedTrack Imported { get; init; }
    [JsonPropertyName("outcome")] public required MatchOutcome Outcome { get; init; }
    /// <summary>
    /// Il brano da mettere in playlist: quello del catalogo se è stato trovato, altrimenti la fotografia di quello
    /// importato, con chiave a impronta.
    /// </summary>
    [JsonPropertyName("track")] public required Track Track { get; init; }
    /// <summary>Vero quando a scegliere è stata la persona.</summary>
    [JsonPropertyName("chosenByPerson")] public bool ChosenByPerson { get; init; }

    [JsonIgnore] public bool IsMatched => Outcome is MatchOutcome.Matched;

    /// <summary>I candidati fra cui scegliere, quando l'esito è incerto.</summary>
    [JsonIgnore] public IReadOnlyList<ScoredTrack> Candidates => (Outcome as MatchOutcome.Uncertain)?.Candidates ?? [];
}

/// <summary>Il conto finale di una raccolta.</summary>
public sealed record ImportReport(
    [property: JsonPropertyName("matched")] int Matched = 0,
    [property: JsonPropertyName("uncertain")] int Uncertain = 0,
    [property: JsonPropertyName("missing")] int Missing = 0,
    [property: JsonPropertyName("duplicatesRemoved")] int DuplicatesRemoved = 0)
{
    /// <summary>I brani rimasti nella raccolta.</summary>
    [JsonIgnore] public int Total => Matched + Uncertain + Missing;
}

/// <summary>
/// Una raccolta confrontata col catalogo. Nessun brano sparisce: quelli non trovati restano al loro posto. La lista
/// dei brani si cambia con <see cref="Resolve"/>.
/// </summary>
public sealed record MatchedCollection
{
    [JsonPropertyName("name")] public required string Name { get; init; }
    [JsonPropertyName("kind")] public required CollectionKind Kind { get; init; }
    [JsonPropertyName("description")] public string? Description { get; init; }
    [JsonPropertyName("origin")] public required string Origin { get; init; }
    [JsonPropertyName("completeness")] public ImportCompleteness Completeness { get; init; } = ImportCompleteness.Complete;
    [JsonPropertyName("sourceURL")] public Uri? SourceUrl { get; init; }
    [JsonPropertyName("items")] public List<MatchedItem> Items { get; init; } = [];
    /// <summary>Album e artisti non passano dal confronto dei brani: arrivano così come sono stati letti.</summary>
    [JsonPropertyName("albums")] public IReadOnlyList<ImportedAlbum> Albums { get; init; } = [];
    [JsonPropertyName("artists")] public IReadOnlyList<ImportedArtist> Artists { get; init; } = [];
    [JsonPropertyName("duplicatesRemoved")] public int DuplicatesRemoved { get; init; }

    /// <summary>I brani nell'ordine di partenza, pronti per la playlist.</summary>
    [JsonIgnore] public List<Track> Tracks => Items.Select(i => i.Track).ToList();

    [JsonIgnore]
    public ImportReport Report => new(
        Items.Count(i => i.Outcome is MatchOutcome.Matched),
        Items.Count(i => i.Outcome is MatchOutcome.Uncertain),
        Items.Count(i => i.Outcome is MatchOutcome.Missing),
        DuplicatesRemoved);

    /// <summary>I brani su cui deve decidere la persona.</summary>
    [JsonIgnore] public List<MatchedItem> UncertainItems => Items.Where(i => i.Outcome is MatchOutcome.Uncertain).ToList();

    /// <summary>I brani ancora senza un corrispondente: incerti e mancanti.</summary>
    [JsonIgnore] public List<MatchedItem> UnresolvedItems => Items.Where(i => !i.IsMatched).ToList();

    /// <summary>
    /// Applica la scelta della persona a un brano incerto o mancante: il brano giusto, oppure <c>null</c> per «nessuno di
    /// questi». Il brano resta comunque al suo posto. Torna falso se la posizione non esiste.
    /// </summary>
    public bool Resolve(int item, Track? choice)
    {
        var index = Items.FindIndex(i => i.Id == item);
        if (index < 0) return false;
        var current = Items[index];
        if (choice is not null)
        {
            var score = current.Candidates.FirstOrDefault(c => c.Track.Key == choice.Key)?.Score ?? 1;
            Items[index] = current with { Outcome = new MatchOutcome.Matched(choice, score), Track = choice, ChosenByPerson = true };
        }
        else
        {
            Items[index] = current with { Outcome = new MatchOutcome.Missing(MissingReason.Declined), Track = current.Imported.Snapshot(), ChosenByPerson = true };
        }
        return true;
    }

    /// <summary>Una copia con la sua lista di brani: cambiarla non tocca questa.</summary>
    public MatchedCollection Copy() => this with { Items = [.. Items] };

    public bool Equals(MatchedCollection? other) =>
        other is not null && Name == other.Name && Kind == other.Kind && Description == other.Description && Origin == other.Origin &&
        Completeness == other.Completeness && SourceUrl == other.SourceUrl && Items.SequenceEqual(other.Items) && Albums.SequenceEqual(other.Albums) &&
        Artists.SequenceEqual(other.Artists) && DuplicatesRemoved == other.DuplicatesRemoved;

    public override int GetHashCode() => HashCode.Combine(Name, Kind, Origin, Items.Count);
}

/// <summary>A che punto è il confronto.</summary>
/// <param name="CurrentTitle">Il titolo del brano appena cominciato (o appena finito, quando non ce ne sono altri da cominciare).</param>
public sealed record ImportProgress(int Done, int Total, string CurrentTitle)
{
    public double Fraction => Total > 0 ? (double)Done / Total : 1;
}

public static class ImportedTrackSnapshot
{
    /// <summary>
    /// La fotografia di un brano non ancora trovato: i dati della sorgente e una chiave a impronta, così resta nella
    /// playlist al suo posto e si può riprovare più tardi.
    /// </summary>
    public static Track Snapshot(this ImportedTrack track)
    {
        var names = track.ArtistNames ?? (track.Artist.Length == 0 ? [] : [track.Artist]);
        var refs = new Dictionary<string, string>();
        if (track.SourceService is { } service && track.SourceId is { } id) refs[service] = id;
        return new Track
        {
            Key = TrackKey.Hashed(track.Title, track.FirstArtist, track.DurationMs),
            Title = track.Title,
            Artists = names.Select(n => new ArtistRef(n)).ToList(),
            Album = track.Album is { } album ? new AlbumRef(album) : null,
            DurationMs = track.DurationMs,
            Isrc = ImportText.Isrc(track.Isrc),
            Refs = refs,
        };
    }
}

internal sealed class MissingReasonConverter : JsonConverter<MissingReason>
{
    public override MissingReason Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        using var document = JsonDocument.ParseValue(ref reader);
        var root = document.RootElement;
        if (root.ValueKind != JsonValueKind.Object) throw new JsonException("A missing reason is an object.");
        foreach (var property in root.EnumerateObject())
        {
            var value = property.Value;
            switch (property.Name)
            {
                case "noTitle": return MissingReason.NoTitle;
                case "noResults": return MissingReason.NoResults;
                case "declined": return MissingReason.Declined;
                case "lowScore": return new MissingReason.LowScore(value.GetProperty("best").GetDouble());
                case "lookupFailed": return new MissingReason.LookupFailed(value.GetProperty("_0").GetString() ?? "");
            }
        }
        throw new JsonException("Unknown missing reason.");
    }

    public override void Write(Utf8JsonWriter writer, MissingReason value, JsonSerializerOptions options)
    {
        writer.WriteStartObject();
        switch (value)
        {
            case MissingReason.NoTitleCase: writer.WritePropertyName("noTitle"); writer.WriteStartObject(); writer.WriteEndObject(); break;
            case MissingReason.NoResultsCase: writer.WritePropertyName("noResults"); writer.WriteStartObject(); writer.WriteEndObject(); break;
            case MissingReason.LowScore low:
                writer.WritePropertyName("lowScore"); writer.WriteStartObject(); writer.WriteNumber("best", low.Best); writer.WriteEndObject(); break;
            case MissingReason.LookupFailed failed:
                writer.WritePropertyName("lookupFailed"); writer.WriteStartObject(); writer.WriteString("_0", failed.Why); writer.WriteEndObject(); break;
            default: writer.WritePropertyName("declined"); writer.WriteStartObject(); writer.WriteEndObject(); break;
        }
        writer.WriteEndObject();
    }
}

internal sealed class MatchOutcomeConverter : JsonConverter<MatchOutcome>
{
    public override MatchOutcome Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        using var document = JsonDocument.ParseValue(ref reader);
        var root = document.RootElement;
        if (root.ValueKind != JsonValueKind.Object) throw new JsonException("An outcome is an object.");
        foreach (var property in root.EnumerateObject())
        {
            var value = property.Value;
            switch (property.Name)
            {
                case "matched":
                    return new MatchOutcome.Matched(value.GetProperty("_0").Deserialize<Track>(options) ?? throw new JsonException("matched"),
                        value.GetProperty("score").GetDouble());
                case "uncertain":
                    return new MatchOutcome.Uncertain(value.GetProperty("_0").Deserialize<List<ScoredTrack>>(options) ?? []);
                case "missing":
                    return new MatchOutcome.Missing(value.GetProperty("reason").Deserialize<MissingReason>(options) ?? throw new JsonException("missing"));
            }
        }
        throw new JsonException("Unknown outcome.");
    }

    public override void Write(Utf8JsonWriter writer, MatchOutcome value, JsonSerializerOptions options)
    {
        writer.WriteStartObject();
        switch (value)
        {
            case MatchOutcome.Matched matched:
                writer.WritePropertyName("matched");
                writer.WriteStartObject();
                writer.WritePropertyName("_0");
                JsonSerializer.Serialize(writer, matched.Track, options);
                writer.WriteNumber("score", matched.Score);
                writer.WriteEndObject();
                break;
            case MatchOutcome.Uncertain uncertain:
                writer.WritePropertyName("uncertain");
                writer.WriteStartObject();
                writer.WritePropertyName("_0");
                JsonSerializer.Serialize(writer, uncertain.Candidates.ToList(), options);
                writer.WriteEndObject();
                break;
            case MatchOutcome.Missing missing:
                writer.WritePropertyName("missing");
                writer.WriteStartObject();
                writer.WritePropertyName("reason");
                JsonSerializer.Serialize(writer, missing.Reason, options);
                writer.WriteEndObject();
                break;
        }
        writer.WriteEndObject();
    }
}
