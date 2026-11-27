// Traduzione di Packages/PlayerCore/Sources/PlayerCore/Lyrics/LRCLIB.swift.
using System.Globalization;
using System.Text;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;
using PlayerModels;

namespace PlayerCore;

/// <summary>Una voce di lrclib.net: la fonte libera dei testi a tempo.</summary>
public sealed record LrclibRecord
{
    [JsonPropertyName("id")] public int? Id { get; init; }
    [JsonPropertyName("trackName")] public string? TrackName { get; init; }
    [JsonPropertyName("artistName")] public string? ArtistName { get; init; }
    [JsonPropertyName("albumName")] public string? AlbumName { get; init; }
    [JsonPropertyName("duration")] public double? Duration { get; init; }
    [JsonPropertyName("instrumental")] public bool? Instrumental { get; init; }
    [JsonPropertyName("plainLyrics")] public string? PlainLyrics { get; init; }
    [JsonPropertyName("syncedLyrics")] public string? SyncedLyrics { get; init; }
    /// <summary>Il testo con i tempi veri di ogni parola, quando la fonte li ha (<see cref="LyricsFile"/>). Nuovo a novembre 2026.</summary>
    [JsonPropertyName("lyricsfile")] public string? Lyricsfile { get; init; }

    /// <summary>
    /// Lo stesso brano col testo che si userà: quello coi tempi delle parole, se c'è (<see cref="LyricsFile.ToLrc"/>),
    /// se no <c>null</c>.
    /// </summary>
    [JsonIgnore]
    public LrclibRecord? WithWordTimes =>
        Instrumental != true && Lyricsfile is { } file && LyricsFile.ToLrc(file) is { } lrc ? this with { SyncedLyrics = lrc, Lyricsfile = null } : null;
}

public static class Lrclib
{
    public const string Host = "https://lrclib.net";

    const RegexOptions Options = RegexOptions.IgnoreCase | RegexOptions.CultureInvariant;

    static readonly Regex Separators = new(@"\s*(,|&|\+|;|/|\bx\b|\bfeat\.?|\bft\.?|\bwith\b|\band\b|\be\b)\s*", Options);

    static readonly Regex[] Tails =
    [
        new(@"\s*[\(\[][^\)\]]*(feat|ft\.|with|remaster|version|edit|live|mono|stereo|deluxe|bonus)[^\)\]]*[\)\]]", Options),
        new(@"\s+-\s+.*(remaster|version|edit|live|mono|stereo|single|deluxe|bonus).*$", Options),
        new(@"\s+(feat|ft)\.?\s+.*$", Options),
    ];

    /// <summary>La domanda precisa: titolo, artista, album e durata (il servizio vuole la durata entro due secondi).</summary>
    public static Uri? GetUrl(string title, string artist, string? album, double? duration)
    {
        var items = new List<(string, string?)> { ("track_name", title), ("artist_name", artist) };
        if (album is { Length: > 0 }) items.Add(("album_name", album));
        if (duration is double d && d > 0) items.Add(("duration", Text.RoundInt(d).ToString(System.Globalization.CultureInfo.InvariantCulture)));
        return Web.Url(Host + "/api/get", items.ToArray());
    }

    /// <summary>La ricerca larga, quando la domanda precisa non trova niente (album diverso, durata diversa).</summary>
    public static Uri? SearchUrl(string title, string artist) =>
        Web.Url(Host + "/api/search", ("track_name", Clean(title)), ("artist_name", artist));

    /// <summary>
    /// Le ricerche larghe da fare: col nome dell'artista com'è e, se sono più artisti («A &amp; B», «A feat. B»), anche
    /// col primo da solo. Una ricerca dà al massimo 20 voci, e le versioni giuste di un brano possono stare sotto un nome
    /// solo (con «Start A Riot» di «Duckwrth &amp; Shaboozey» una sincronizzazione giusta era sotto «Duckwrth», un'altra
    /// sotto «Shaboozey»).
    /// </summary>
    public static IReadOnlyList<Uri> SearchUrls(string title, string artist)
    {
        var urls = new List<Uri?> { SearchUrl(title, artist) };
        var first = FirstArtist(artist);
        if (first.Length > 0 && Key(first) != Key(artist)) urls.Add(SearchUrl(title, first));
        return urls.OfType<Uri>().ToList();
    }

    /// <summary>Il primo nome di un artista composto: «Duckwrth &amp; Shaboozey» → «Duckwrth».</summary>
    public static string FirstArtist(string artist)
    {
        var parts = Separators.Replace(artist, "\u0001");
        var first = parts.Split('\u0001', StringSplitOptions.RemoveEmptyEntries).FirstOrDefault();
        return first is null ? artist : Text.TrimSpaces(first);
    }

    /// <summary>Vero se una voce è davvero il brano: il titolo è lo stesso, l'artista anche (o lo contiene), la durata entro <paramref name="tolerance"/>.</summary>
    internal static bool Matches(LrclibRecord r, string title, string artist, double? duration, double tolerance = 4)
    {
        string wantTitle = Key(title), wantArtist = Key(artist), wantFirst = Key(FirstArtist(artist));
        if (Key(r.TrackName ?? "") != wantTitle) return false;
        var a = Key(r.ArtistName ?? "");
        if (a.Length == 0 || !(a == wantArtist || a.Contains(wantArtist, StringComparison.Ordinal) || wantArtist.Contains(a, StringComparison.Ordinal) ||
                               (wantFirst.Length > 0 && a.Contains(wantFirst, StringComparison.Ordinal)))) return false;
        if (duration is double d && d > 0 && r.Duration is double rd) return Math.Abs(rd - d) <= tolerance;
        return true;
    }

