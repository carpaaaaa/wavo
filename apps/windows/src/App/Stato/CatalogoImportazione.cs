// Traduzione di apps/mac/Sources/App/Stato/CatalogoImportazione.swift. Come sul Mac non usa tipi dell'app: le prove
// lo usano così com'è.
using PlayerCore;
using PlayerImport;
using PlayerModels;

namespace App.Stato;

/// <summary>
/// Il catalogo visto da chi importa: i brani per il confronto (<see cref="IImportCatalog"/>), più album e artisti da
/// salvare, che il confronto dei brani non tocca. Sul Mac l'importazione usa direttamente <c>CatalogoImportazione</c>;
/// qui passa da questa interfaccia, così le prove gliene danno uno finto.
/// </summary>
public interface ICatalogoImportazione : IImportCatalog
{
    Task<Album?> AlbumAsync(ImportedAlbum cercato, CancellationToken annulla = default);
    Task<Artist?> ArtistaAsync(ImportedArtist cercato, CancellationToken annulla = default);
}

/// <summary>
/// Il catalogo vero dell'app visto da chi importa: brani per codice ISRC e per titolo e artista, più album e artisti
/// da salvare. Per i brani di Deezer chiede il codice ISRC alle API pubbliche di Deezer, col lettore dell'importazione.
/// </summary>
/// <param name="deezer">Lo stesso lettore che legge i link: un ritmo solo per tutte le richieste a Deezer.</param>
public sealed class CatalogoImportazione(ICatalogProvider catalogo, DeezerReader deezer) : ICatalogoImportazione
{
    // MARK: Brani (per il confronto)

    public Task<Track?> TrackAsync(string isrc, CancellationToken cancellationToken = default) =>
        catalogo.TrackByIsrcAsync(isrc, cancellationToken);

    public Task<IReadOnlyList<Track>> SearchAsync(string title, string artist, int limit, CancellationToken cancellationToken = default)
    {
        // una domanda semplice: dietro c'è anche un secondo catalogo, che non capirebbe la sintassi a campi di Deezer
        var domanda = artist.Length == 0 ? title : $"{artist} {title}";
        return catalogo.SearchTracksAsync(domanda, limit, cancellationToken);
    }

    public async Task<ImportedTrack?> EnrichAsync(string sourceService, string sourceId, CancellationToken cancellationToken = default)
    {
        if (sourceService != ImportService.Deezer) return null;
        return await deezer.TrackAsync(sourceId, cancellationToken).ConfigureAwait(false);
    }

    // MARK: Album e artisti (il confronto dei brani non li tocca)

    /// <summary>L'album del catalogo, solo se è proprio lui: titolo e artista uguali una volta ripuliti.</summary>
    public async Task<Album?> AlbumAsync(ImportedAlbum cercato, CancellationToken annulla = default)
    {
        // un album di Deezer ha già l'identificativo del catalogo
        if (cercato.SourceService == ImportService.Deezer && cercato.SourceId is { } id)
        {
            try { return await catalogo.AlbumAsync("dz:" + id, annulla).ConfigureAwait(false); }
            catch (Exception) when (!annulla.IsCancellationRequested) { }
        }
        var domanda = string.Join(" ", new[] { cercato.Artist, cercato.Title }.Where(p => p.Length > 0));
        if (domanda.Length == 0) return null;
        var trovati = (await catalogo.SearchAsync(domanda, 10, annulla).ConfigureAwait(false)).Albums;
        Album? migliore = null;
        var punti = double.MinValue;
        foreach (var album in trovati)
        {
            var p = Punteggio(cercato, album);
            if (p > punti) { punti = p; migliore = album; }
        }
        return migliore is not null && punti >= 0.85 ? migliore : null;
    }

    /// <summary>L'artista del catalogo con lo stesso nome, una volta ripulito; a parità vale l'ordine del catalogo.</summary>
    public async Task<Artist?> ArtistaAsync(ImportedArtist cercato, CancellationToken annulla = default)
    {
        if (cercato.SourceService == ImportService.Deezer && cercato.SourceId is { } id)
        {
            try { return await catalogo.ArtistAsync("dz:" + id, annulla).ConfigureAwait(false); }
            catch (Exception) when (!annulla.IsCancellationRequested) { }
        }
        var nome = Normalize.Fold(cercato.Name);
        if (nome.Length == 0) return null;
        var trovati = (await catalogo.SearchAsync(cercato.Name, 10, annulla).ConfigureAwait(false)).Artists;
        return trovati.FirstOrDefault(a => Normalize.Fold(a.Name) == nome);
    }

    /// <summary>
    /// Quanto un album del catalogo somiglia a quello importato, da 0 a 1. Edizioni «Deluxe» o «Remastered» contano
    /// come lo stesso disco; un disco dal vivo no.
    /// </summary>
    public static double Punteggio(ImportedAlbum cercato, Album album)
    {
        var titolo = Somiglianza(Normalize.Tokens(Normalize.CleanTitle(cercato.Title)), Normalize.Tokens(Normalize.CleanTitle(album.Title)));
        var artista = 1.0;
        if (cercato.Artist.Length > 0)
        {
            artista = Math.Max(Somiglianza(Normalize.Tokens(cercato.Artist), Normalize.Tokens(album.ArtistLine)),
                               Somiglianza(Normalize.Tokens(Normalize.FirstArtist(cercato.Artist)), Normalize.Tokens(album.Artists.FirstOrDefault()?.Name ?? "")));
        }
        var totale = titolo * 0.6 + artista * 0.4;
        if (!Normalize.VersionFlags(cercato.Title).SetEquals(Normalize.VersionFlags(album.Title))) totale *= 0.6;
        if (titolo < 0.5 || artista < 0.5) totale = Math.Min(totale, 0.5);
        return totale;
    }

    /// <summary>Parole in comune sul totale delle parole diverse; uguali anche se scritte attaccate («blink182»).</summary>
    public static double Somiglianza(IReadOnlyList<string> a, IReadOnlyList<string> b)
    {
        if (a.Count == 0 || b.Count == 0) return 0;
        if (a.SequenceEqual(b) || string.Concat(a) == string.Concat(b)) return 1;
        var resto = b.ToList();
        var comuni = 0;
        foreach (var parola in a)
        {
            var posto = resto.IndexOf(parola);
            if (posto >= 0) { resto.RemoveAt(posto); comuni++; }
        }
        return (double)comuni / (a.Count + b.Count - comuni);
    }
}
