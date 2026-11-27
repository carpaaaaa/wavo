// SOSTITUTI DI PlayerCore. Finché il progetto PlayerCore non si collega all'app, qui stanno i pochi tipi che
// l'interfaccia usa, con gli stessi nomi di src/PlayerCore (Genre, Charts, SongIdentity, Taste). All'integrazione questo
// file si cancella e al suo posto si scrive `using PlayerCore;`. Una sola differenza da sistemare: `Taste.TopArtists`
// di PlayerCore vuole anche gli ascolti (dalla cronologia) e rende artisti col peso, quindi in Scoperta.Carica diventa
// `Taste.TopArtists(ascolti, preferiti, seguiti, salvati, limit: 8).Select(w => w.Artist)`.
using PlayerModels;

namespace App.Stato;

/// <summary>Un genere musicale del catalogo (Pop, Rock, Jazz…). Come <c>PlayerCore.Genre</c>.</summary>
public sealed record Genre(int Id, string Name);

/// <summary>Una classifica: brani, dischi, artisti. Come <c>PlayerCore.Charts</c>.</summary>
public sealed record Charts(IReadOnlyList<Track> Tracks, IReadOnlyList<Album> Albums, IReadOnlyList<Artist> Artists);

/// <summary>La stessa canzone con codici o edizioni diverse vale una sola: titolo senza code e primo artista.</summary>
public static class SongIdentity
{
    public static string Key(Track brano) => Normalize.Key(brano.Title) + "|" + ArtistKey(brano);
    public static string ArtistKey(Track brano) => Normalize.Fold(Normalize.FirstArtist(brano.PrimaryArtist));
}

/// <summary>
/// I gusti in breve: gli artisti col loro peso. Cuore 2, artista seguito 3, album salvato 1,5 (gli ascolti con la loro
/// mezza vita stanno in <c>PlayerCore.Taste</c>, che li conta dalla cronologia).
/// </summary>
public static class Taste
{
    public static IReadOnlyList<ArtistRef> TopArtists(IReadOnlyList<Track> hearts, IReadOnlyList<Artist> followed, IReadOnlyList<Album> albums, int limit)
    {
        var pesi = new Dictionary<string, (ArtistRef Artista, double Peso, int Ordine)>();
        var ordine = 0;
        void Aggiungi(ArtistRef artista, double peso)
        {
            var chiave = Normalize.Fold(artista.Name);
            if (chiave.Length == 0) return;
            pesi[chiave] = pesi.TryGetValue(chiave, out var c) ? (c.Artista.Id is null ? artista : c.Artista, c.Peso + peso, c.Ordine) : (artista, peso, ordine++);
        }
        foreach (var brano in hearts) if (brano.Artists.Count > 0) Aggiungi(brano.Artists[0], 2);
        foreach (var artista in followed) Aggiungi(new ArtistRef(artista.Name, artista.Id), 3);
        foreach (var album in albums) if (album.Artists.Count > 0) Aggiungi(album.Artists[0], 1.5);
        return pesi.Values.OrderByDescending(v => v.Peso).ThenBy(v => v.Ordine).Take(limit).Select(v => v.Artista).ToList();
    }
}

/// <summary>
/// Le domande al catalogo pubblico che sul Mac fanno <c>CatalogRouter</c> e <c>Discovery</c> di PlayerCore: classifiche,
/// generi e consigli. Le usa la Home (<c>Scoperta</c>) e la pagina di un genere.
/// </summary>
public interface IServizioScoperta
{
    Task<Charts?> Charts();
    Task<IReadOnlyList<Genre>?> Genres();
    Task<Charts?> GenreCharts(int id, int limit);
    /// <summary>«Picked for you»: brani nuovi dagli artisti che piacciono, senza quelli già sentiti.</summary>
    Task<IReadOnlyList<Track>> Mix(IReadOnlyList<ArtistRef> taste, IReadOnlySet<string> avoiding, int count);
    /// <summary>«Because you listen to X»: brani di artisti vicini a X.</summary>
    Task<IReadOnlyList<Track>> BecauseYouListen(ArtistRef artist, IReadOnlySet<string> avoiding, int count);
    Task<IReadOnlyList<Artist>> SimilarArtists(IReadOnlyList<ArtistRef> to, IReadOnlySet<string> excluding, int count);
}
