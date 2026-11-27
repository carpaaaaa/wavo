// Traduzione di Packages/PlayerCore/Sources/PlayerCore/Lyrics/LRCVersions.swift.
using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;
using PlayerModels;

namespace PlayerCore;

/// <summary>
/// Su lrclib.net lo stesso brano ha spesso molte voci, quasi tutte copie di poche sincronizzazioni fatte a mano, e la
/// domanda precisa (<c>/api/get</c>) dà la più copiata, anche quando è sbagliata. Con «Start A Riot» (19 novembre 2026:
/// «il testo è molto buggato, o è prima o è dopo») la più copiata aveva 13 righe su 73 spostate da 1 a 4 secondi e
/// righe da cantare in mezzo secondo, mentre due sincronizzazioni fatte da altri andavano d'accordo fra loro.
///
/// Qui le copie si raggruppano (contano le sincronizzazioni, non le copie) e la versione data si cambia solo quando è
/// chiaramente rotta e un'altra è chiaramente sana. Si riparano le righe, non la posizione di tutto il testo: se tutto
/// il testo è avanti o indietro lo dice solo l'audio (provato il 19 novembre sulle anteprime: la mediana delle versioni
/// sembrava aiutare, e con un'altra misura dell'inizio peggiorava).
/// </summary>
public static class LrcVersions
{
    internal sealed record Row(double Time, string Key, double Weight, double Room);

    internal sealed class Family(LrclibRecord record, List<Row> rows, int copies)
    {
        public LrclibRecord Record = record;
        public List<Row> Rows = rows;
        public int Copies = copies;
    }

    /// <summary>Meno di 80 ms a sillaba non si canta (12,5 sillabe al secondo: il rap più veloce sta sotto le 11).</summary>
    internal const double Fastest = 0.08;
    /// <summary>
    /// Due voci sono la stessa sincronizzazione (copia, anche ritoccata o con una riga vuota in più) se, tolto lo
    /// spostamento, quasi tutte le righe stanno entro un decimo.
    /// </summary>
    internal const double CopyTolerance = 0.1;
    /// <summary>Spostata in blocco di più: è un'altra edizione del brano (un'intro diversa), non vota.</summary>
    internal const double OtherEdition = 2.0;
    /// <summary>
    /// Una riga è smentita quando almeno due altre sincronizzazioni, d'accordo fra loro entro mezzo secondo, la mettono
    /// a più di un secondo da dove sta.
    /// </summary>
    internal const double Agree = 0.5, Wrong = 1.0;

    static readonly Regex Stamps = new(@"([\[<])(\d+):(\d+(?:\.\d+)?)([\]>])", RegexOptions.CultureInvariant);
    static readonly Regex WordTags = new("<[^>]*>", RegexOptions.CultureInvariant);

    /// <summary>
    /// La versione da usare: <paramref name="primary"/> (la risposta di <c>/api/get</c>, o la migliore della ricerca), a
    /// meno che sia chiaramente rotta (almeno tre fra righe impossibili da cantare e righe smentite dalle altre) e fra le
    /// altre della stessa edizione ce ne sia una con al massimo un terzo dei suoi difetti.
    /// </summary>
    public static LrclibRecord? Pick(LrclibRecord? primary, IEnumerable<LrclibRecord> among)
    {
        if (primary is null || primary.Instrumental == true || primary.SyncedLyrics is not { Length: > 0 }) return primary;
        var all = Families(new[] { primary }.Concat(among));
        if (all.Count < 2) return primary;
        var mine = all[0];
        var pool = new List<Family> { mine };
        foreach (var f in all.Skip(1))
            if (Relation(mine.Rows, f.Rows) is { } rel && Math.Abs(rel.Shift) <= OtherEdition) pool.Add(f);
        if (pool.Count < 2) return primary;
        var flaws = Enumerable.Range(0, pool.Count).Select(i => Defects(i, pool)).ToList();
        if (flaws[0] < 3) return primary;
        var best = 1;
        for (var i = 2; i < pool.Count; i++)
            if (flaws[i] < flaws[best] || (flaws[i] == flaws[best] && pool[i].Copies > pool[best].Copies)) best = i;
        if (flaws[best] * 3 > flaws[0]) return primary;
        // la versione sana prende il posto della rotta riga per riga, ma il testo resta dove stava nel brano: se l'altra
        // sta tutta un po' più avanti o indietro, chi ha ragione lo dice solo l'audio («Enemy», 19 novembre: cambiando
        // versione senza questo, nell'anteprima l'errore saliva da 0,13 a 0,30 s, perché l'altra stava 0,27 s dopo)
        var chosen = pool[best].Record;
        if (Relation(mine.Rows, pool[best].Rows) is { } shift && Math.Abs(shift.Shift) >= 0.01 && chosen.SyncedLyrics is { } synced)
            chosen = chosen with { SyncedLyrics = Shifted(synced, -shift.Shift) };
        return chosen;
    }

