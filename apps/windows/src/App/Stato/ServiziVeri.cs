// Traduzione di apps/mac/Sources/App/Stato/ServiziVeri.swift, più la scoperta vera che sul Mac la Home chiede
// direttamente a PlayerCore (classifiche, generi, consigli).
using PlayerCore;
using PlayerModels;

namespace App.Stato;

/// <summary>Il catalogo vero: ricerca, album e artisti dalle API pubbliche dei cataloghi (solo dati, niente audio).</summary>
public sealed class CatalogoVero(ICatalogProvider catalogo) : IServizioCatalogo
{
    /// <summary>Le persone si cercano sul server dell'app, non nel catalogo.</summary>
    public Func<string, Task<IReadOnlyList<Persona>>>? CercaPersone { get; set; }

    public async Task<RisultatiRicerca> Cerca(string testo, CancellationToken annulla = default)
    {
        var pulito = testo.Trim();
        if (pulito.Length == 0) return new RisultatiRicerca();
        // «@nome» cerca solo persone
        if (pulito.StartsWith('@')) return new RisultatiRicerca { Persone = await Persone(pulito[1..]) };
        var musica = catalogo.SearchAsync(pulito, 20, annulla);
        var persone = Persone(pulito);
        var trovati = await musica;
        return new RisultatiRicerca { Brani = trovati.Tracks, Album = trovati.Albums, Artisti = trovati.Artists, Persone = await persone };
    }

    async Task<IReadOnlyList<Persona>> Persone(string testo)
    {
        if (CercaPersone is not { } cerca) return [];
        try { return await cerca(testo); } catch (Exception) { return []; }
    }

    public async Task<Raccolta> Album(string id)
    {
        var album = await catalogo.AlbumAsync(id);
        return new Raccolta
        {
            Id = album.Id, Tipo = TipoRaccolta.Album, Titolo = album.Title, Sottotitolo = string.Join(", ", album.Artists.Select(a => a.Name)),
            Copertina = album.Artwork, Visibilita = Visibilita.Pubblica, ArtistaId = album.Artists.FirstOrDefault()?.Id,
            Voci = (album.Tracks ?? []).Select(b => new VoceRaccolta(b.Key, b)).ToList(),
        };
    }

    public async Task<PaginaArtista> Artista(string id)
    {
        var artista = catalogo.ArtistAsync(id);
        var brani = catalogo.ArtistTopTracksAsync(id, 10);
        var dischi = catalogo.ArtistAlbumsAsync(id);
        var vicini = catalogo.RelatedArtistsAsync(id);
        return new PaginaArtista(await artista, await ODiNiente(brani), await ODiNiente(dischi), await ODiNiente(vicini));
    }

    static async Task<IReadOnlyList<T>> ODiNiente<T>(Task<IReadOnlyList<T>> compito)
    {
        try { return await compito; } catch (Exception) { return []; }
    }
}

/// <summary>Classifiche, generi e consigli dal catalogo vero e da <see cref="Discovery"/>.</summary>
public sealed class ScopertaVera(ICatalogProvider catalogo, Discovery consigli) : IServizioScoperta
{
    public async Task<Charts?> Charts()
    {
        try { return await catalogo.ChartsAsync(); } catch (Exception) { return null; }
    }

    public async Task<IReadOnlyList<Genre>?> Genres()
    {
        try { return await catalogo.GenresAsync(); } catch (Exception) { return null; }
    }

    public async Task<Charts?> GenreCharts(int id, int limit)
    {
        try { return await catalogo.GenreChartsAsync(id, limit); } catch (Exception) { return null; }
    }

    public Task<IReadOnlyList<Track>> Mix(IReadOnlyList<ArtistRef> taste, IReadOnlySet<string> avoiding, int count) =>
        consigli.MixAsync(taste, avoiding, count);

    public Task<IReadOnlyList<Track>> BecauseYouListen(ArtistRef artist, IReadOnlySet<string> avoiding, int count) =>
        consigli.BecauseYouListenAsync(artist, avoiding, count);

    public Task<IReadOnlyList<Artist>> SimilarArtists(IReadOnlyList<ArtistRef> to, IReadOnlySet<string> excluding, int count) =>
        consigli.SimilarArtistsAsync(to, excluding, count);
}