    /// <summary>
    /// Le voci di una ricerca che sono davvero il brano: hanno i tempi, il titolo è lo stesso, l'artista anche (o lo
    /// contiene), la durata entro <paramref name="tolerance"/>.
    /// </summary>
    public static List<LrclibRecord> Candidates(IEnumerable<LrclibRecord> records, string title, string artist, double? duration, double tolerance = 4) =>
        records.Where(r => r.SyncedLyrics is { Length: > 0 } && Matches(r, title, artist, duration, tolerance)).ToList();

    /// <summary>Il risultato migliore di una ricerca: ha i tempi, il titolo è lo stesso e la durata è la più vicina (entro <paramref name="tolerance"/>).</summary>
    public static LrclibRecord? Best(IEnumerable<LrclibRecord> records, string title, string artist, double? duration, double tolerance = 4)
    {
        var candidates = Candidates(records, title, artist, duration, tolerance);
        if (duration is not double d || d <= 0) return candidates.FirstOrDefault();
        LrclibRecord? best = null;
        var bestDistance = double.PositiveInfinity;
        foreach (var c in candidates)
        {
            var distance = Math.Abs((c.Duration ?? double.PositiveInfinity) - d);
            if (best is null || distance < bestDistance) { best = c; bestDistance = distance; }
        }
        return best;
    }

    /// <summary>
    /// Il testo a tempo di una voce, o niente. Il testo senza tempi e i brani strumentali qui sono «niente»: li
    /// distingue <see cref="LrclibProvider"/>, che sa anche da dove vengono.
    /// </summary>
    public static LyricsResult Result(LrclibRecord? record, double? trackDuration, string? credit = null)
    {
        if (record is null || record.Instrumental == true || record.SyncedLyrics is not { Length: > 0 } synced) return LyricsResult.None;
        var lyrics = Lrc.Parse(synced, trackDuration ?? record.Duration);
        lyrics = lyrics with { StanzaStarts = StanzaStarts(record.PlainLyrics, lyrics.Lines.Count), Credit = credit };
        return lyrics.IsEmpty ? LyricsResult.None : new LyricsResult.Synced(lyrics);
    }

    /// <summary>
    /// Dove comincia ogni strofa, letto dal testo senza tempi: lì le strofe sono separate da una riga vuota. Vale solo
    /// se le righe sono tante quante quelle del testo a tempo: se no non si sa quale è quale.
    /// </summary>
    public static IReadOnlyList<int> StanzaStarts(string? plain, int lineCount)
    {
        if (plain is null) return [];
        var starts = new List<int>();
        var count = 0;
        var fresh = true;
        foreach (var raw in plain.Split('\n'))
        {
            if (Text.TrimSpaces(raw).Length == 0) { fresh = true; continue; }
            if (fresh) { starts.Add(count); fresh = false; }
            count++;
        }
        return count == lineCount && starts.Count > 1 ? starts : [];
    }

    /// <summary>Il titolo senza le code che cambiano da un servizio all'altro: «(feat. …)», «- Remastered 2011», «(Live)».</summary>
    public static string Clean(string title)
    {
        var s = title;
        foreach (var pattern in Tails) s = pattern.Replace(s, "");
        return Text.TrimSpaces(s);
    }

    /// <summary>
    /// La chiave per confrontare due nomi: senza code, minuscole, senza accenti né punteggiatura. Non è quella di
    /// <see cref="Normalize.Fold"/>: come nel Swift (<c>folding</c> senza la larghezza) le lettere a tutta larghezza
    /// restano tali e i segni dei nomi d'arte («Ke$ha») non diventano lettere. Lo controlla spec/fixtures/lyrics-choice.json.
    /// </summary>
    public static string Key(string s)
    {
        var scomposto = Clean(s).Normalize(NormalizationForm.FormD);
        var sb = new StringBuilder(scomposto.Length);
        foreach (var c in scomposto)
        {
            var categoria = CharUnicodeInfo.GetUnicodeCategory(c);
            // via gli accenti, ma non i segni del kana sonoro («が»), che per Foundation non lo sono
            if (c is not ('\u3099' or '\u309A') && categoria is UnicodeCategory.NonSpacingMark or UnicodeCategory.SpacingCombiningMark or UnicodeCategory.EnclosingMark) continue;
            // il confronto senza maiuscole di Foundation scioglie «ß» e le legature latine («ﬁ»)
            if (c is '\u00DF' or '\u1E9E') sb.Append("ss");
            else if (c is >= '\uFB00' and <= '\uFB06') sb.Append(c.ToString().Normalize(NormalizationForm.FormKC));
            else sb.Append(c);
        }
        var piegato = sb.ToString().Normalize(NormalizationForm.FormC).ToLowerInvariant();
        var chiave = new StringBuilder(piegato.Length);
        foreach (var c in piegato) if (char.IsLetterOrDigit(c) || char.IsNumber(c)) chiave.Append(c);
        return chiave.ToString();
    }

    /// <summary>La chiave del brano per la memoria dei testi già cercati.</summary>
    public static string CacheKey(string title, string artist, double? duration) =>
        $"{Key(artist)}|{Key(title)}|{Text.RoundInt(duration ?? 0).ToString(System.Globalization.CultureInfo.InvariantCulture)}";
}
