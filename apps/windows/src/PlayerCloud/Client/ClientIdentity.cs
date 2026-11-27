// Traduzione di Packages/PlayerCloud/Sources/PlayerCloud/Client/ClientIdentity.swift.
using System.Globalization;
using System.Text;

namespace PlayerCloud;

/// <summary>Chi siamo per il server: il nome e la versione dell'app. Il nome del prodotto arriva da qui e da nessun'altra parte.</summary>
/// <param name="DeviceName">Come si chiama questo dispositivo nell'elenco delle sessioni. Se manca: nome, versione e sistema.</param>
public sealed record ClientIdentity(string Name, string Version, string? DeviceName = null)
{
    /// <summary>Il sistema su cui gira.</summary>
    public static string Platform =>
        OperatingSystem.IsWindows() ? "Windows"
        : OperatingSystem.IsMacOS() ? "macOS"
        : OperatingSystem.IsIOS() ? "iOS"
        : OperatingSystem.IsLinux() ? "Linux"
        : "altro";

    /// <summary><c>Nome/1.0 (Windows)</c>.</summary>
    public string UserAgent => $"{Token(Name)}/{Token(Version)} ({Platform})";

    /// <summary>Il campo <c>device</c> delle sessioni: testo libero, al massimo 100 caratteri (il limite del server).</summary>
    public string Device
    {
        get
        {
            var custom = Clean(DeviceName ?? "");
            var text = custom.Length == 0 ? $"{Clean(Name)} {Clean(Version)} ({Platform})" : custom;
            return Prefix(text, 100);
        }
    }

    /// <summary>Senza a capo né caratteri di controllo: finirebbero dentro un'intestazione.</summary>
    internal static string Clean(string s)
    {
        var kept = new StringBuilder(s.Length);
        foreach (var rune in s.EnumerateRunes())
        {
            var category = Rune.GetUnicodeCategory(rune);
            if (category is UnicodeCategory.Control or UnicodeCategory.Format) continue;
            if (rune.Value is 0x0A or 0x0B or 0x0C or 0x0D or 0x85 or 0x2028 or 0x2029) continue;
            kept.Append(rune.ToString());
        }
        // Come `.whitespaces` di Swift: spazi e tabulazioni ai bordi.
        return kept.ToString().Trim();
    }

    /// <summary>Come <see cref="Clean"/>, e senza spazi né barre: il nome e la versione sono un pezzo solo dell'intestazione.</summary>
    internal static string Token(string s)
    {
        var text = new StringBuilder();
        foreach (var rune in Clean(s).EnumerateRunes())
            text.Append(rune.IsAscii && rune.Value is not (' ' or '/' or '(' or ')') ? (char)rune.Value : '-');
        return text.ToString();
    }

    /// <summary>I primi <paramref name="count"/> caratteri come li vede una persona (un'emoji conta uno).</summary>
    static string Prefix(string text, int count)
    {
        var elements = StringInfo.GetTextElementEnumerator(text);
        var length = 0;
        var taken = 0;
        while (taken < count && elements.MoveNext())
        {
            length += ((string)elements.Current).Length;
            taken++;
        }
        return text[..length];
    }
}
