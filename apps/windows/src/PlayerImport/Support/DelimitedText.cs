// Traduzione di Packages/PlayerImport/Sources/PlayerImport/Support/DelimitedText.swift.
using System.Text;

namespace PlayerImport;

/// <summary>
/// File a colonne: virgola, punto e virgola o tabulazione, con campi fra virgolette che possono contenere separatori,
/// virgolette raddoppiate e ritorni a capo.
/// </summary>
internal static class DelimitedText
{
    static readonly UTF8Encoding StrictUtf8 = new(encoderShouldEmitUTF8Identifier: false, throwOnInvalidBytes: true);

    /// <summary>La codifica dei vecchi file di Windows (Windows-1252), che .NET dà solo col suo fornitore di codifiche.</summary>
    internal static readonly Encoding Windows1252 = CodePagesEncodingProvider.Instance.GetEncoding(1252) ?? Encoding.Latin1;

    /// <summary>Il testo di un file, qualunque sia la codifica con cui è stato salvato.</summary>
    public static string Decode(byte[] data)
    {
        string text;
        if (data.Length >= 3 && data[0] == 0xEF && data[1] == 0xBB && data[2] == 0xBF)
        {
            text = Encoding.UTF8.GetString(data, 3, data.Length - 3);
        }
        else if (data.Length >= 2 && data[0] == 0xFF && data[1] == 0xFE)
        {
            text = Encoding.Unicode.GetString(data, 2, data.Length - 2);
        }
        else if (data.Length >= 2 && data[0] == 0xFE && data[1] == 0xFF)
        {
            text = Encoding.BigEndianUnicode.GetString(data, 2, data.Length - 2);
        }
        else
        {
            try
            {
                text = StrictUtf8.GetString(data);
            }
            catch (DecoderFallbackException)
            {
                // i vecchi file di playlist sono spesso in Latin-1, o nella sua variante di Windows
                text = Windows1252.GetString(data);
            }
        }
        if (text.Length > 0 && text[0] == '\uFEFF') text = text[1..];
        return text;
    }

    /// <summary>Il separatore più usato nella prima riga, fuori dalle virgolette. A parità vince la virgola.</summary>
    public static char Delimiter(string text)
    {
        int comma = 0, semicolon = 0, tab = 0;
        var inQuotes = false;
        foreach (var c in text)
        {
            if (c == '"') { inQuotes = !inQuotes; continue; }
            if (inQuotes) continue;
            if (c is '\n' or '\r')
            {
                if (comma > 0 || semicolon > 0 || tab > 0) break;
                continue;
            }
            if (c == ',') comma++;
            else if (c == ';') semicolon++;
            else if (c == '\t') tab++;
        }
        // il primo dei più usati, nell'ordine virgola, punto e virgola, tabulazione
        var best = ',';
        var most = comma;
        if (semicolon > most) { best = ';'; most = semicolon; }
        if (tab > most) best = '\t';
        return best;
    }

    /// <summary>Le righe del file, ognuna coi suoi campi. <paramref name="limit"/> ferma la lettura presto, per chi vuole solo l'intestazione.</summary>
    public static List<List<string>> Records(string source, char? chosen = null, int? limit = null)
    {
        var text = source;
        var delimiter = chosen;
        // la riga «sep=;» che alcuni fogli di calcolo mettono in cima
        if (text.Length >= 4 && text[..4].ToLowerInvariant() == "sep=")
        {
            var end = -1;
            for (var k = 0; k < text.Length; k++) if (StringExtensions.IsNewline(text[k])) { end = k; break; }
            if (end >= 0)
            {
                if (delimiter is null && end > 4) delimiter = text[4];
                var after = end + 1;
                if (text[end] == '\r' && after < text.Length && text[after] == '\n') after++;
                text = text[after..];
            }
        }
        var separator = delimiter ?? Delimiter(text);

        var rows = new List<List<string>>();
        var row = new List<string>();
        var field = new StringBuilder();
        bool inQuotes = false, quoted = false;

        void EndField()
        {
            row.Add(field.ToString());
            field.Clear();
            quoted = false;
        }
        void EndRow()
        {
            EndField();
            // una riga vuota, o di soli separatori, non è una riga
            if (!row.All(f => f.Trimmed().Length == 0)) rows.Add(row);
            row = [];
        }

        var i = 0;
        while (i < text.Length)
        {
            var c = text[i];
            if (inQuotes)
            {
                if (c == '"')
                {
                    if (i + 1 < text.Length && text[i + 1] == '"') { field.Append('"'); i += 2; continue; }
                    inQuotes = false;
                }
                else
                {
                    field.Append(c);
                }
                i++;
                continue;
            }
            if (c == '"' && !quoted && field.ToString().Trimmed().Length == 0)
            {
                // le virgolette aprono un campo solo all'inizio: in mezzo sono un carattere come gli altri (12" Mix)
                field.Clear();
                inQuotes = true; quoted = true;
            }
            else if (c == separator)
            {
                EndField();
            }
            else if (c is '\n' or '\r')
            {
                if (c == '\r' && i + 1 < text.Length && text[i + 1] == '\n') i++;
                EndRow();
                if (limit is int max && rows.Count >= max) return rows;
            }
            else
            {
                field.Append(c);
            }
            i++;
        }
        if (field.Length > 0 || row.Count > 0 || quoted) EndRow();
        return rows;
    }
}
