// Traduzione di Packages/PlayerImport/Sources/PlayerImport/Support/Text.swift.
using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;
using PlayerModels;

namespace PlayerImport;

internal static class StringExtensions
{
    /// <summary>Senza spazi e ritorni a capo ai bordi (gli stessi caratteri di <c>whitespacesAndNewlines</c>).</summary>
    public static string Trimmed(this string text) => text.Trim();

    public static string? NilIfEmpty(this string text) => text.Length == 0 ? null : text;

    /// <summary>I ritorni a capo di Swift: anche il tabulatore verticale, il salto pagina e i separatori Unicode.</summary>
    public static bool IsNewline(char c) => c is '\n' or '\r' or '\u000B' or '\u000C' or '\u0085' or '\u2028' or '\u2029';

    /// <summary>Le righe di un testo, senza quelle vuote (come <c>split(whereSeparator: \.isNewline)</c>).</summary>
    public static string[] Lines(this string text)
    {
        var lines = new List<string>();
        var start = 0;
        for (var i = 0; i < text.Length; i++)
        {
            if (!IsNewline(text[i])) continue;
            if (i > start) lines.Add(text[start..i]);
            start = i + 1;
        }
        if (start < text.Length) lines.Add(text[start..]);
        return [.. lines];
    }

    public static bool IsAscii(this char c) => c < 128;

    public static bool IsAsciiLetterOrDigit(this char c) => c < 128 && char.IsLetterOrDigit(c);

    public static bool IsAsciiDigit(this char c) => c is >= '0' and <= '9';

    /// <summary>Lettere, segni e cifre di ogni alfabeto: come <c>CharacterSet.alphanumerics</c>.</summary>
    public static bool IsAlphanumericScalar(this char c)
    {
        var category = CharUnicodeInfo.GetUnicodeCategory(c);
        return category is UnicodeCategory.UppercaseLetter or UnicodeCategory.LowercaseLetter or UnicodeCategory.TitlecaseLetter
            or UnicodeCategory.ModifierLetter or UnicodeCategory.OtherLetter or UnicodeCategory.NonSpacingMark
            or UnicodeCategory.SpacingCombiningMark or UnicodeCategory.EnclosingMark or UnicodeCategory.DecimalDigitNumber
            or UnicodeCategory.LetterNumber or UnicodeCategory.OtherNumber;
    }
}

/// <summary>Numeri scritti in un testo, letti come li legge Swift: senza lingua, sempre col punto.</summary>
internal static class Numbers
{
    /// <summary>Come <c>Int(text)</c> di Swift: segno facoltativo e sole cifre.</summary>
    public static long? ParseLong(string? text)
    {
        if (string.IsNullOrEmpty(text) || text.Any(char.IsWhiteSpace)) return null;
        return long.TryParse(text, NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out var value) ? value : null;
    }

    public static int? ParseInt(string? text) => ParseLong(text) is long value && value is >= int.MinValue and <= int.MaxValue ? (int)value : null;

    /// <summary>Come <c>Double(text)</c> di Swift: niente spazi, il punto per i decimali.</summary>
    public static double? ParseDouble(string? text)
    {
        if (string.IsNullOrEmpty(text) || text.Any(char.IsWhiteSpace)) return null;
        var lower = text.ToLowerInvariant();
        var sign = lower.StartsWith('-') ? -1.0 : 1.0;
        var bare = lower.TrimStart('+', '-');
        if (bare is "nan") return double.NaN;
        if (bare is "inf" or "infinity") return sign * double.PositiveInfinity;
        if (bare.Length == 0 || !(char.IsAsciiDigit(bare[0]) || bare[0] == '.')) return null;
        return double.TryParse(text, NumberStyles.AllowLeadingSign | NumberStyles.AllowDecimalPoint | NumberStyles.AllowExponent,
            CultureInfo.InvariantCulture, out var value) ? value : null;
    }

    /// <summary>L'arrotondamento di Swift: a metà si va lontano dallo zero.</summary>
    public static double Round(double value) => Math.Round(value, MidpointRounding.AwayFromZero);
}

/// <summary>Piccoli lavori sul testo che servono a più lettori.</summary>
internal static class ImportText
{
    /// <summary>
    /// I separatori fra artista e titolo in una riga scritta a mano: trattino semplice, medio o lungo, sempre fra due
    /// spazi. Medio e lungo sono scritti coi loro codici.
    /// </summary>
    public static readonly string[] DashSeparators = [" - ", " \u2013 ", " \u2014 "];

    static readonly Regex CommaSpace = new(@",\s", RegexOptions.CultureInvariant);

    public static string FirstArtist(string line) => Normalize.FirstArtist(line);

