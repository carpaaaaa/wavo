// Traduzione di Packages/PlayerCore/Sources/PlayerCore/Lyrics/LyricsFile.swift.
using System.Text;
using System.Text.Json;

namespace PlayerCore;

/// <summary>
/// Il campo <c>lyricsfile</c> delle voci di lrclib.net: per ogni riga l'inizio e la fine, e l'inizio di ogni parola. È
/// un piccolo YAML sempre uguale (<c>lines:</c>, poi <c>- text:</c>, <c>start_ms:</c>, <c>end_ms:</c>, <c>words:</c> con
/// <c>- text:</c> e <c>start_ms:</c>), letto qui riga per riga senza una libreria.
///
/// Perché conta: senza, i tempi delle parole dentro la riga si stimano, e dove una parola compare solo quando arriva
/// la stima si vede. Provato il 19 novembre 2026 contro l'audio delle anteprime di 18 brani (uno dei quali si vedeva
/// «tutto off sync»): errore mediano delle parole da 0,21 s con la stima a 0,075 s coi tempi veri, parole entro
/// 0,3 s dal 66% all'86%, 13 brani meglio e 3 peggio. Ancorati al punto della versione riga per riga andavano peggio
/// (0,15 s, 9 meglio e 6 peggio): si usano così come sono.
/// </summary>
public static class LyricsFile
{
    sealed class Line
    {
        public double? Start;
        public double? End;
        public string Text = "";
        public List<(string Text, double? Start)> Parts = [];
    }

    /// <summary>
    /// Il testo in LRC con le parole a tempo (<c>[mm:ss.xx] &lt;mm:ss.xx&gt;parola &lt;mm:ss.xx&gt;parola</c>), più una riga
    /// vuota alla fine detta di ogni frase quando dopo c'è silenzio. <c>null</c> se non ci sono parole a tempo (con
    /// <paramref name="wordsRequired"/> falso, se non ci sono righe a tempo: allora le parole si stimano, come per un
    /// LRC riga per riga).
    ///
    /// Il rientro si legge da com'è: c'è chi mette le righe a capo (<c>- text:</c>) e le parole allo stesso rientro di
    /// <c>words:</c>, e chi mette tutto due spazi più a destra e le parole due spazi più in là di <c>words:</c>.
    /// Un pezzo senza spazio in coda che non chiude la riga è una sillaba: continua nella parola dopo (le parole
    /// lunghe arrivano spesso divise, «mon» + «ster!»), e la parola parte dalla sua prima sillaba.
    /// </summary>
    public static string? ToLrc(string file, bool wordsRequired = true)
    {
        var lines = new List<Line>();
        bool started = false, inWord = false;
        int? lineIndent = null, wordIndent = null;
        foreach (var row in file.Split('\n'))
        {
            if (!started) { started = row.StartsWith("lines:", StringComparison.Ordinal); continue; }
            var body = row.TrimStart(' ');
            if (body.Length == 0) continue;
            var indent = row.Length - body.Length;
            // fuori dall'elenco delle righe (per esempio `plain:`)
            if (indent == 0 && !body.StartsWith('-')) break;
            if (body.StartsWith("- text:", StringComparison.Ordinal))
            {
                lineIndent ??= indent;
                if (indent == lineIndent)
                {
                    lines.Add(new Line { Text = Value(body, "- text:") }); wordIndent = null; inWord = false;
                }
                else if (lines.Count > 0)
                {
                    lines[^1].Parts.Add((Value(body, "- text:"), null)); wordIndent = indent; inWord = true;
                }
                continue;
            }
            if (lines.Count == 0 || lineIndent is not int li || indent <= li) continue;
            bool isStart = body.StartsWith("start_ms:", StringComparison.Ordinal), isEnd = body.StartsWith("end_ms:", StringComparison.Ordinal);
            if (!isStart && !isEnd) continue;
            var ms = Millis(body, isStart ? "start_ms:" : "end_ms:");
            if (inWord && wordIndent is int wi && indent > wi)
            {
                if (isStart) { var parts = lines[^1].Parts; parts[^1] = (parts[^1].Text, ms); }
            }
            else if (isStart) lines[^1].Start = ms;
            else lines[^1].End = ms;
        }
        var out_ = new List<string>();
        var timed = 0;
        for (var i = 0; i < lines.Count; i++)
        {
            var line = lines[i];
            if (line.Start is not double start) continue;
            // le sillabe tornano parole
            var words = new List<(string Text, double? Start)>();
            var glue = false;
            for (var k = 0; k < line.Parts.Count; k++)
            {
                var part = line.Parts[k];
                var clean = Text.TrimSpaces(Strip(part.Text));
                if (glue && words.Count > 0) words[^1] = (words[^1].Text + clean, words[^1].Start);
                else if (clean.Length > 0) words.Add((clean, part.Start));
                glue = clean.Length > 0 && part.Text.Length > 0 && !char.IsWhiteSpace(part.Text[^1]) && k + 1 < line.Parts.Count;
            }
            var sb = new StringBuilder();
            foreach (var (text, at) in words)
            {
                if (text.Length == 0) continue;
                if (sb.Length > 0) sb.Append(' ');
                if (at is double a) { sb.Append('<').Append(Text.Stamp(a)).Append('>').Append(text); timed++; }
                else sb.Append(text);
            }
            var lineBody = sb.Length == 0 ? Strip(line.Text) : sb.ToString();
            if (Text.TrimSpaces(lineBody).Length == 0) continue;
            out_.Add($"[{Text.Stamp(start)}] " + lineBody);
            // la fine detta della frase, se prima della riga dopo resta silenzio
            var next = lines.Skip(i + 1).FirstOrDefault(l => l.Start is not null)?.Start ?? double.PositiveInfinity;
            if (line.End is double end && end > start && next - end > 0.3) out_.Add($"[{Text.Stamp(end)}]");
        }
        if (wordsRequired) return timed >= 3 ? string.Join("\n", out_) : null;
        return out_.Count >= 3 ? string.Join("\n", out_) : null;
    }

    static string Strip(string s) => new(s.Where(c => !"<>[]".Contains(c)).ToArray());

    static string Value(string row, string key)
    {
        var v = Text.TrimSpaces(row[key.Length..]);
        if (v.Length >= 2 && v.StartsWith('\'') && v.EndsWith('\''))
        {
            v = v[1..^1].Replace("''", "'");
        }
        else if (v.Length >= 2 && v.StartsWith('"') && v.EndsWith('"'))
        {
            try { if (JsonSerializer.Deserialize<string>(v) is { } s) v = s; } catch (JsonException) { }
        }
        return v;
    }

    static double? Millis(string row, string key) => Text.Double(Text.TrimSpaces(row[key.Length..])) is double d ? d / 1000 : null;
}
