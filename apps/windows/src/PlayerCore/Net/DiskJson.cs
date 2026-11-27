// Traduzione di Packages/PlayerCore/Sources/PlayerCore/Net/DiskJSON.swift e MD5.swift.
using System.Text;
using System.Text.Json;
using PlayerModels;

namespace PlayerCore;

/// <summary>
/// Le piccole memorie su disco (testi già cercati, sorgenti già trovate, correzioni di tempo): un file JSON, scritto
/// tutto insieme o per niente. La cartella la dà chi usa il pacchetto. Le date sono secondi dal 1970, come nel Swift.
/// </summary>
internal static class DiskJson
{
    internal static T? Read<T>(string path) where T : class
    {
        try
        {
            if (!File.Exists(path)) return null;
            return JsonSerializer.Deserialize<T>(File.ReadAllBytes(path), Json.Options);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException or NotSupportedException or ArgumentException)
        {
            return null;
        }
    }

    internal static bool Write<T>(T value, string path)
    {
        try
        {
            var data = JsonSerializer.SerializeToUtf8Bytes(value, Json.Options);
            var folder = System.IO.Path.GetDirectoryName(path);
            if (!string.IsNullOrEmpty(folder)) Directory.CreateDirectory(folder);
            // prima in un file accanto, poi al suo posto: chi legge trova il file vecchio o quello nuovo, mai mezzo
            var temporary = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
            File.WriteAllBytes(temporary, data);
            File.Move(temporary, path, overwrite: true);
            return true;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException or NotSupportedException)
        {
            return false;
        }
    }

    internal static void Remove(string path)
    {
        try { File.Delete(path); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }
}

internal static class StableHash
{
    /// <summary>
    /// FNV-1a a 64 bit, in esadecimale di 16 cifre: uguale su ogni piattaforma e a ogni avvio, a differenza di
    /// <c>GetHashCode</c>. Serve per i nomi dei file: una chiave può contenere caratteri che un disco non accetta.
    /// </summary>
    internal static string Fnv1a(string text)
    {
        ulong hash = 0xcbf29ce484222325;
        foreach (var b in Encoding.UTF8.GetBytes(text))
        {
            hash ^= b;
            unchecked { hash *= 0x100000001b3; }
        }
        return hash.ToString("x16");
    }
}

/// <summary>
/// MD5, solo per presentarsi ai server personali che lo chiedono (<see cref="SubsonicSource"/>). Non è per custodire
/// segreti. Nel Swift è scritto a mano per compilare dappertutto; qui c'è già nella libreria di sistema.
/// </summary>
public static class Md5
{
    public static string Hex(string text) => Hex(Encoding.UTF8.GetBytes(text));

    public static string Hex(byte[] bytes) => Convert.ToHexStringLower(System.Security.Cryptography.MD5.HashData(bytes));
}
