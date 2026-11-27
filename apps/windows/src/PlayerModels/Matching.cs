// Traduzione di Packages/PlayerModels/Sources/PlayerModels/Matching.swift. Gli stessi conti, gli stessi risultati:
// i casi in spec/fixtures/matching.json li controllano su tutte e due le piattaforme.
using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;

namespace PlayerModels;

/// <summary>Come si confrontano due nomi che vengono da cataloghi diversi.</summary>
public static class Normalize
{
    /// <summary>Le code che cambiano da un servizio all'altro e non dicono che il brano è un altro: «(feat. …)», «- Remastered 2011».</summary>
    internal static readonly Regex[] HarmlessTails =
    [
        new(@"\s*[\(\[][^\)\]]*\b(feat|ft|featuring|with|remaster(ed)?|mono|stereo|deluxe|bonus|explicit|clean|album version|single version|original mix|radio edit)\b[^\)\]]*[\)\]]", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant),
        new(@"\s+-\s+[^-]*\b(remaster(ed)?|mono|stereo|deluxe|bonus|album version|single version|original mix|radio edit)\b.*$", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant),
        new(@"\s+(feat|ft|featuring)\.?\s+.*$", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant),
    ];

    /// <summary>Le parole che invece dicono che è un'altra registrazione: vanno d'accordo solo se le hanno tutti e due.</summary>
    public static readonly string[] VersionWords =
        ["live", "acoustic", "remix", "instrumental", "karaoke", "demo", "cover", "sped up", "slowed", "reprise", "edit", "extended", "unplugged"];

    static readonly Regex Separatori = new(@"\s*(,|&|\+|;|/|\bx\b|\bfeat\.?|\bft\.?|\bfeaturing\b|\bwith\b|\band\b|\be\b)\s*",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

    /// <summary>Il titolo senza le code innocue.</summary>
    public static string CleanTitle(string title)
    {
        var s = title;
        foreach (var pattern in HarmlessTails) s = pattern.Replace(s, "");
        return s.Trim(' ', '\t');
    }

    /// <summary>La chiave di confronto: senza code innocue, minuscole, senza accenti né punteggiatura.</summary>
    public static string Key(string s) => Fold(CleanTitle(s));

    /// <summary>I segni usati come lettere nei nomi d'arte: «Ke$ha», «A$AP», «P!nk». Fra due lettere valgono la lettera.</summary>
    internal static string LettereDArte(string s)
    {
        static char? Lettera(char c) => c switch { '$' => 's', '!' => 'i', '@' => 'a', _ => null };
        if (!s.Any(c => Lettera(c) is not null)) return s;
        var uscita = new StringBuilder(s.Length);
        for (var i = 0; i < s.Length; i++)
        {
            var c = s[i];
            if (Lettera(c) is char l && i > 0 && i + 1 < s.Length && char.IsLetter(s[i - 1]) && char.IsLetter(s[i + 1])) uscita.Append(l);
            else uscita.Append(c);
        }
        return uscita.ToString();
    }

    /// <summary>
    /// Come <c>folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive])</c> di Swift: prima la
    /// larghezza (FormKC porta «Ａ» ad «A»), poi gli accenti (FormD e via i segni), poi le minuscole.
    /// </summary>
    internal static string Piega(string s)
    {
        var larghezza = s.Normalize(NormalizationForm.FormKC);
        var scomposto = larghezza.Normalize(NormalizationForm.FormD);
        var sb = new StringBuilder(scomposto.Length);
        foreach (var c in scomposto)
        {
            var cat = CharUnicodeInfo.GetUnicodeCategory(c);
            // i segni del kana sonoro («が») non sono accenti per Foundation: restano
            var segnoKana = c is '゙' or '゚';
            if (!segnoKana && cat is UnicodeCategory.NonSpacingMark or UnicodeCategory.SpacingCombiningMark or UnicodeCategory.EnclosingMark) continue;
            // come il confronto senza maiuscole di Foundation: la «ß» vale «ss»
            if (c is 'ß' or 'ẞ') { sb.Append("ss"); continue; }
            sb.Append(c);
        }
        return sb.ToString().Normalize(NormalizationForm.FormC).ToLowerInvariant();
    }

    /// <summary>Minuscole, senza accenti né punteggiatura, senza toccare le code.</summary>
    public static string Fold(string s)
    {
        var folded = Piega(LettereDArte(s));
        var sb = new StringBuilder(folded.Length);
        foreach (var c in folded) if (char.IsLetterOrDigit(c) || char.IsNumber(c)) sb.Append(c);
        return sb.ToString().ToLowerInvariant();
    }

    /// <summary>Le parole di una stringa, piegate una per una.</summary>
    public static List<string> Tokens(string s)
    {
        var folded = Piega(LettereDArte(s));
        var parole = new List<string>();
        var sb = new StringBuilder();
        foreach (var c in folded)
        {
            if (char.IsLetter(c) || char.IsNumber(c)) sb.Append(c);
            else if (sb.Length > 0) { parole.Add(sb.ToString()); sb.Clear(); }
        }
        if (sb.Length > 0) parole.Add(sb.ToString());
        return parole;
    }

    /// <summary>Le parole di versione presenti in un titolo («live», «remix»…).</summary>
    public static HashSet<string> VersionFlags(string title)
    {
        var lower = " " + string.Join(" ", Tokens(title)) + " ";
        return VersionWords.Where(w => lower.Contains($" {w} ", StringComparison.Ordinal)).ToHashSet();
    }

    /// <summary>Il primo nome di un artista composto: «A &amp; B», «A feat. B», «A, B» → «A».</summary>
    public static string FirstArtist(string artist)
    {
        var parts = Separatori.Replace(artist, "\u0001");
        var primo = parts.Split('\u0001', StringSplitOptions.RemoveEmptyEntries).FirstOrDefault();
        return primo is null ? artist : primo.Trim(' ', '\t');
    }
}

/// <summary>
/// Quanto due brani di cataloghi diversi sono la stessa registrazione.
///
/// Prima il codice ISRC: se c'è da tutte e due le parti ed è uguale, è lei. Se no un punteggio da 0 a 1: titolo 0,45,
/// artista 0,35, durata 0,20 (piena entro due secondi, zero oltre dieci), più un piccolo premio per lo stesso album.
/// Una parola di versione che sta da una parte sola abbatte il punteggio.
/// </summary>
public static class TrackMatcher
{
    /// <summary>Sopra: è lei senza chiedere. Fra le due soglie: si chiede. Sotto: non è lei.</summary>
    public const double Accept = 0.85, Ask = 0.65;

