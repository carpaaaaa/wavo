// Traduzione di Packages/PlayerCloud/Sources/PlayerCloud/Client/Pagination.swift.
using System.Runtime.CompilerServices;

namespace PlayerCloud;

/// <summary>
/// Gli elenchi a pagine: il server dà <c>{ items, next_cursor }</c> e il cursore è opaco. Qui ci sono i due modi comodi
/// di scorrerli: tutto insieme, o una pagina alla volta mentre arrivano.
/// </summary>
public static class Pagination
{
    /// <summary>
    /// Tutte le voci, pagina dopo pagina, fino all'ultima o a <paramref name="maxItems"/>.
    /// <code>var playlists = await Pagination.CollectAsync(cursor => client.PlaylistsAsync(cursor));</code>
    /// </summary>
    public static async Task<List<T>> CollectAsync<T>(Func<string?, Task<Page<T>>> fetch, int? maxItems = null,
                                                      CancellationToken cancellationToken = default)
    {
        var all = new List<T>();
        string? cursor = null;
        do
        {
            cancellationToken.ThrowIfCancellationRequested();
            var page = await fetch(cursor).ConfigureAwait(false);
            all.AddRange(page.Items);
            // Un cursore che torna uguale non porterebbe mai in fondo: ci si ferma.
            if (page.NextCursor == cursor) break;
            cursor = page.NextCursor;
            if (maxItems is int max && all.Count >= max) return all.Take(max).ToList();
        } while (cursor is not null);
        return all;
    }

    /// <summary>Le pagine una alla volta, mentre arrivano: per riempire un elenco lungo senza aspettare l'ultima.</summary>
    public static async IAsyncEnumerable<Page<T>> PagesAsync<T>(Func<string?, Task<Page<T>>> fetch,
                                                                [EnumeratorCancellation] CancellationToken cancellationToken = default)
    {
        string? cursor = null;
        do
        {
            cancellationToken.ThrowIfCancellationRequested();
            var page = await fetch(cursor).ConfigureAwait(false);
            yield return page;
            if (page.NextCursor == cursor) yield break;
            cursor = page.NextCursor;
        } while (cursor is not null);
    }
}
