// Traduzione di Packages/PlayerImport/Sources/PlayerImport/Selection/ImportSelection.swift.
using System.Globalization;

namespace PlayerImport;

/// <summary>Una riga dell'elenco che si mostra prima di scrivere: una raccolta trovata, con quanto basta per sceglierla.</summary>
/// <param name="Id">Stabile dentro la stessa lettura: la posizione della raccolta.</param>
/// <param name="Count">Quante voci ha: quelle che la sorgente dichiara, se lo dice, se no quelle lette.</param>
/// <param name="Untitled">Quante voci arrivano senza titolo (le playlist di Takeout portano solo le sigle dei video).</param>
public sealed record ImportRow(string Id, CollectionKind Kind, string Name, int Count, Uri? ArtworkUrl = null,
    ImportCompleteness Completeness = ImportCompleteness.Complete, int Untitled = 0);

public sealed partial record ImportBundle
{
    /// <summary>Le righe da scegliere, nell'ordine in cui le raccolte sono state lette. Le raccolte vuote non compaiono.</summary>
    public List<ImportRow> Rows
    {
        get
        {
            var rows = new List<ImportRow>();
            for (var index = 0; index < Collections.Count; index++)
            {
                var collection = Collections[index];
                // di un album letto da un link si dichiarano i brani, ma la riga conta l'album
                var count = collection.Kind is CollectionKind.Playlist or CollectionKind.Liked
                    ? Math.Max(collection.DeclaredCount ?? 0, collection.Count) : collection.Count;
                if (count <= 0) continue;
                var untitled = collection.Items.Count(t => t.Title.Trimmed().Length == 0);
                rows.Add(new ImportRow(index.ToString(CultureInfo.InvariantCulture), collection.Kind, collection.Name, count, collection.ArtworkUrl,
                    collection.Completeness, untitled));
            }
            return rows;
        }
    }

    /// <summary>
    /// Solo le raccolte scelte, nel loro ordine. Gli avvisi che parlano di una raccolta lasciata fuori (cominciano col
    /// suo nome) se ne vanno con lei; quelli generali restano.
    /// </summary>
    public ImportBundle Selecting(IReadOnlySet<string> ids)
    {
        var kept = new List<ImportedCollection>();
        var left = new HashSet<string>(StringComparer.Ordinal);
        for (var index = 0; index < Collections.Count; index++)
        {
            if (ids.Contains(index.ToString(CultureInfo.InvariantCulture))) kept.Add(Collections[index]);
            else left.Add(Collections[index].Name);
        }
        var keptNames = kept.Select(c => c.Name).ToHashSet(StringComparer.Ordinal);
        var warnings = Warnings.Where(warning =>
            !left.Any(name => !keptNames.Contains(name) && warning.StartsWith(name + ":", StringComparison.Ordinal)));
        return new ImportBundle(kept, warnings);
    }
}
