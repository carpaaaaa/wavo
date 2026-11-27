// Traduzione di Packages/PlayerCore/Sources/PlayerCore/Lyrics/LyricsModel.swift.
//
// I testi delle canzoni: righe a tempo, parole a tempo. Le fonti danno quasi sempre il tempo riga per riga. Il tempo
// di ogni parola allora lo stimiamo noi dal peso delle sillabe, e lo diciamo (WordTimingIsReal), così chi disegna può
// essere più morbido quando è una stima.
using System.Globalization;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace PlayerCore;

/// <summary>Un pezzo di parola col suo tempo, quando la fonte divide le parole lunghe in sillabe.</summary>
public sealed record TimedSyllable(
    [property: JsonPropertyName("text")] string Text,
    [property: JsonPropertyName("start")] double Start,
    [property: JsonPropertyName("duration")] double Duration)
{
    [JsonIgnore] public double End => Start + Duration;
}

public sealed record TimedWord
{
    [JsonPropertyName("text")] public string Text { get; init; }
    [JsonPropertyName("start")] public double Start { get; init; }
    [JsonPropertyName("duration")] public double Duration { get; init; }
    /// <summary>Le sillabe della parola coi loro tempi, quando la fonte le dà e sono più d'una; vuoto se no.</summary>
    [JsonPropertyName("syllables")] public IReadOnlyList<TimedSyllable> Syllables { get; init; }
    [JsonIgnore] public double End => Start + Duration;

    [JsonConstructor]
    public TimedWord(string text, double start, double duration, IReadOnlyList<TimedSyllable>? syllables = null)
    {
        Text = text; Start = start; Duration = duration; Syllables = syllables ?? [];
    }

    /// <summary>
    /// Quanto della parola è già cantato a un certo istante, da 0 a 1. Con le sillabe segue loro (una sillaba tenuta
    /// a lungo non corre come le altre), pesate per quante lettere hanno; senza, va dritta dall'inizio alla fine.
    /// </summary>
    public double Progress(double time)
    {
        if (time <= Start) return 0;
        if (time >= End) return 1;
        if (Syllables.Count <= 1) return Duration > 0 ? Math.Min(1, (time - Start) / Duration) : 1;
        static double Size(TimedSyllable s) => Math.Max(1, new StringInfo(s.Text).LengthInTextElements);
        var total = Syllables.Sum(Size);
        var sung = 0.0;
        foreach (var syllable in Syllables)
        {
            var size = Size(syllable);
            if (time >= syllable.End) { sung += size; continue; }
            if (time > syllable.Start && syllable.Duration > 0) sung += size * (time - syllable.Start) / syllable.Duration;
            break;
        }
        return Math.Min(1, Math.Max(0, sung / total));
    }

    public bool Equals(TimedWord? other) =>
        other is not null && Text == other.Text && Start.Equals(other.Start) && Duration.Equals(other.Duration) && Syllables.SequenceEqual(other.Syllables);

    public override int GetHashCode() => HashCode.Combine(Text, Start, Duration);
}

/// <summary>
/// Chi canta una riga, nei duetti: la prima voce, la seconda, o tutti insieme. Le fonti numerano le persone
/// (<c>v1</c>, <c>v2</c>, <c>v3</c>…): la prima resta <c>v1</c>, le altre si alternano fra <c>v2</c> e <c>v1</c>,
/// perché sullo schermo le parti sono due, una per lato.
/// </summary>
[JsonConverter(typeof(JsonStringEnumConverter<LyricVoice>))]
public enum LyricVoice
{
    [JsonStringEnumMemberName("v1")] V1,
    [JsonStringEnumMemberName("v2")] V2,
    [JsonStringEnumMemberName("group")] Group,
}

/// <summary>I cori sotto la voce principale di una riga, coi loro tempi.</summary>
public sealed record BackgroundVocals
{
    [JsonPropertyName("start")] public double Start { get; init; }
    [JsonPropertyName("end")] public double End { get; init; }
    [JsonPropertyName("words")] public IReadOnlyList<TimedWord> Words { get; init; }
    [JsonIgnore] public string Text => string.Join(" ", Words.Select(w => w.Text));

    [JsonConstructor]
    public BackgroundVocals(double start, double end, IReadOnlyList<TimedWord> words)
    {
        Start = start; End = end; Words = words;
    }

