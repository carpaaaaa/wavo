// Traduzione di Packages/PlayerCore/Sources/PlayerCore/Catalog/CatalogRouter.swift.
using PlayerModels;

namespace PlayerCore;

/// <summary>
/// Due cataloghi in fila: si chiede al primo e, se non riesce, al secondo.
///
/// Per le domande che partono da un identificativo conta di chi è: <c>dz:…</c> lo conosce solo il primo catalogo,
/// <c>it:…</c> solo il secondo, e chiederlo all'altro non servirebbe. Senza prefisso si prova il primo e poi il secondo.
/// </summary>
public sealed class CatalogRouter(ICatalogProvider primary, ICatalogProvider? secondary = null) : CatalogProvider
{
    public ICatalogProvider Primary { get; } = primary;
    public ICatalogProvider? Secondary { get; } = secondary;

    public override string Id => Primary.Id;
    public override string IdPrefix => Primary.IdPrefix;

    /// <summary>I cataloghi a cui chiedere, nell'ordine giusto per quell'identificativo.</summary>
    List<ICatalogProvider> Owners(string? id)
    {
        var all = new List<ICatalogProvider> { Primary };
        if (Secondary is not null) all.Add(Secondary);
        if (id is null || id.IndexOf(':') is var colon && colon < 0) return all;
        var prefix = id[..colon];
        var owners = all.Where(p => p.IdPrefix == prefix).ToList();
        return owners.Count == 0 ? all : owners;
    }

    /// <summary>Prova i cataloghi uno dopo l'altro; se falliscono tutti torna l'errore del primo, che è quello che conta.</summary>
    static async Task<T> AttemptAsync<T>(List<ICatalogProvider> providers, Func<ICatalogProvider, Task<T>> work, CancellationToken ct)
    {
        Exception? first = null;
        foreach (var provider in providers)
        {
            try { return await work(provider).ConfigureAwait(false); }
            catch (OperationCanceledException) when (ct.IsCancellationRequested) { throw; }
            catch (Exception e) { first ??= e; }
        }
        throw first ?? CatalogError.NotFound;
    }

    public override Task<SearchResults> SearchAsync(string query, int limit = 25, CancellationToken cancellationToken = default) =>
        AttemptAsync(Owners(null), p => p.SearchAsync(query, limit, cancellationToken), cancellationToken);

    public override Task<IReadOnlyList<Track>> SearchTracksAsync(string query, int limit, CancellationToken cancellationToken = default) =>
        AttemptAsync(Owners(null), p => p.SearchTracksAsync(query, limit, cancellationToken), cancellationToken);

    public override Task<Album> AlbumAsync(string id, CancellationToken cancellationToken = default) =>
        AttemptAsync(Owners(id), p => p.AlbumAsync(id, cancellationToken), cancellationToken);

    public override Task<Artist> ArtistAsync(string id, CancellationToken cancellationToken = default) =>
        AttemptAsync(Owners(id), p => p.ArtistAsync(id, cancellationToken), cancellationToken);

    public override Task<IReadOnlyList<Track>> ArtistTopTracksAsync(string id, int limit = 10, CancellationToken cancellationToken = default) =>
        AttemptAsync(Owners(id), p => p.ArtistTopTracksAsync(id, limit, cancellationToken), cancellationToken);

    public override Task<IReadOnlyList<Album>> ArtistAlbumsAsync(string id, CancellationToken cancellationToken = default) =>
        AttemptAsync(Owners(id), p => p.ArtistAlbumsAsync(id, cancellationToken), cancellationToken);

    public override Task<Track?> TrackByIsrcAsync(string isrc, CancellationToken cancellationToken = default) =>
        AttemptAsync(Owners(null), p => p.TrackByIsrcAsync(isrc, cancellationToken), cancellationToken);

    public override Task<Charts> ChartsAsync(CancellationToken cancellationToken = default) =>
        AttemptAsync(Owners(null), p => p.ChartsAsync(cancellationToken), cancellationToken);

    public override Task<IReadOnlyList<Artist>> RelatedArtistsAsync(string id, CancellationToken cancellationToken = default) =>
        AttemptAsync(Owners(id), p => p.RelatedArtistsAsync(id, cancellationToken), cancellationToken);

    // Questi hanno una risposta di serie: senza un inoltro scritto qui, il router risponderebbe quella e non
    // chiederebbe mai al catalogo vero.
    public override Task<IReadOnlyList<Genre>> GenresAsync(CancellationToken cancellationToken = default) =>
        AttemptAsync(Owners(null), p => p.GenresAsync(cancellationToken), cancellationToken);

    public override Task<Charts> GenreChartsAsync(int id, int limit, CancellationToken cancellationToken = default) =>
        AttemptAsync(Owners(null), p => p.GenreChartsAsync(id, limit, cancellationToken), cancellationToken);

    public override Task<IReadOnlyList<Genre>> GenresOfAlbumAsync(string id, CancellationToken cancellationToken = default) =>
        AttemptAsync(Owners(id), p => p.GenresOfAlbumAsync(id, cancellationToken), cancellationToken);

    public override Task<IReadOnlyList<Track>> ArtistRadioAsync(string id, int limit, CancellationToken cancellationToken = default) =>
        AttemptAsync(Owners(id), p => p.ArtistRadioAsync(id, limit, cancellationToken), cancellationToken);

    /// <summary>Le stazioni hanno i numeri del catalogo da cui vengono (oggi quello con prefisso <c>dz</c>).</summary>
    public override Task<IReadOnlyList<Track>> StationTracksAsync(int id, int limit, CancellationToken cancellationToken = default) =>
        AttemptAsync(Owners($"dz:{id}"), p => p.StationTracksAsync(id, limit, cancellationToken), cancellationToken);

    /// <summary>Il brano riletto da chi lo conosce: prima il catalogo di cui porta il riferimento, poi gli altri.</summary>
    public override async Task<Track?> RefreshAsync(Track track, CancellationToken cancellationToken = default)
    {
        var all = Owners(null);
        var known = all.Where(p => track.Refs.ContainsKey(p.Id));
        var rest = all.Where(p => !track.Refs.ContainsKey(p.Id));
        Exception? first = null;
        foreach (var provider in known.Concat(rest).ToList())
        {
            try
            {
                if (await provider.RefreshAsync(track, cancellationToken).ConfigureAwait(false) is { } fresh) return fresh;
            }
            catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested) { throw; }
            catch (Exception e) { first ??= e; }
        }
        if (first is not null) throw first;
        return null;
    }
}
