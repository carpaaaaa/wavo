// Traduzione di Packages/PlayerCore/Sources/PlayerCore/Lyrics/LyricsClock.swift e LyricsOffsets.swift.
using System.Text.Json.Serialization;

namespace PlayerCore;

/// <summary>
/// A che punto del testo si è, data la posizione di riproduzione: riga, parola, quanto della parola è cantato, e
/// quando cambierà qualcosa. Con l'ultimo dato chi disegna si sveglia al momento giusto invece di chiedere di continuo.
///
/// Si costruisce una volta per testo (prepara le tavole dei tempi) e poi si interroga quante volte si vuole: ogni
/// risposta cerca a metà, non scorre le righe.
/// </summary>
public sealed class LyricsClock
{
    public sealed record State
    {
        /// <summary>La riga in corso in <c>Lyrics.Lines</c>; -1 prima della prima.</summary>
        public int Line { get; init; }
        /// <summary>La parola in corso nella riga; -1 se la riga è accesa ma la prima parola non è ancora cominciata.</summary>
        public int Word { get; init; }
        /// <summary>Quanto della parola è già cantato, da 0 a 1 (resta 1 fino alla parola dopo).</summary>
        public double WordProgress { get; init; }
        /// <summary>La riga in corso in <see cref="Rows"/>, pause comprese; -1 prima di tutto.</summary>
        public int Row { get; init; }
        /// <summary>La parola in corso nei cori della riga; -1 se non ce ne sono o non sono cominciati.</summary>
        public int BackgroundWord { get; init; }
        public double BackgroundProgress { get; init; }
        /// <summary>La posizione di riproduzione a cui cambierà riga o parola; <c>null</c> se non cambia più niente.</summary>
        public double? NextChange { get; init; }
    }

    public Lyrics Lyrics { get; }
    /// <summary>Le righe da mostrare, con le pause lunghe (<see cref="PlayerCore.Lyrics.Rows"/>).</summary>
    public IReadOnlyList<LyricRow> Rows { get; }
    /// <summary>Di quanto una riga si accende prima del suo tempo: l'occhio vuole trovarla già lì.</summary>
    public double Lead { get; }

    readonly double[] lineStarts;
    readonly double[] rowStarts;
    readonly double[] changes;

    public LyricsClock(Lyrics lyrics, double? trackDuration = null, double lead = 0.12)
    {
        Lyrics = lyrics;
        Lead = lead;
        Rows = lyrics.Rows(trackDuration);

        // le tavole devono salire sempre: nei duetti due righe possono partire quasi insieme
        var lines = new List<double>();
        var high = double.NegativeInfinity;
        foreach (var line in lyrics.Lines)
        {
            high = Math.Max(high, line.Start - lead);
            lines.Add(high);
        }
        lineStarts = lines.ToArray();

        var rows = new List<double>();
        high = double.NegativeInfinity;
        foreach (var row in Rows)
        {
            var start = row is LyricRow.Line l ? l.Value.Start - lead : row.Start;
            high = Math.Max(high, start);
            rows.Add(high);
        }
        rowStarts = rows.ToArray();

        var all = new List<double>(lineStarts);
        all.AddRange(rowStarts);
        foreach (var line in lyrics.Lines)
        {
            all.AddRange(line.Words.Select(w => w.Start));
            if (line.Background is { } background) all.AddRange(background.Words.Select(w => w.Start));
        }
        all.Sort();
        changes = all.ToArray();
    }

    /// <summary>
    /// Chi si sveglia all'istante detto da <c>NextChange</c> deve trovare il cambio già fatto: sommando e togliendo le
    /// correzioni i conti possono restare un soffio sotto, e allora si resterebbe a chiedere sempre lo stesso istante.
    /// </summary>
    internal const double Tolerance = 0.0005;