    public enum Verdict { Same, Maybe, Different }

    public sealed record Candidate(string Title, string Artist, string? Album = null, int? DurationMs = null, string? Isrc = null)
    {
        public static Candidate From(Track track) =>
            new(track.Title, track.ArtistLine, track.Album?.Title, track.DurationMs, track.Isrc);
    }

    public static double Score(Candidate a, Candidate b)
    {
        if (a.Isrc is { Length: >= 12 } x && b.Isrc is { } y && x.ToUpperInvariant() == y.ToUpperInvariant()) return 1;

        var title = Similarity(Normalize.Tokens(Normalize.CleanTitle(a.Title)), Normalize.Tokens(Normalize.CleanTitle(b.Title)));
        var artist = Math.Max(Similarity(Normalize.Tokens(a.Artist), Normalize.Tokens(b.Artist)),
            Similarity(Normalize.Tokens(Normalize.FirstArtist(a.Artist)), Normalize.Tokens(Normalize.FirstArtist(b.Artist))) * 0.95);
        var duration = 0.5; // non si sa: mezzo credito
        if (a.DurationMs is int da && b.DurationMs is int db && da > 0 && db > 0)
        {
            var diff = Math.Abs((double)(da - db)) / 1000;
            duration = diff <= 2 ? 1 : Math.Max(0, 1 - (diff - 2) / 8);
        }
        var total = title * 0.45 + artist * 0.35 + duration * 0.20;
        if (a.Album is { Length: > 0 } albumA && b.Album is { } albumB && Normalize.Key(albumA) == Normalize.Key(albumB))
            total = Math.Min(1, total + 0.05);
        // una versione diversa (live contro studio, remix contro originale) non è lo stesso brano
        if (!Normalize.VersionFlags(a.Title).SetEquals(Normalize.VersionFlags(b.Title))) total *= 0.6;
        // titolo o artista del tutto diversi: non basta che la durata coincida
        if (title < 0.5 || artist < 0.34) total = Math.Min(total, 0.5);
        return total;
    }

    public static Verdict VerdictOf(Candidate a, Candidate b)
    {
        var s = Score(a, b);
        return s >= Accept ? Verdict.Same : s >= Ask ? Verdict.Maybe : Verdict.Different;
    }

    /// <summary>Il migliore fra i candidati, col suo punteggio; <c>null</c> se nessuno arriva alla soglia del dubbio.</summary>
    public static (T Item, double Score)? Best<T>(Candidate wanted, IEnumerable<T> items, Func<T, Candidate> candidate)
    {
        (T Item, double Score)? best = null;
        foreach (var item in items)
        {
            var s = Score(wanted, candidate(item));
            if (s > (best?.Score ?? 0)) best = (item, s);
        }
        return best is { } b && b.Score >= Ask ? b : null;
    }

    /// <summary>
    /// Somiglianza fra due liste di parole: le parole in comune (ognuna contata una volta) sull'unione, con credito pieno
    /// quando sono uguali o sono le stesse lettere scritte attaccate o staccate («blink182» e «blink 182»).
    /// </summary>
    internal static double Similarity(IReadOnlyList<string> a, IReadOnlyList<string> b)
    {
        if (a.Count == 0 || b.Count == 0) return 0;
        if (a.SequenceEqual(b)) return 1;
        var pool = b.ToList();
        var common = 0;
        foreach (var word in a)
        {
            var i = pool.IndexOf(word);
            if (i >= 0) { pool.RemoveAt(i); common++; }
        }
        var jaccard = (double)common / (a.Count + b.Count - common);
        if (string.Concat(a) == string.Concat(b)) return 1;
        return jaccard;
    }
}
