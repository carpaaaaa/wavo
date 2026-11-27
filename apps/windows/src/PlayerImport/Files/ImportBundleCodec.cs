// Traduzione di Packages/PlayerImport/Sources/PlayerImport/Files/ImportBundleCodec.swift.
using System.Text;
using System.Text.Json;

namespace PlayerImport;

/// <summary>Il formato di andata e ritorno: una libreria si salva in un file JSON e si rilegge uguale.</summary>
public static class ImportBundleCodec
{
    public const string FormatName = "player.import.bundle";
    public const int Version = 1;
    public const string FileExtension = "json";

    /// <summary>
    /// Scrive il file come lo scrive il Mac: due spazi, chiavi in ordine, «chiave : valore». Così due salvataggi uguali
    /// danno due file uguali, anche fra le due app.
    /// </summary>
    public static byte[] Encode(ImportBundle bundle, DateTimeOffset? exportedAt = null)
    {
        var envelope = new JsonFields
        {
            { "format", FormatName },
            { "version", Version },
            { "collections", bundle.Collections.Select(ModelJson.Fields).ToList() },
        };
        envelope.AddIfPresent("exported_at", exportedAt is { } date ? ImportDates.Format(date) : null);
        if (bundle.Warnings.Count > 0) envelope.Add("warnings", bundle.Warnings.ToList());
        return Encoding.UTF8.GetBytes(JsonTree.Pretty(envelope));
    }

    /// <summary>Rilegge il file. Una versione più nuova si prova a leggere lo stesso, e lo si dice.</summary>
    /// <exception cref="JsonException">Il file non è un salvataggio leggibile.</exception>
    public static ImportBundle Decode(byte[] data)
    {
        var tree = JsonTree.Parse(data) ?? throw new JsonException("The backup is not JSON.");
        if (Envelope(tree) is { } bundle) return bundle;
        // senza busta: solo {collections, warnings}
        return ModelJson.Bundle(tree);
    }

    static ImportBundle? Envelope(object tree)
    {
        try
        {
            var c = tree as Dictionary<string, object?> ?? throw new JsonException("not an object");
            ModelJson.RequiredString(c, "format");
            var version = ModelJson.RequiredInt(c, "version");
            ModelJson.StrictOptionalString(c, "exported_at");
            if (c.Get("collections") is not List<object?> list) throw new JsonException("collections");
            var collections = list.Select(ModelJson.Collection).ToList();
            List<string>? warnings = null;
            if (c.Get("warnings") is not (null or JsonNull))
                warnings = ModelJson.TryStrings(c.Get("warnings")) ?? throw new JsonException("warnings");
            var bundle = new ImportBundle(collections, warnings);
            if (version > Version)
                bundle.Warnings.Add($"This backup was written by a newer version (format {version}); some details may be missing.");
            return bundle;
        }
        catch (JsonException)
        {
            return null;
        }
    }
}
