// Traduzione di Packages/PlayerImport/Sources/PlayerImport/Support/HTMLScripts.swift.
namespace PlayerImport;

/// <summary>
/// I blocchi <c>&lt;script&gt;</c> di una pagina. Non è un lettore di HTML: cerca solo i contenitori di dati, e tollera
/// attributi senza virgolette.
/// </summary>
internal static class HtmlScripts
{
    internal sealed record Script(Dictionary<string, string> Attributes, string Body);

    public static List<Script> All(string html)
    {
        var found = new List<Script>();
        var cursor = 0;
        while (cursor <= html.Length)
        {
            var open = html.IndexOf("<script", cursor, StringComparison.OrdinalIgnoreCase);
            if (open < 0) break;
            var afterOpen = open + "<script".Length;
            // «<scripts» e simili non sono un tag script: si passa oltre
            var parsed = Attributes(html, afterOpen);
            if (parsed is null) { cursor = afterOpen; continue; }
            var (attributes, bodyStart) = parsed.Value;
            var close = html.IndexOf("</script", bodyStart, StringComparison.OrdinalIgnoreCase);
            if (close < 0) break;
            found.Add(new Script(attributes, html[bodyStart..close]));
            cursor = close + "</script".Length;
        }
        return found;
    }

    public static string? Body(string id, string html) =>
        All(html).FirstOrDefault(s => s.Attributes.TryGetValue("id", out var value) && value == id)?.Body;

    public static List<string> Bodies(string type, string html) =>
        All(html).Where(s => s.Attributes.TryGetValue("type", out var value) && value.ToLowerInvariant() == type).Select(s => s.Body).ToList();

    /// <summary>Legge gli attributi di un tag aperto e dice dove comincia il suo contenuto.</summary>
    static (Dictionary<string, string> Attributes, int BodyStart)? Attributes(string html, int start)
    {
        var result = new Dictionary<string, string>(StringComparer.Ordinal);
        var i = start;
        // «<scripts» o simili non sono un tag script
        if (i >= html.Length || !(html[i] == '>' || html[i] == '/' || char.IsWhiteSpace(html[i]))) return null;
        while (i < html.Length)
        {
            var character = html[i];
            if (character == '>') return (result, i + 1);
            if (char.IsWhiteSpace(character) || character == '/') { i++; continue; }
            // nome
            var nameStart = i;
            while (i < html.Length && !char.IsWhiteSpace(html[i]) && html[i] != '=' && html[i] != '>' && html[i] != '/') i++;
            var name = html[nameStart..i].ToLowerInvariant();
            while (i < html.Length && char.IsWhiteSpace(html[i])) i++;
            if (i >= html.Length || html[i] != '=') { result[name] = ""; continue; }
            i++;
            while (i < html.Length && char.IsWhiteSpace(html[i])) i++;
            if (i >= html.Length) break;
            // valore
            if (html[i] is '"' or '\'')
            {
                var quote = html[i];
                var valueStart = i + 1;
                var end = html.IndexOf(quote, valueStart);
                if (end < 0) return null;
                result[name] = html[valueStart..end];
                i = end + 1;
            }
            else
            {
                var valueStart = i;
                while (i < html.Length && !char.IsWhiteSpace(html[i]) && html[i] != '>') i++;
                result[name] = html[valueStart..i];
            }
        }
        return null;
    }
}