    /// <summary>Il testo LRC con tutti i tempi (delle righe e delle parole) spostati di <paramref name="delta"/> secondi, mai sotto zero.</summary>
    public static string Shifted(string synced, double delta) =>
        Stamps.Replace(synced, m =>
        {
            var minutes = Text.Double(m.Groups[2].Value) ?? 0;
            var seconds = Text.Double(m.Groups[3].Value) ?? 0;
            var t = Math.Max(0, minutes * 60 + seconds + delta);
            return m.Groups[1].Value + Text.Stamp(t) + m.Groups[4].Value;
        });

    /// <summary>
    /// La versione da usare fra la risposta della domanda precisa (<paramref name="primary"/>) e le altre voci dello
    /// stesso brano già filtrate (<see cref="Lrclib.Candidates"/>): se una ha i tempi veri delle parole (prima
    /// <paramref name="primary"/>, poi quella con la durata più vicina, entro 2 s) si parte da lei; poi il controllo delle
    /// versioni rotte (<see cref="Pick"/>).
    /// </summary>
    public static LrclibRecord? Choose(LrclibRecord? primary, IReadOnlyList<LrclibRecord> others, double? duration)
    {
        if (primary?.Instrumental == true) return primary;
        IEnumerable<LrclibRecord> sorted = duration is double d && d > 0
            ? others.OrderBy(r => Math.Abs((r.Duration ?? double.PositiveInfinity) - d))
            : others;
        var pool = (primary is null ? [] : new[] { primary }).Concat(sorted);
        var worded = pool.Where(r => duration is not double dd || dd <= 0 || r.Duration is not double rd || Math.Abs(rd - dd) <= 2)
            .Select(r => r.WithWordTimes).FirstOrDefault(r => r is not null);
        if (worded is not null && Pick(worded, others)?.SyncedLyrics == worded.SyncedLyrics) return worded;
        // il file delle parole ha difetti: non si usa, neanche per il punto in cui mettere il testo (con «Enemy», il 19
        // novembre, il file stava tutto 0,7 s dopo e la versione che lo sostituiva ereditava il ritardo)
        return Pick(primary, others) ?? primary;
    }

    /// <summary>Le righe cantate di un testo LRC, ognuna col tempo che ha fino alla riga dopo.</summary>
    internal static List<Row> Rows(string synced)
    {
        var entries = new List<(double Time, string Body)>();
        foreach (var raw in Text.Lines(synced))
        {
            var rest = raw.TrimStart(' ', '\t');
            var times = new List<double>();
            while (Lrc.LeadingTag(rest, '[', ']') is var (time, after)) { times.Add(time); rest = after.TrimStart(' '); }
            if (times.Count == 0) continue;
            var body = WordTags.Replace(rest, " ");
            foreach (var t in times) entries.Add((t, body));
        }
        entries = entries.OrderBy(e => e.Time).ToList();
        var out_ = new List<Row>();
        for (var i = 0; i < entries.Count; i++)
        {
            var words = Text.Words(entries[i].Body);
            if (words.Count == 0) continue;
            var next = i + 1 < entries.Count ? entries[i + 1].Time : double.PositiveInfinity;
            out_.Add(new Row(entries[i].Time, LineKey(entries[i].Body), words.Sum(WordTiming.Weight), next - entries[i].Time));
        }
        return out_;
    }

    /// <summary>
    /// Il testo di una riga per confrontarla con le altre versioni: minuscole, senza accenti né punteggiatura (la
    /// piegatura comune di <see cref="Normalize.Fold"/>).
    /// </summary>
    internal static string LineKey(string s) => Normalize.Fold(s);

    /// <summary>
    /// Le voci raggruppate per sincronizzazione: la prima voce di ogni gruppo lo rappresenta (quindi
    /// <c>primary</c>, se viene per prima, rappresenta il suo).
    /// </summary>
    internal static List<Family> Families(IEnumerable<LrclibRecord> records)
    {
        var out_ = new List<Family>();
        var seen = new HashSet<int>();
        foreach (var r in records)
        {
            if (r.Id is int id && !seen.Add(id)) continue;
            if (r.Instrumental == true || r.SyncedLyrics is not { Length: > 0 } synced) continue;
            var rows = Rows(synced);
            if (rows.Count < 6) continue;
            var k = out_.FindIndex(f => IsCopy(f.Rows, rows));
            if (k >= 0) out_[k].Copies++;
            else out_.Add(new Family(r, rows, 1));
        }
        return out_;
    }