    public bool Equals(BackgroundVocals? other) =>
        other is not null && Start.Equals(other.Start) && End.Equals(other.End) && Words.SequenceEqual(other.Words);

    public override int GetHashCode() => HashCode.Combine(Start, End, Words.Count);
}

public sealed record TimedLine
{
    [JsonPropertyName("start")] public double Start { get; init; }
    [JsonPropertyName("end")] public double End { get; init; }
    [JsonPropertyName("words")] public IReadOnlyList<TimedWord> Words { get; init; }
    /// <summary>Quando la fonte dice che la frase è finita (in LRC una riga vuota col suo tempo subito dopo), se lo dice.</summary>
    [JsonPropertyName("closed")] public double? Closed { get; init; }
    /// <summary>Chi la canta, se la fonte lo dice.</summary>
    [JsonPropertyName("voice")] public LyricVoice? Voice { get; init; }
    /// <summary>I cori che le stanno sotto, se ci sono.</summary>
    [JsonPropertyName("background")] public BackgroundVocals? Background { get; init; }
    [JsonIgnore] public string Text => string.Join(" ", Words.Select(w => w.Text));

    [JsonConstructor]
    public TimedLine(double start, double end, IReadOnlyList<TimedWord> words, double? closed = null, LyricVoice? voice = null,
        BackgroundVocals? background = null)
    {
        Start = start; End = end; Words = words; Closed = closed; Voice = voice; Background = background;
    }

    public bool Equals(TimedLine? other) =>
        other is not null && Start.Equals(other.Start) && End.Equals(other.End) && Words.SequenceEqual(other.Words) &&
        Closed == other.Closed && Voice == other.Voice && Equals(Background, other.Background);

    public override int GetHashCode() => HashCode.Combine(Start, End, Words.Count, Closed, Voice);
}

/// <summary>Una riga della colonna: una frase, oppure una pausa strumentale lunga.</summary>
public abstract record LyricRow
{
    LyricRow() { }

    public abstract double Start { get; }

    /// <summary>Una frase.</summary>
    public sealed record Line(TimedLine Value) : LyricRow
    {
        public override double Start => Value.Start;
    }

    /// <summary>Una pausa strumentale lunga.</summary>
    public sealed record Pause(double Start, double End) : LyricRow
    {
        public override double Start { get; } = Start;
    }
}

public sealed record Lyrics
{
    [JsonPropertyName("lines")] public IReadOnlyList<TimedLine> Lines { get; init; }
    /// <summary>Vero se il tempo delle parole viene dalla fonte; falso se l'abbiamo stimato dal tempo della riga.</summary>
    [JsonPropertyName("wordTimingIsReal")] public bool WordTimingIsReal { get; init; }
    /// <summary>
    /// Dove comincia ogni strofa (indici in <see cref="Lines"/>), quando la fonte lo dice: nel testo senza tempi con le
    /// righe vuote, in TTML coi blocchi. Vuoto se non si sa: allora le strofe si deducono dai silenzi.
    /// </summary>
    [JsonPropertyName("stanzaStarts")] public IReadOnlyList<int> StanzaStarts { get; init; } = [];
    /// <summary>Da chi viene il testo, quando la fonte chiede di essere citata dove lo si mostra.</summary>
    [JsonPropertyName("credit")] public string? Credit { get; init; }

    [JsonIgnore] public bool IsEmpty => Lines.Count == 0;

    [JsonConstructor]
    public Lyrics(IReadOnlyList<TimedLine> lines, bool wordTimingIsReal)
    {
        Lines = lines; WordTimingIsReal = wordTimingIsReal;
    }

    /// <summary>Vero se le righe sono di più voci: allora chi disegna può metterle da due lati.</summary>
    [JsonIgnore] public bool HasSeveralVoices => Lines.Where(l => l.Voice is not null).Select(l => l.Voice).Distinct().Count() > 1;

