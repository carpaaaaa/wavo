// Piccoli aiuti per fare con le stringhe quello che fa Swift: gli spazi, gli a capo, i numeri letti come Int(...) e
// Double(...), gli arrotondamenti. Tutto senza cultura: questo Mac è in italiano e la virgola decimale non deve entrare.
using System.Globalization;
using System.Text;

namespace PlayerCore;

internal static class Text
{
    /// <summary>Come <c>CharacterSet.newlines</c>.</summary>
    internal static bool IsNewline(char c) => c is '\n' or '\r' or '\u000B' or '\u000C' or '\u0085' or '\u2028' or '\u2029';

    /// <summary>Come <c>CharacterSet.whitespaces</c>: lo spazio, il tab e gli altri spazi di Unicode, non gli a capo.</summary>
    internal static bool IsSpace(char c) => c == '\t' || CharUnicodeInfo.GetUnicodeCategory(c) == UnicodeCategory.SpaceSeparator;

    /// <summary><c>trimmingCharacters(in: .whitespaces)</c>.</summary>
    internal static string TrimSpaces(string s)
    {
        int start = 0, end = s.Length;
        while (start < end && IsSpace(s[start])) start++;
        while (end > start && IsSpace(s[end - 1])) end--;
        return start == 0 && end == s.Length ? s : s[start..end];
    }

    /// <summary><c>trimmingCharacters(in: .whitespacesAndNewlines)</c>.</summary>
    internal static string TrimAll(string s)
    {
        int start = 0, end = s.Length;
        while (start < end && (IsSpace(s[start]) || IsNewline(s[start]))) start++;
        while (end > start && (IsSpace(s[end - 1]) || IsNewline(s[end - 1]))) end--;
        return start == 0 && end == s.Length ? s : s[start..end];
    }

    /// <summary><c>split(whereSeparator: \.isNewline)</c>: le righe, senza quelle vuote.</summary>
    internal static List<string> Lines(string s)
    {
        var out_ = new List<string>();
        var sb = new StringBuilder();
        foreach (var c in s)
        {
            if (IsNewline(c)) { if (sb.Length > 0) { out_.Add(sb.ToString()); sb.Clear(); } }
            else sb.Append(c);
        }
        if (sb.Length > 0) out_.Add(sb.ToString());
        return out_;
    }

    /// <summary>Le parole separate da spazi o tab, senza pezzi vuoti.</summary>
    internal static List<string> Words(string s) => s.Split([' ', '\t'], StringSplitOptions.RemoveEmptyEntries).ToList();

    /// <summary>Le parole separate da qualunque spazio (<c>split(whereSeparator: \.isWhitespace)</c>).</summary>
    internal static List<string> WhitespaceWords(string s)
    {
        var out_ = new List<string>();
        var sb = new StringBuilder();
        foreach (var c in s)
        {
            if (char.IsWhiteSpace(c)) { if (sb.Length > 0) { out_.Add(sb.ToString()); sb.Clear(); } }
            else sb.Append(c);
        }
        if (sb.Length > 0) out_.Add(sb.ToString());
        return out_;
    }

    /// <summary>Come <c>Int(s)</c>: un segno facoltativo e cifre, nient'altro.</summary>
    internal static long? Int(string s) =>
        long.TryParse(s, NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out var v) ? v : null;

    /// <summary>Come <c>Double(s)</c>: il punto come separatore, niente spazi intorno.</summary>
    internal static double? Double(string s)
    {
        if (s.Length == 0 || char.IsWhiteSpace(s[0]) || char.IsWhiteSpace(s[^1])) return null;
        return double.TryParse(s, NumberStyles.Float, CultureInfo.InvariantCulture, out var v) ? v : null;
    }

    /// <summary>Come <c>.rounded()</c> di Swift: a metà si va lontano dallo zero.</summary>
    internal static double Round(double x) => Math.Round(x, MidpointRounding.AwayFromZero);

    /// <summary>Come <c>Int(x.rounded())</c>.</summary>
    internal static int RoundInt(double x) => (int)Math.Round(x, MidpointRounding.AwayFromZero);

    /// <summary>Vero se tutti i caratteri sono cifre ASCII (e ce n'è almeno uno).</summary>
    internal static bool IsAsciiDigits(string s) => s.Length > 0 && s.All(char.IsAsciiDigit);

    /// <summary>Un numero come lo scrive Swift con <c>String(d)</c>, nei casi che servono qui.</summary>
    internal static string Number(double d) => d.ToString("R", CultureInfo.InvariantCulture);

    internal static string Invariant(FormattableString s) => s.ToString(CultureInfo.InvariantCulture);

    /// <summary><c>mm:ss.cc</c>, coi centesimi arrotondati.</summary>
    internal static string Stamp(double t)
    {
        var cs = RoundInt(Math.Max(0, t) * 100);
        return Invariant($"{cs / 6000:00}:{cs / 100 % 60:00}.{cs % 100:00}");
    }
}