    /// <summary>«Artista - Titolo»: si taglia al primo separatore, così un trattino nel titolo resta nel titolo.</summary>
    public static (string Artist, string Title)? SplitDash(string label)
    {
        int best = -1, length = 0;
        foreach (var separator in DashSeparators)
        {
            var index = label.IndexOf(separator, StringComparison.Ordinal);
            if (index >= 0 && (best < 0 || index < best)) { best = index; length = separator.Length; }
        }
        if (best < 0) return null;
        var artist = label[..best].Trimmed();
        var title = label[(best + length)..].Trimmed();
        return artist.Length == 0 || title.Length == 0 ? null : (artist, title);
    }

    /// <summary>«Titolo by Artista»: si taglia all'ultimo «by», perché il titolo può contenerne uno.</summary>
    public static (string Artist, string Title)? SplitBy(string label)
    {
        var index = label.LastIndexOf(" by ", StringComparison.OrdinalIgnoreCase);
        if (index < 0) return null;
        var title = label[..index].Trimmed();
        var artist = label[(index + 4)..].Trimmed();
        return artist.Length == 0 || title.Length == 0 ? null : (artist, title);
    }

    /// <summary>
    /// I nomi in un campo artista di un file a colonne. Il punto e virgola separa sempre; la virgola solo quando non ha
    /// uno spazio dopo, perché «virgola e spazio» può stare dentro un nome solo.
    /// </summary>
    public static List<string> ArtistNames(string field)
    {
        var value = field.Trimmed();
        if (value.Contains(';', StringComparison.Ordinal))
            return value.Split(';', StringSplitOptions.RemoveEmptyEntries).Select(s => s.Trimmed()).Where(s => s.Length > 0).ToList();
        if (value.Contains(',', StringComparison.Ordinal) && !CommaSpace.IsMatch(value))
            return value.Split(',', StringSplitOptions.RemoveEmptyEntries).Select(s => s.Trimmed()).Where(s => s.Length > 0).ToList();
        return value.Length == 0 ? [] : [value];
    }

    static string LastComponent(string fileName)
    {
        var parts = fileName.Split(['/', '\\'], StringSplitOptions.RemoveEmptyEntries);
        return parts.Length > 0 ? parts[^1] : fileName;
    }

    /// <summary>Il nome di un file senza cartelle né estensione.</summary>
    public static string Stem(string fileName)
    {
        var last = LastComponent(fileName);
        var dot = last.LastIndexOf('.');
        return dot <= 0 ? last : last[..dot];
    }

    public static string FileExtension(string fileName)
    {
        var last = LastComponent(fileName);
        var dot = last.LastIndexOf('.');
        return dot <= 0 ? "" : last[(dot + 1)..].ToLowerInvariant();
    }

    /// <summary>Solo lettere e cifre, minuscole: per riconoscere i nomi delle colonne comunque siano scritti.</summary>
    public static string ColumnKey(string header)
    {
        var sb = new StringBuilder(header.Length);
        foreach (var c in header.ToLowerInvariant()) if (c.IsAlphanumericScalar()) sb.Append(c);
        return sb.ToString();
    }

    /// <summary>Un codice ISRC in forma pulita, o niente se non ha la lunghezza giusta.</summary>
    public static string? Isrc(string? raw)
    {
        if (raw is null) return null;
        var code = new string(raw.ToUpperInvariant().Where(c => c.IsAscii() && char.IsLetterOrDigit(c)).ToArray());
        return code.Length == 12 ? code : null;
    }

    /// <summary>
    /// Una durata plausibile in millisecondi, o niente. Un numero assurdo trovato in un file o in una risposta non deve
    /// diventare una durata, né far cadere il programma in una conversione.
    /// </summary>
    public static int? PlausibleMs(double milliseconds) =>
        double.IsFinite(milliseconds) && milliseconds >= 1 && milliseconds < 1_000_000_000 ? (int)Numbers.Round(milliseconds) : null;

    public static int? PlausibleMs(long? milliseconds) => milliseconds is long ms ? PlausibleMs((double)ms) : null;

    /// <summary>Una durata scritta in un file: millisecondi, secondi o «3:35». Senza unità dichiarata si decide dalla grandezza.</summary>
    public enum DurationUnit { Milliseconds, Seconds, Auto }

    public static int? DurationMs(string raw, DurationUnit unit)
    {
        var value = raw.Trimmed();
        if (value.Length == 0) return null;
        if (value.Contains(':', StringComparison.Ordinal))
        {
            var parts = value.Split(':', StringSplitOptions.RemoveEmptyEntries).Select(p => Numbers.ParseDouble(p.Trimmed())).ToList();
            if (parts.Count is < 2 or > 3 || parts.Any(p => p is null)) return null;
            var seconds = parts.Aggregate(0.0, (total, part) => total * 60 + part!.Value);
            return PlausibleMs(seconds * 1000);
        }
        if (Numbers.ParseDouble(value.Replace(',', '.')) is not double number) return null;
        return unit switch
        {
            DurationUnit.Milliseconds => PlausibleMs(number),
            DurationUnit.Seconds => PlausibleMs(number * 1000),
            // nessun brano dura diecimila secondi e nessuno dura meno di dieci
            _ => PlausibleMs(number >= 10_000 ? number : number * 1000),
        };
    }
}
