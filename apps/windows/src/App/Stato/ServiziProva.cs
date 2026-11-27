// Traduzione di apps/mac/Sources/App/Stato/ServiziProva.swift, più la scoperta di prova che sul Mac fa PlayerCore.
using PlayerModels;

namespace App.Stato;

public static class ServiziProva
{
    /// <summary>I servizi con i dati di prova: l'app si vede piena senza server. Catalogo e copertine dal catalogo pubblico.</summary>
    public static Servizi DiProva(Rete rete)
    {
        var pubblico = new CatalogoPubblico(rete);
        var mondo = new MondoProva(pubblico);
        return new Servizi
        {
            Catalogo = new ProvaCatalogo(pubblico), Libreria = new ProvaLibreria(pubblico), Sociale = new ProvaSociale(mondo),
            Account = new ProvaAccount(mondo), Jam = new ProvaJam(mondo), Impostazioni = new ProvaImpostazioni(mondo),
            Scoperta = new ProvaScoperta(pubblico), Mondo = mondo,
        };
    }
}

/// <summary>
/// La scoperta col catalogo pubblico, semplice: classifiche e generi come <c>CatalogRouter</c>, e consigli presi dai
/// brani più ascoltati degli artisti vicini. Quella vera (<c>PlayerCore.Discovery</c>) pesa i gusti e la cronologia.
/// </summary>
public sealed class ProvaScoperta(CatalogoPubblico pubblico) : IServizioScoperta
{
    public async Task<Charts?> Charts()
    {
        var brani = pubblico.Brani("/chart/0/tracks?limit=50");
        var dischi = pubblico.Dischi("/chart/0/albums?limit=24");
        var artisti = pubblico.Artisti("/chart/0/artists?limit=24");
        var letta = new Charts(await brani, await dischi, await artisti);
        return letta.Tracks.Count == 0 && letta.Albums.Count == 0 ? null : letta;
    }

    public async Task<IReadOnlyList<Genre>?> Genres() => await pubblico.Generi() is { Count: > 0 } generi ? generi : null;

    public async Task<Charts?> GenreCharts(int id, int limit)
    {
        var brani = pubblico.Brani($"/chart/{id}/tracks?limit={limit}");
        var dischi = pubblico.Dischi($"/chart/{id}/albums?limit={Math.Min(limit, 24)}");
        var artisti = pubblico.Artisti($"/chart/{id}/artists?limit={Math.Min(limit, 24)}");
        var letta = new Charts(await brani, await dischi, await artisti);
        return letta.Tracks.Count == 0 && letta.Albums.Count == 0 ? null : letta;
    }

    public async Task<IReadOnlyList<Track>> Mix(IReadOnlyList<ArtistRef> taste, IReadOnlySet<string> avoiding, int count)
    {
        // gli artisti che piacciono, a turno: un brano nuovo per volta da ognuno
        var file = await Task.WhenAll(taste.Where(a => a.Id is not null).Take(6).Select(a => pubblico.Brani($"/artist/{a.Id}/top?limit=8")));
        return Alterna(file, avoiding, count);
    }

    public async Task<IReadOnlyList<Track>> BecauseYouListen(ArtistRef artist, IReadOnlySet<string> avoiding, int count)
    {
        if (artist.Id is null) return [];
        var vicini = await pubblico.Artisti($"/artist/{artist.Id}/related?limit=8");
        var file = await Task.WhenAll(vicini.Take(8).Select(a => pubblico.Brani($"/artist/{a.Id}/top?limit=3")));
        return Alterna(file, avoiding, count);
    }

    public async Task<IReadOnlyList<Artist>> SimilarArtists(IReadOnlyList<ArtistRef> to, IReadOnlySet<string> excluding, int count)
    {
        var elenchi = await Task.WhenAll(to.Where(a => a.Id is not null).Take(3).Select(a => pubblico.Artisti($"/artist/{a.Id}/related?limit=10")));
        var visti = new HashSet<string>(excluding);
        var fuori = new List<Artist>();
        for (var giro = 0; giro < 10 && fuori.Count < count; giro++)
            foreach (var elenco in elenchi)
                if (giro < elenco.Count && visti.Add(elenco[giro].Id) && visti.Add(Normalize.Fold(elenco[giro].Name)) && fuori.Count < count)
                    fuori.Add(elenco[giro]);
        return fuori;
    }

    /// <summary>Un brano per fila a turno, senza canzoni già sentite né doppioni.</summary>
    static List<Track> Alterna(IReadOnlyList<Track>[] file, IReadOnlySet<string> evitando, int quanti)
    {
        var visti = new HashSet<string>(evitando);
        var fuori = new List<Track>();
        for (var giro = 0; giro < 10 && fuori.Count < quanti; giro++)
            foreach (var fila in file)
                if (giro < fila.Count && visti.Add(SongIdentity.Key(fila[giro])) && fuori.Count < quanti)
                    fuori.Add(fila[giro]);
        return fuori;
    }
}
