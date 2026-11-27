// Traduzione di Packages/PlayerCore/Sources/PlayerCore/Lyrics/LRC.swift.
using System.Globalization;
using System.Text;

namespace PlayerCore;

public static class Lrc
{
    /// <summary>
    /// Legge un testo in formato LRC (<c>[mm:ss.xx] frase</c>, anche con più tempi sulla stessa riga e con i tempi
    /// delle parole <c>&lt;mm:ss.xx&gt;</c>). Le righe vuote col tempo sono il segno di una pausa: chiudono la frase prima.
    /// </summary>
    public static Lyrics Parse(string text, double? trackDuration = null)
    {
        var entries = new List<(double Time, string Body)>();
        foreach (var raw in PlayerCore.Text.Lines(text))
        {
            var rest = raw.TrimStart(' ', '\t');
            var times = new List<double>();
            while (LeadingTag(rest, '[', ']') is var (time, after)) { times.Add(time); rest = after.TrimStart(' '); }
            if (times.Count == 0) continue;
            var body = PlayerCore.Text.TrimSpaces(rest);
            foreach (var t in times) entries.Add((t, body));
        }
        entries = entries.OrderBy(e => e.Time).ToList();

        double Next(int i, double time) =>
            i + 1 < entries.Count ? entries[i + 1].Time : (trackDuration is double d ? Math.Max(d, time + 1) : time + 5);

        // quanto tempo ha ogni riga cantata e quanto pesa (in sillabe): serve a capire a che passo si canta lì attorno
        var room = new Dictionary<int, int>();
        var measures = new List<(double Available, double Weight)>();
        for (var i = 0; i < entries.Count; i++)
        {
            var entry = entries[i];
            if (entry.Body.Length == 0) continue;
            var texts = PlayerCore.Text.Words(entry.Body);
            room[i] = measures.Count;
            measures.Add((Math.Max(0.3, Next(i, entry.Time) - entry.Time), texts.Sum(WordTiming.Weight)));
        }

        var lines = new List<TimedLine>();
        bool real = false, estimated = false;
        for (var i = 0; i < entries.Count; i++)
        {
            var entry = entries[i];
            if (entry.Body.Length == 0) continue;
            var available = Math.Max(0.3, Next(i, entry.Time) - entry.Time);
            if (TaggedWords(entry.Body, entry.Time, entry.Time + available) is { Count: > 0 } tagged)
            {
                real = true;
                lines.Add(new TimedLine(entry.Time, tagged[^1].End, tagged));
            }
            else
            {
                var texts = PlayerCore.Text.Words(entry.Body);
                if (texts.Count == 0) continue;
                estimated = true;
                var pace = room.TryGetValue(i, out var r) ? WordTiming.Pace(r, measures) : null;
                var words = WordTiming.Estimate(texts, entry.Time, available, pace);
                lines.Add(new TimedLine(entry.Time, words[^1].End, words));
            }
            if (i + 1 < entries.Count && entries[i + 1].Body.Length == 0) lines[^1] = lines[^1] with { Closed = entries[i + 1].Time };
        }
        return new Lyrics(lines, real && !estimated);
    }

    /// <summary>
    /// Un tempo fra due segni in testa alla stringa: <c>[01:23.45]</c> o <c>&lt;01:23.45&gt;</c>. Le etichette come
    /// <c>[ar:Nome]</c> non lo sono.
    /// </summary>
    internal static (double Time, string After)? LeadingTag(string s, char open, char close)
    {
        if (s.Length == 0 || s[0] != open) return null;
        var end = s.IndexOf(close);
        if (end < 0) return null;
        if (Seconds(s[1..end]) is not double time) return null;
        return (time, s[(end + 1)..]);
    }

    /// <summary><c>mm:ss</c>, <c>mm:ss.xx</c>, <c>mm:ss.xxx</c>, <c>mm:ss:xx</c>.</summary>
    internal static double? Seconds(string s)
    {
        var parts = s.Split(':');
        if (parts.Length is not (2 or 3) || PlayerCore.Text.Int(parts[0]) is not long minutes || minutes < 0) return null;
        if (parts.Length == 3)
        {
            if (PlayerCore.Text.Int(parts[1]) is not long sec || PlayerCore.Text.Int(parts[2]) is not long frac || sec < 0 || frac < 0) return null;
            return minutes * 60 + sec + frac / Math.Pow(10, parts[2].Length);
        }
        if (!parts[1].All(c => char.IsNumber(c) || c == '.') || PlayerCore.Text.Double(parts[1]) is not double seconds || seconds < 0) return null;
        return minutes * 60 + seconds;
    }

    /// <summary>Le parole coi loro tempi, se la riga li porta (<c>&lt;00:12.30&gt;parola &lt;00:12.80&gt;parola</c>).</summary>
    internal static List<TimedWord>? TaggedWords(string body, double lineStart, double lineEnd)
    {
        if (!body.Contains('<')) return null;
        var pieces = new List<(double Time, string Text)>();
        var rest = body;
        var pending = lineStart;
        var buffer = new StringBuilder();
        var found = false;
        while (rest.Length > 0)
        {
            if (rest[0] == '<' && LeadingTag(rest, '<', '>') is var (time, after))
            {
                var piece = PlayerCore.Text.TrimSpaces(buffer.ToString());
                if (piece.Length > 0) pieces.Add((pending, piece));
                buffer.Clear(); pending = time; rest = after; found = true;
            }
            else { buffer.Append(rest[0]); rest = rest[1..]; }
        }
        var last = PlayerCore.Text.TrimSpaces(buffer.ToString());
        if (last.Length > 0) pieces.Add((pending, last));
        if (!found || pieces.Count == 0) return null;
        var words = new List<TimedWord>();
        for (var i = 0; i < pieces.Count; i++)
        {
            var piece = pieces[i];
            var end = i + 1 < pieces.Count ? pieces[i + 1].Time : Math.Min(lineEnd, piece.Time + 1.6);
            // un pezzo può contenere più parole: si dividono il suo tempo secondo il peso
            var texts = piece.Text.Split(' ', StringSplitOptions.RemoveEmptyEntries).ToList();
            words.AddRange(WordTiming.Spread(texts, piece.Time, Math.Max(0.08, end - piece.Time), i + 1 == pieces.Count));
        }
        return words;
    }
}