    /// <summary>
    /// Le strofe del testo, come intervalli di righe (inizio compreso, fine esclusa): quelle dette dalla fonte, se ci
    /// sono; se no un silenzio più lungo del solito fra una riga e l'altra apre una strofa nuova. Una strofa troppo
    /// lunga per stare sullo schermo si divide al suo silenzio più lungo.
    /// </summary>
    public IReadOnlyList<Range> Stanzas(int maxLines = 6, int maxWords = 30)
    {
        if (Lines.Count == 0) return [];
        var gaps = Enumerable.Range(0, Lines.Count - 1).Select(i => Math.Max(0, Lines[i + 1].Start - Lines[i].End)).ToList();
        var cuts = new SortedSet<int> { 0 };
        var known = StanzaStarts.Where(s => s > 0 && s < Lines.Count).ToList();
        cuts.UnionWith(known);
        if (known.Count == 0 && gaps.Count > 0)
        {
            var usual = gaps.Order().ElementAt(gaps.Count / 2);
            var wide = Math.Max(1.8, usual * 2.4 + 0.4);
            for (var i = 0; i < gaps.Count; i++) if (gaps[i] >= wide) cuts.Add(i + 1);
        }
        // un silenzio davvero lungo divide sempre, anche dentro una strofa della fonte
        for (var i = 0; i < gaps.Count; i++) if (gaps[i] >= LongPause + 1) cuts.Add(i + 1);
        var edges = cuts.ToList();
        edges.Add(Lines.Count);
        var queue = new LinkedList<(int Lower, int Upper)>();
        for (var i = 0; i < edges.Count - 1; i++) queue.AddLast((edges[i], edges[i + 1]));
        var out_ = new List<Range>();
        while (queue.Count > 0)
        {
            var range = queue.First!.Value;
            queue.RemoveFirst();
            var count = range.Upper - range.Lower;
            var words = 0;
            for (var i = range.Lower; i < range.Upper; i++) words += Lines[i].Words.Count;
            if (!(count > 1 && (count > maxLines || words > maxWords))) { out_.Add(range.Lower..range.Upper); continue; }
            // il taglio migliore: un silenzio lungo, e non troppo vicino a un bordo
            int best = range.Lower + count / 2;
            var bestScore = -1.0;
            for (var i = range.Lower + 1; i < range.Upper; i++)
            {
                var balance = 1 - Math.Abs((double)(i - range.Lower) / count - 0.5);
                var score = (gaps[i - 1] + 0.3) * balance;
                if (score > bestScore) { bestScore = score; best = i; }
            }
            queue.AddFirst((best, range.Upper));
            queue.AddFirst((range.Lower, best));
        }
        return out_;
    }

    /// <summary>Una pausa conta come riga solo se è lunga: sotto questa soglia la frase cantata resta accesa.</summary>
    public const double LongPause = 3.2;
    /// <summary>La pausa comincia un attimo dopo la fine della frase e finisce un attimo prima della prossima.</summary>
    internal const double PauseLead = 1.0, PauseTail = 0.3;

    /// <summary>Le righe da mostrare, con le pause lunghe in mezzo (anche prima della prima frase).</summary>
    public IReadOnlyList<LyricRow> Rows(double? trackDuration = null)
    {
        var out_ = new List<LyricRow>();
        if (Lines.Count > 0 && Lines[0].Start > LongPause + PauseTail)
            out_.Add(new LyricRow.Pause(0, Lines[0].Start - PauseTail));
        for (var i = 0; i < Lines.Count; i++)
        {
            var line = Lines[i];
            out_.Add(new LyricRow.Line(line));
            double? next = i + 1 < Lines.Count ? Lines[i + 1].Start : trackDuration;
            // la fine della frase: quella detta dalla fonte, se la dice; se no una stima prudente
            var end = WordTimingIsReal ? line.End : Math.Max(line.End, line.Closed ?? SungEnd(line));
            if (next is double n && n - end > LongPause)
                out_.Add(new LyricRow.Pause(end + PauseLead, n - PauseTail));
        }
        return out_;
    }

    /// <summary>Quanto dura, a orecchio, una sillaba cantata piano.</summary>
    internal const double SlowSyllable = 0.7;

    /// <summary>
    /// Fin dove si può star certi che una frase coi tempi stimati sia finita. La fine stimata delle parole arriva spesso
    /// troppo presto, perché la stima non sa quando il cantante tiene le note: una pausa che partiva da lì spegneva la
    /// riga mentre la si cantava ancora (su 79 canzoni coi tempi veri, il 51% delle pause partiva prima della fine
    /// della frase, di un secondo e mezzo a metà). Si prende il più tardi fra la fine stimata e un canto lento, 0,7
    /// secondi per sillaba: lì le pause partite presto scendono al 19%, e restano mostrate tre pause vere su quattro.
    /// Se dopo non resta una pausa lunga, la riga resta accesa fino alla prossima.
    /// </summary>
    internal static double SungEnd(TimedLine line)
    {
        var weight = line.Words.Sum(w => WordTiming.Weight(w.Text));
        return Math.Max(line.End, line.Start + weight * SlowSyllable);
    }

