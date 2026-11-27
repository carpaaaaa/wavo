// Traduzione di Packages/PlayerCore/Sources/PlayerCore/Net/ClientIdentity.swift.
using System.Globalization;
using System.Text;
using System.Text.Json.Serialization;

namespace PlayerCore;

/// <summary>
/// Chi siamo per i servizi che chiamiamo: nome, versione e sito. Arriva da fuori (dall'app), così il nome del
/// prodotto non sta scritto in questo pacchetto e chi lo riusa si presenta col suo.
/// </summary>
public sealed record ClientIdentity(
    [property: JsonPropertyName("name")] string Name,
    [property: JsonPropertyName("version")] string Version,
    [property: JsonPropertyName("homepage")] Uri? Homepage = null)
{
    /// <summary><c>Nome/1.0 (https://sito)</c>: la forma che i servizi liberi chiedono per sapere chi li chiama e dove scrivergli.</summary>
    [JsonIgnore]
    public string UserAgent
    {
        get
        {
            var basis = $"{Token(Name)}/{Token(Version)}";
            return Homepage is null ? basis : $"{basis} ({Homepage.OriginalString})";
        }
    }

    /// <summary>Senza a capo né caratteri di controllo: finirebbero dentro un'intestazione.</summary>
    internal static string Token(string s)
    {
        var sb = new StringBuilder(s.Length);
        foreach (var c in s)
        {
            var cat = CharUnicodeInfo.GetUnicodeCategory(c);
            if (cat is UnicodeCategory.Control or UnicodeCategory.Format) continue;
            if (Text.IsNewline(c)) continue;
            sb.Append(c);
        }
        return Text.TrimSpaces(sb.ToString());
    }
}