public static class WordTiming
{
    /// <summary>Quanto dura, a orecchio, una sillaba cantata.</summary>
    internal const double Syllable = 0.27;
    /// <summary>Quando alla riga resta molto più tempo di quanto serve per cantarla, la frase finisce prima e il resto è pausa.</summary>
    internal const double Stretch = 1.4;

    /// <summary>
    /// Stima il tempo di ogni parola dentro una riga di cui si sa solo l'inizio e quanto tempo ha a disposizione.
    /// <paramref name="pace"/> è quanto dura una sillaba nelle righe lì attorno (<see cref="Pace"/>), se si sa. Una riga
    /// con meno sillabe delle vicine nello stesso tempo non le canta più piano: finisce prima e poi c'è il respiro.
    /// Senza questo le sue parole venivano stese fino alla riga dopo e arrivavano in ritardo (segnalato il 18
    /// novembre 2026: «a volte c'è un po' di delay con il testo»). Non rallenta mai rispetto alla stima senza.
    /// </summary>
    public static List<TimedWord> Estimate(IReadOnlyList<string> texts, double start, double available, double? pace = null)
    {
        var weight = texts.Sum(Weight);
        var natural = weight * Syllable + 0.2;
        var room = Math.Max(0.3, available - 0.12);
        var duration = Math.Min(room, Math.Max(Math.Min(room, natural), Math.Min(room, natural * Stretch)));
        if (pace is double p) duration = Math.Min(duration, Math.Max(0.3, weight * p * 1.05 + 0.1));
        return Spread(texts, start, duration, hold: true);
    }

    /// <summary>
    /// A che passo si canta attorno a una riga, in secondi per sillaba: fra le righe vicine (tre prima, tre dopo, lei
    /// compresa) si guarda quanto tempo hanno per sillaba, e si prende un valore basso (il terzo più stretto su dieci):
    /// le righe più piene sono quelle cantate senza pause, e dicono il passo vero. Niente se non ci sono righe.
    /// </summary>
    public static double? Pace(int index, IReadOnlyList<(double Available, double Weight)> lines)
    {
        List<double> Ratios(int from, int to)
        {
            var out_ = new List<double>();
            for (var i = from; i < to; i++) if (lines[i].Weight >= 2) out_.Add(lines[i].Available / lines[i].Weight);
            out_.Sort();
            return out_;
        }
        if (index < 0 || index >= lines.Count) return null;
        var near = Ratios(Math.Max(0, index - 3), Math.Min(lines.Count, index + 4));
        // poche righe attorno: si guarda tutta la canzone
        if (near.Count < 3) near = Ratios(0, lines.Count);
        if (near.Count == 0) return null;
        return Math.Min(0.45, Math.Max(0.11, near[(int)((near.Count - 1) * 0.3)]));
    }

    /// <summary>Divide una durata fra le parole secondo il peso; l'ultima tiene la nota un po' di più.</summary>
    internal static List<TimedWord> Spread(IReadOnlyList<string> texts, double start, double duration, bool hold)
    {
        if (texts.Count == 0) return [];
        var weights = texts.Select(Weight).ToArray();
        if (hold) weights[^1] *= 1.3;
        var total = weights.Sum();
        var t = start;
        var out_ = new List<TimedWord>(texts.Count);
        for (var i = 0; i < texts.Count; i++)
        {
            var d = duration * weights[i] / total;
            out_.Add(new TimedWord(texts[i], t, d));
            t += d;
        }
        return out_;
    }

    static readonly HashSet<string> Vowels =
        ["a", "e", "i", "o", "u", "y", "à", "á", "â", "ä", "è", "é", "ê", "ë", "ì", "í", "î", "ï", "ò", "ó", "ô", "ö", "ù", "ú", "û", "ü"];

    /// <summary>Il peso di una parola: le sillabe stimate (gruppi di vocali), almeno una, più un respiro dopo la punteggiatura.</summary>
    public static double Weight(string word)
    {
        var groups = 0;
        var inVowels = false;
        var letters = 0;
        var lowered = word.ToLowerInvariant().Normalize(NormalizationForm.FormC);
        var elements = StringInfo.GetTextElementEnumerator(lowered);
        while (elements.MoveNext())
        {
            var ch = (string)elements.Current;
            var rune = Rune.GetRuneAt(ch, 0);
            if (Rune.IsLetter(rune) || Rune.IsNumber(rune)) letters++;
            var isVowel = Vowels.Contains(ch);
            if (isVowel && !inVowels) groups++;
            inVowels = isVowel;
        }
        // lingue senza vocali latine (o sigle): si va a lettere
        var w = groups > 0 ? groups : Math.Max(1, letters / 2.5);
        if (letters > 0 && word.Length > 0 && ",;:.!?…".Contains(word[^1])) w += 0.35;
        return Math.Max(1, w);
    }
}