    internal static bool IsCopy(List<Row> a, List<Row> b)
    {
        if (Relation(a, b) is not { } rel || Math.Abs(rel.Shift) > CopyTolerance) return false;
        var close = rel.Pairs.Count(p => Math.Abs(b[p.B].Time - a[p.A].Time - rel.Shift) <= CopyTolerance);
        return close >= 0.85 * Math.Min(a.Count, b.Count);
    }

    /// <summary>Lo spostamento in blocco di <paramref name="b"/> rispetto ad <paramref name="a"/> e le righe in comune; <c>null</c> se in comune ce ne sono poche.</summary>
    internal static (double Shift, List<(int A, int B)> Pairs)? Relation(List<Row> a, List<Row> b)
    {
        var pairs = Match(a, b);
        if (pairs.Count < Math.Max(6, Math.Min(a.Count, b.Count) / 2)) return null;
        return (Median(pairs.Select(p => b[p.B].Time - a[p.A].Time)), pairs);
    }

    /// <summary>
    /// Le righe uguali di due versioni, in ordine. Prima l'accordo più lungo sul testo; poi di nuovo, preferendo fra le
    /// righe uguali (i ritornelli) quelle che stanno allo stesso punto, così un ritornello non si appaia col ritornello dopo.
    /// </summary>
    internal static List<(int A, int B)> Match(List<Row> a, List<Row> b)
    {
        var first = Align(a, b, null);
        if (first.Count < 3) return first;
        return Align(a, b, Median(first.Select(p => b[p.B].Time - a[p.A].Time)));
    }

    static List<(int A, int B)> Align(List<Row> a, List<Row> b, double? shift)
    {
        int n = a.Count, m = b.Count;
        if (n == 0 || m == 0) return [];
        var width = m + 1;
        var score = new double[(n + 1) * width];
        double? Gain(int i, int j)
        {
            if (a[i].Key.Length == 0 || a[i].Key != b[j].Key) return null;
            if (shift is not double s) return 1;
            return 1 + 0.5 * Math.Max(0, 1 - Math.Abs(b[j].Time - a[i].Time - s) / 3);
        }
        for (var i = 1; i <= n; i++)
        {
            for (var j = 1; j <= m; j++)
            {
                var v = Math.Max(score[(i - 1) * width + j], score[i * width + j - 1]);
                if (Gain(i - 1, j - 1) is double g) v = Math.Max(v, score[(i - 1) * width + j - 1] + g);
                score[i * width + j] = v;
            }
        }
        var out_ = new List<(int A, int B)>();
        int x = n, y = m;
        while (x > 0 && y > 0)
        {
            if (Gain(x - 1, y - 1) is double g && Math.Abs(score[x * width + y] - (score[(x - 1) * width + y - 1] + g)) < 1e-9)
            {
                out_.Add((x - 1, y - 1)); x--; y--;
            }
            else if (score[(x - 1) * width + y] >= score[x * width + y - 1]) x--;
            else y--;
        }
        out_.Reverse();
        return out_;
    }

    /// <summary>
    /// I difetti di una versione: righe che non si possono cantare nel tempo che hanno, più righe smentite dalle altre
    /// sincronizzazioni (almeno due d'accordo fra loro).
    /// </summary>
    internal static int Defects(int index, List<Family> pool)
    {
        var f = pool[index];
        var votes = new Dictionary<int, List<double>>();
        for (var k = 0; k < pool.Count; k++)
        {
            if (k == index) continue;
            var o = pool[k];
            if (Relation(f.Rows, o.Rows) is not { } rel || Math.Abs(rel.Shift) > OtherEdition) continue;
            foreach (var (i, j) in rel.Pairs)
            {
                if (!votes.TryGetValue(i, out var list)) votes[i] = list = [];
                list.Add(o.Rows[j].Time - rel.Shift);
            }
        }
        var contradicted = 0;
        foreach (var (i, v) in votes)
        {
            if (v.Count < 2) continue;
            var sorted = v.Order().ToList();
            var group = new List<double>();
            for (var s = 0; s < sorted.Count; s++)
            {
                var low = sorted[s];
                var g = sorted.Skip(s).TakeWhile(x => x <= low + Agree).ToList();
                if (g.Count > group.Count) group = g;
            }
            if (group.Count >= 2 && Math.Abs(f.Rows[i].Time - Median(group)) > Wrong) contradicted++;
        }
        return Impossible(f.Rows) + contradicted;
    }

    internal static int Impossible(List<Row> rows) => rows.Count(r => r.Weight >= 4 && r.Room < r.Weight * Fastest);

    internal static double Median(IEnumerable<double> values)
    {
        var s = values.Order().ToList();
        if (s.Count == 0) return 0;
        return s.Count % 2 == 1 ? s[s.Count / 2] : (s[s.Count / 2 - 1] + s[s.Count / 2]) / 2;
    }
}