    /// <summary>
    /// L'indice della riga in corso a un certo istante (-1 prima di tutto). <paramref name="lead"/> la fa partire un filo
    /// prima. Scorre tutte le righe: per chiederlo spesso c'è <see cref="LyricsClock"/>, che cerca a metà e dice anche
    /// quando cambia.
    /// </summary>
    public static int Index(IReadOnlyList<LyricRow> rows, double time, double lead = 0.12)
    {
        var index = -1;
        for (var i = 0; i < rows.Count; i++)
        {
            var start = rows[i] switch { LyricRow.Line l => l.Value.Start - lead, LyricRow.Pause p => p.Start, _ => 0 };
            if (time >= start) index = i; else break;
        }
        return index;
    }

    public bool Equals(Lyrics? other) =>
        other is not null && Lines.SequenceEqual(other.Lines) && WordTimingIsReal == other.WordTimingIsReal &&
        StanzaStarts.SequenceEqual(other.StanzaStarts) && Credit == other.Credit;

    public override int GetHashCode() => HashCode.Combine(Lines.Count, WordTimingIsReal, Credit);
}

/// <summary>Che testo c'è per un brano.</summary>
[JsonConverter(typeof(LyricsResultConverter))]
public abstract record LyricsResult
{
    LyricsResult() { }

    /// <summary>Righe a tempo (e parole, vere o stimate).</summary>
    public sealed record Synced(Lyrics Lyrics) : LyricsResult;
    /// <summary>Il testo c'è ma senza tempi: si può solo leggere.</summary>
    public sealed record Plain(string Text) : LyricsResult;
    /// <summary>Il brano è strumentale.</summary>
    public sealed record InstrumentalCase : LyricsResult;
    /// <summary>Niente.</summary>
    public sealed record NoneCase : LyricsResult;

    public static readonly LyricsResult Instrumental = new InstrumentalCase();
    public static readonly LyricsResult None = new NoneCase();
}

/// <summary>Il JSON di <see cref="LyricsResult"/> come lo scrive Swift: <c>{"synced":{"_0":…}}</c>, <c>{"none":{}}</c>.</summary>
internal sealed class LyricsResultConverter : JsonConverter<LyricsResult>
{
    public override LyricsResult Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        using var doc = JsonDocument.ParseValue(ref reader);
        var root = doc.RootElement;
        if (root.ValueKind != JsonValueKind.Object) throw new JsonException("Not a lyrics result.");
        foreach (var property in root.EnumerateObject())
        {
            switch (property.Name)
            {
                case "synced":
                    var lyrics = property.Value.GetProperty("_0").Deserialize<Lyrics>(options) ?? throw new JsonException("Missing lyrics.");
                    return new LyricsResult.Synced(lyrics);
                case "plain":
                    return new LyricsResult.Plain(property.Value.GetProperty("_0").GetString() ?? "");
                case "instrumental":
                    return LyricsResult.Instrumental;
                case "none":
                    return LyricsResult.None;
            }
        }
        throw new JsonException("Unknown lyrics result.");
    }

    public override void Write(Utf8JsonWriter writer, LyricsResult value, JsonSerializerOptions options)
    {
        writer.WriteStartObject();
        switch (value)
        {
            case LyricsResult.Synced s:
                writer.WriteStartObject("synced");
                writer.WritePropertyName("_0");
                JsonSerializer.Serialize(writer, s.Lyrics, options);
                writer.WriteEndObject();
                break;
            case LyricsResult.Plain p:
                writer.WriteStartObject("plain");
                writer.WriteString("_0", p.Text);
                writer.WriteEndObject();
                break;
            case LyricsResult.InstrumentalCase:
                writer.WriteStartObject("instrumental");
                writer.WriteEndObject();
                break;
            default:
                writer.WriteStartObject("none");
                writer.WriteEndObject();
                break;
        }
        writer.WriteEndObject();
    }
}