    /// <summary>Lo stato a una posizione di riproduzione, con le correzioni di tempo del brano.</summary>
    public State StateAt(double position, LyricsOffsets? offsets = null)
    {
        var shift = (offsets ?? LyricsOffsets.Zero).Seconds;
        var time = position + shift;
        var probe = time + Tolerance;
        var line = Last(lineStarts, probe);
        var row = Last(rowStarts, probe);
        int word = -1, backgroundWord = -1;
        double progress = 0, backgroundProgress = 0;
        if (line >= 0)
        {
            var current = Lyrics.Lines[line];
            (word, progress) = Word(current.Words, probe, time);
            if (current.Background is { } background) (backgroundWord, backgroundProgress) = Word(background.Words, probe, time);
        }
        double? next = First(changes, probe) is int i ? changes[i] - shift : null;
        return new State
        {
            Line = line, Word = word, WordProgress = progress, Row = row, BackgroundWord = backgroundWord,
            BackgroundProgress = backgroundProgress, NextChange = next,
        };
    }

    /// <summary>Tutte le righe che si stanno cantando in quell'istante: nei duetti possono essere due, una sopra l'altra.</summary>
    public IReadOnlyList<int> ActiveLines(double position, LyricsOffsets? offsets = null)
    {
        var time = position + (offsets ?? LyricsOffsets.Zero).Seconds;
        var latest = Last(lineStarts, time + Tolerance);
        if (latest < 0) return [];
        var out_ = new List<int>();
        // le voci che si accavallano sono vicine: basta guardare poche righe indietro
        for (var i = Math.Max(0, latest - 4); i <= latest; i++)
        {
            var line = Lyrics.Lines[i];
            var end = Math.Max(line.End, line.Background?.End ?? line.End);
            if (i == latest || time < end) out_.Add(i);
        }
        return out_;
    }

    /// <summary>La parola in corso fra <paramref name="words"/> (in ordine di tempo) e quanto è cantata.</summary>
    static (int Index, double Progress) Word(IReadOnlyList<TimedWord> words, double probe, double time)
    {
        int low = 0, high = words.Count;
        while (low < high)
        {
            var mid = (low + high) / 2;
            if (words[mid].Start <= probe) low = mid + 1; else high = mid;
        }
        var index = low - 1;
        return index < 0 ? (-1, 0) : (index, words[index].Progress(time));
    }

    /// <summary>L'ultimo indice con un valore non oltre <paramref name="time"/> in una tavola che sale; -1 se non c'è.</summary>
    internal static int Last(IReadOnlyList<double> sorted, double time)
    {
        int low = 0, high = sorted.Count;
        while (low < high)
        {
            var mid = (low + high) / 2;
            if (sorted[mid] <= time) low = mid + 1; else high = mid;
        }
        return low - 1;
    }

    /// <summary>Il primo indice con un valore oltre <paramref name="time"/> in una tavola che sale; <c>null</c> se non c'è.</summary>
    internal static int? First(IReadOnlyList<double> sorted, double time)
    {
        var index = Last(sorted, time) + 1;
        return index < sorted.Count ? index : null;
    }
}

/// <summary>
/// Di quanto spostare il testo rispetto alla posizione di riproduzione.
///
/// Il tempo del testo è <c>posizione + UserMs - OutputLatencyMs</c>:
/// <list type="bullet">
/// <item><c>UserMs</c> è la correzione fatta a mano per quel brano: positiva fa arrivare il testo prima, negativa dopo;</item>
/// <item><c>OutputLatencyMs</c> è il ritardo con cui l'audio arriva alle orecchie (cuffie senza filo, casse in rete):
/// quello che si sente è indietro di tanto rispetto alla posizione, e il testo deve stare con quello che si sente.</item>
/// </list>
/// </summary>
public sealed record LyricsOffsets(
    [property: JsonPropertyName("userMs")] int UserMs = 0,
    [property: JsonPropertyName("outputLatencyMs")] int OutputLatencyMs = 0)
{
    public static readonly LyricsOffsets Zero = new();

    /// <summary>Lo spostamento in secondi da sommare alla posizione per avere il tempo del testo.</summary>
    [JsonIgnore] public double Seconds => (UserMs - OutputLatencyMs) / 1000.0;
}

/// <summary>
/// Le correzioni di tempo: una per brano (in millisecondi, per chiave del brano) e il ritardo d'uscita, uno per tutti.
/// Stanno in un file JSON nella cartella data; senza cartella restano in memoria.
/// </summary>
public sealed class LyricsOffsetStore
{
    /// <summary>Oltre un minuto non è una correzione: è un altro testo.</summary>
    public const int LimitMs = 60_000;

