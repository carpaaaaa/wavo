// Traduzione di Packages/PlayerCore/Sources/PlayerCore/Discovery/SongIdentity.swift e Taste.swift.
using PlayerModels;

namespace PlayerCore;

/// <summary>
/// Quando due brani sono «la stessa canzone» per chi ascolta.
///
/// <c>Track.Key</c> non basta: la stessa registrazione arriva come <c>isrc:…</c>, come <c>dz:…</c>, con un'edizione
/// rimasterizzata, una versione radio, dal vivo o in un remix, e a chi ascolta sono tutte la stessa canzone. Per non
/// rimettere mai un brano già suonato si confronta questa chiave: titolo senza code fra parentesi o dopo un trattino,
/// più il primo artista, tutto in minuscolo e senza accenti.
/// </summary>
public static class SongIdentity
{
    /// <summary>
    /// Dove comincia la coda di un titolo («Song (Live)», «Song - Remastered», «Song [Deluxe]»). Gli ultimi due sono i
    /// trattini tipografici medio e lungo, scritti col loro numero.
    /// </summary>
    static readonly string[] TailMarkers = [" (", " [", " - ", " " + (char)0x2013 + " ", " " + (char)0x2014 + " "];

    /// <summary>Il titolo senza le code: «Get Lucky (feat. Pharrell Williams)» diventa «Get Lucky».</summary>
    public static string BaseTitle(string title)
    {
        var basis = Normalize.CleanTitle(title);
        // il titolo che comincia con una parentesi («(I Can't Get No) Satisfaction») la tiene: si taglia solo dopo
        // almeno una lettera
        foreach (var marker in TailMarkers)
        {
            var at = basis.IndexOf(marker, StringComparison.Ordinal);
            if (at > 0) basis = basis[..at];
        }
        return Text.TrimSpaces(basis);
    }

    public static string Key(string title, string artist) =>
        Normalize.Fold(BaseTitle(title)) + "|" + Normalize.Fold(Normalize.FirstArtist(artist));

    public static string Key(Track track)
    {
        var basis = Normalize.Fold(BaseTitle(track.Title));
        // un titolo fatto solo di segni non si confronta: vale la chiave del brano
        if (basis.Length == 0) return track.Key;
        return Key(track.Title, track.PrimaryArtist);
    }

    /// <summary>Il primo artista, piegato: serve a non mettere di fila brani dello stesso.</summary>
    public static string ArtistKey(Track track) => Normalize.Fold(Normalize.FirstArtist(track.PrimaryArtist));
}

/// <summary>
/// I gusti di chi ascolta, letti da quello che ha già fatto: cosa ha suonato, a cosa ha messo il cuore, chi segue.
/// Niente di questo lascia il computer: sono conti fatti qui, su dati che stanno qui o nella sua libreria.
/// </summary>
public static class Taste
{
    /// <summary>Un ascolto passato: il brano e quando.</summary>
    public sealed record Play(Track Track, DateTimeOffset At);

    /// <summary>Un artista col peso che ha nei gusti.</summary>
    public sealed record Weighted(ArtistRef Artist, double Weight);

    /// <summary>Dopo quanti giorni un ascolto conta la metà.</summary>
    public const double HalfLifeDays = 21.0;

    /// <summary>
    /// Gli artisti che contano di più, il primo il più importante. Un ascolto pesa uno e invecchia; un cuore due; un
    /// artista seguito tre; un album salvato uno e mezzo.
    /// </summary>
    public static IReadOnlyList<Weighted> TopArtists(IEnumerable<Play> plays, IEnumerable<Track>? hearts = null, IEnumerable<Artist>? followed = null,
        IEnumerable<Album>? albums = null, DateTimeOffset? now = null, int limit = 8)
    {
        var at = now ?? DateTimeOffset.UtcNow;
        var table = new Dictionary<string, Weighted>();
        void Add(ArtistRef reference, double weight)
        {
            var key = Normalize.Fold(Normalize.FirstArtist(reference.Name));
            if (key.Length == 0 || weight <= 0) return;
            if (table.TryGetValue(key, out var old))
            {
                // si tiene il riferimento che ha l'identificativo
                var artist = old.Artist.Id is null && reference.Id is not null ? reference : old.Artist;
                table[key] = new Weighted(artist, old.Weight + weight);
            }
            else table[key] = new Weighted(reference, weight);
        }
        foreach (var play in plays)
        {
            if (play.Track.Artists.Count == 0) continue;
            var days = Math.Max(0, (at - play.At).TotalSeconds) / 86_400;
            Add(play.Track.Artists[0], Math.Pow(0.5, days / HalfLifeDays));
        }
        foreach (var track in hearts ?? []) if (track.Artists.Count > 0) Add(track.Artists[0], 2);
        foreach (var artist in followed ?? []) Add(new ArtistRef(artist.Name, artist.Id), 3);
        foreach (var album in albums ?? []) if (album.Artists.Count > 0) Add(album.Artists[0], 1.5);
        return table.Values
            .OrderByDescending(w => w.Weight)
            .ThenBy(w => w.Artist.Name, StringComparer.Ordinal)
            .Take(limit)
            .ToList();
    }

    /// <summary>I generi che contano di più: ogni voce porta il peso del brano da cui viene e i generi del suo album.</summary>
    public static IReadOnlyList<Genre> TopGenres(IEnumerable<(double Weight, IReadOnlyList<Genre> Genres)> items, int limit = 4)
    {
        var table = new Dictionary<int, (Genre Genre, double Weight)>();
        foreach (var item in items)
        {
            foreach (var genre in item.Genres)
            {
                if (genre.Id <= 0) continue;
                table[genre.Id] = table.TryGetValue(genre.Id, out var old) ? (old.Genre, old.Weight + item.Weight) : (genre, item.Weight);
            }
        }
        return table.Values
            .OrderByDescending(e => e.Weight)
            .ThenBy(e => e.Genre.Id)
            .Take(limit)
            .Select(e => e.Genre)
            .ToList();
    }
}