    internal sealed class Saved
    {
        [JsonPropertyName("schema")] public int Schema { get; set; } = 1;
        [JsonPropertyName("outputLatencyMs")] public int OutputLatencyMs { get; set; }
        [JsonPropertyName("tracks")] public Dictionary<string, int> Tracks { get; set; } = new();
    }

    readonly object gate = new();
    readonly Saved saved;
    readonly string? file;

    public LyricsOffsetStore(string? directory)
    {
        file = directory is null ? null : Path.Combine(directory, "lyrics-offsets.json");
        saved = (file is null ? null : DiskJson.Read<Saved>(file)) ?? new Saved();
    }

    /// <summary>La correzione fatta a mano per un brano, in millisecondi (0 se non c'è).</summary>
    public int UserOffsetMs(string trackKey)
    {
        lock (gate) return saved.Tracks.TryGetValue(trackKey, out var ms) ? ms : 0;
    }

    /// <summary>Salva la correzione di un brano. Zero la toglie.</summary>
    public void SetUserOffsetMs(int ms, string trackKey)
    {
        lock (gate)
        {
            var clamped = Math.Min(LimitMs, Math.Max(-LimitMs, ms));
            if (clamped == 0) saved.Tracks.Remove(trackKey); else saved.Tracks[trackKey] = clamped;
            Persist();
        }
    }

    /// <summary>Il ritardo d'uscita, uguale per tutti i brani.</summary>
    public int OutputLatencyMs
    {
        get { lock (gate) return saved.OutputLatencyMs; }
    }

    public void SetOutputLatencyMs(int ms)
    {
        lock (gate)
        {
            saved.OutputLatencyMs = Math.Min(LimitMs, Math.Max(0, ms));
            Persist();
        }
    }

    /// <summary>Tutto quello che serve a <see cref="LyricsClock"/> per un brano.</summary>
    public LyricsOffsets Offsets(string trackKey)
    {
        lock (gate) return new LyricsOffsets(saved.Tracks.TryGetValue(trackKey, out var ms) ? ms : 0, saved.OutputLatencyMs);
    }

    void Persist()
    {
        if (file is not null) DiskJson.Write(saved, file);
    }
}

/// <summary>Una correzione proposta, non misurata.</summary>
/// <param name="OffsetMs">Da mettere in <c>LyricsOffsets.UserMs</c>: negativa se il testo deve arrivare dopo.</param>
/// <param name="IsGuess">Sempre vero: viene solo dalla differenza di durata, e chi la mostra deve dirlo e lasciarla correggere.</param>
/// <param name="Difference">Di quanto l'audio dura più del brano a cui appartiene il testo, in secondi.</param>
public sealed record OffsetGuess(int OffsetMs, bool IsGuess, double Difference);

/// <summary>
/// Quando l'audio che suona non dura quanto il brano del testo: un video con un'introduzione parlata, un'edizione
/// con qualche secondo in più all'inizio. Tutto il testo allora è spostato di quella differenza, più o meno.
/// </summary>
public static class DurationOffset
{
    /// <summary>
    /// Sotto il secondo e mezzo è la solita differenza fra edizioni dello stesso audio (silenzio in coda); sopra i
    /// trenta non è più un'introduzione: è un altro brano, o un'altra versione, e spostare il testo non lo aggiusta.
    /// </summary>
    public const double RangeLower = 1.5, RangeUpper = 30.0;

    /// <summary>
    /// La correzione da proporre, pensando che i secondi in più (o in meno) stiano all'inizio. È un'ipotesi: i secondi
    /// in più possono stare anche in coda, e allora il testo andava bene com'era.
    /// </summary>
    public static OffsetGuess? Guess(double? audioDuration, double? lyricsDuration)
    {
        if (audioDuration is not double audio || lyricsDuration is not double lyrics || audio <= 0 || lyrics <= 0) return null;
        var difference = audio - lyrics;
        if (Math.Abs(difference) < RangeLower || Math.Abs(difference) > RangeUpper) return null;
        // audio più lungo: il canto comincia dopo, quindi il testo va ritardato
        return new OffsetGuess(Text.RoundInt(-difference * 1000), true, difference);
    }
}
