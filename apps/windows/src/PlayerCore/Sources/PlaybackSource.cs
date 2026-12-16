// Traduzione di Packages/PlayerCore/Sources/PlayerCore/Sources/PlaybackSource.swift e PreviewSource.swift.
using System.Text.RegularExpressions;
using PlayerModels;

namespace PlayerCore;

/// <summary>
/// Da dove arriva l'audio. Ogni sorgente è un pezzo che si attacca e si stacca: il resto del lettore non sa quali ci
/// sono, chiede a <see cref="SourceResolver"/> e suona quello che torna.
///
/// Per aggiungerne una da fuori di questo modulo (i file sul disco, per esempio, che vivono nel modulo dell'audio)
/// basta un tipo che rispetta questa interfaccia, registrato con <see cref="SourceResolver.Register"/>. Partendo da
/// <see cref="PlaybackSource"/> servono solo <c>Id</c>, <c>DisplayName</c> e <c>ResolveAsync</c>: il resto ha un
/// comportamento di serie.
/// </summary>
public interface IPlaybackSource
{
    /// <summary>Il nome corto e fisso della sorgente: finisce in <c>Playable.SourceId</c> e nelle impostazioni.</summary>
    string Id { get; }
    /// <summary>Il nome da mostrare.</summary>
    string DisplayName { get; }
    /// <summary>Vero se dà solo anteprime: il risolutore la tiene per ultima, e chi mostra dice che è un'anteprima.</summary>
    bool IsPreviewOnly { get; }

    /// <summary>
    /// L'audio di quel brano, o <c>null</c> se la sorgente non ce l'ha. Un candidato si accetta solo quando è la stessa
    /// registrazione (<see cref="TrackMatcher"/> dice <c>Same</c>): meglio niente che un'altra versione.
    /// </summary>
    Task<Playable?> ResolveAsync(Track track, CancellationToken cancellationToken = default);

    /// <summary>Il catalogo proprio della sorgente; vuoto per quelle che sanno solo trovare un brano dato.</summary>
    Task<IReadOnlyList<Track>> SearchAsync(string query, int limit, CancellationToken cancellationToken = default);

    /// <summary>
    /// Quello che basta alla sorgente per ritrovare un audio già trovato senza cercarlo di nuovo (il suo
    /// identificativo, non l'indirizzo: gli indirizzi scadono o portano credenziali). <c>null</c> se non c'è.
    /// </summary>
    string? Reference(Playable playable);

    /// <summary>L'audio dato un riferimento salvato; <c>null</c> se non vale più. Nel Swift: <c>playable(reference:track:)</c>.</summary>
    Task<Playable?> PlayableAsync(string reference, Track track, CancellationToken cancellationToken = default);

    /// <summary>
    /// Vero se il brano è suo e di nessun altro (i brani caricati sul server dell'app, per esempio): il risolutore lo
    /// chiede solo a lei, qualunque sia l'ordine scelto, invece di farlo cercare per titolo alle altre.
    /// </summary>
    bool Claims(Track track);
}

/// <summary>Una sorgente col comportamento di serie del protocollo Swift: niente catalogo, niente riferimenti.</summary>
public abstract class PlaybackSource : IPlaybackSource
{
    public abstract string Id { get; }
    public abstract string DisplayName { get; }
    public virtual bool IsPreviewOnly => false;

    public abstract Task<Playable?> ResolveAsync(Track track, CancellationToken cancellationToken = default);

    public virtual Task<IReadOnlyList<Track>> SearchAsync(string query, int limit, CancellationToken cancellationToken = default) =>
        Task.FromResult<IReadOnlyList<Track>>([]);

    public virtual string? Reference(Playable playable) => null;

    public virtual Task<Playable?> PlayableAsync(string reference, Track track, CancellationToken cancellationToken = default) =>
        Task.FromResult<Playable?>(null);

    public virtual bool Claims(Track track) => false;
}

internal static class SourceMatch
{
    /// <summary>Fra i candidati, quello che è la stessa registrazione del brano chiesto; il più somigliante se sono più d'uno.</summary>
    internal static T? Pick<T>(Track track, IEnumerable<T> items, Func<T, TrackMatcher.Candidate> candidate) where T : class
    {
        var wanted = TrackMatcher.Candidate.From(track);
        T? best = null;
        var bestScore = 0.0;
        foreach (var item in items)
        {
            var other = candidate(item);
            if (TrackMatcher.VerdictOf(wanted, other) != TrackMatcher.Verdict.Same) continue;
            var score = TrackMatcher.Score(wanted, other);
            if (score > bestScore) { best = item; bestScore = score; }
        }
        return best;
    }

    /// <summary>Le parole con cui cercare un brano in un catalogo: titolo senza code e primo artista, come li scriverebbe una persona.</summary>
    internal static string Query(Track track)
    {
        var title = Normalize.CleanTitle(track.Title);
        var artist = Normalize.FirstArtist(track.PrimaryArtist);
        return artist.Length == 0 ? title : $"{title} {artist}";
    }

    static string LastComponent(string name) => name.Split('/', StringSplitOptions.RemoveEmptyEntries).LastOrDefault() ?? name;

    /// <summary>L'estensione di un nome di file, senza il punto.</summary>
    internal static string FileExtension(string name)
    {
        var last = LastComponent(name);
        var dot = last.LastIndexOf('.');
        return dot <= 0 ? "" : last[(dot + 1)..];
    }

    /// <summary>Il nome di un file senza cartelle né estensione.</summary>
    internal static string BaseName(string name)
    {
        var last = LastComponent(name);
        var dot = last.LastIndexOf('.');
        return dot <= 0 ? last : last[..dot];
    }

    /// <summary>Il tipo dell'audio dall'estensione del file.</summary>
    internal static string? Mime(string extension) => extension.ToLowerInvariant() switch
    {
        "mp3" => "audio/mpeg",
        "m4a" or "mp4" or "aac" or "m4b" => "audio/mp4",
        "flac" => "audio/flac",
        "ogg" or "oga" => "audio/ogg",
        "opus" => "audio/opus",
        "wav" => "audio/wav",
        "aif" or "aiff" => "audio/aiff",
        _ => null,
    };

    /// <summary>L'estensione dell'ultimo pezzo del percorso di un indirizzo, come <c>URL.pathExtension</c>.</summary>
    internal static string PathExtension(Uri url) => FileExtension(Uri.UnescapeDataString(url.AbsolutePath));
}

/// <summary>
/// L'anteprima di trenta secondi: quando nessuna sorgente ha il brano intero, almeno si sente com'è.
///
/// Usa l'anteprima che il brano porta già, se vale ancora (quelle di alcuni cataloghi scadono dopo un quarto d'ora:
/// l'indirizzo lo dice con <c>exp=</c>); se no rilegge il brano dal catalogo, e in ultimo lo cerca per titolo e artista.
/// </summary>
public sealed class PreviewSource(ICatalogProvider? catalog = null, string displayName = "Preview", Func<DateTimeOffset>? now = null) : PlaybackSource
{
    public override string Id => "preview";
    public override string DisplayName { get; } = displayName;
    public override bool IsPreviewOnly => true;

    readonly Func<DateTimeOffset> now = now ?? (() => DateTimeOffset.UtcNow);

    static readonly Regex Expiry = new(@"exp=\d{9,11}", RegexOptions.CultureInvariant);

    public override async Task<Playable?> ResolveAsync(Track track, CancellationToken cancellationToken = default)
    {
        // Il brano può arrivare da un amico o dal server: un'anteprima che non è https non si apre (RemoteAddress).
        if (track.Preview is { } url && Usable(url)) return Make(url);
        if (catalog is null) return null;
        try
        {
            if (await catalog.RefreshAsync(track, cancellationToken).ConfigureAwait(false) is { Preview: { } fresh } && Usable(fresh))
                return Make(fresh);
        }
        catch (Exception) when (!cancellationToken.IsCancellationRequested) { }
        var hits = (await catalog.SearchTracksAsync(SourceMatch.Query(track), 8, cancellationToken).ConfigureAwait(false))
            .Where(t => RemoteAddress.IsAllowed(t.Preview)).ToList();
        return SourceMatch.Pick(track, hits, TrackMatcher.Candidate.From) is { Preview: { } found } ? Make(found) : null;
    }

    bool Usable(Uri url) => RemoteAddress.IsAllowed(url) && !IsExpired(url, now());

    Playable Make(Uri url) => new()
    {
        Url = url, SourceId = Id, IsPreview = true, DurationMs = 30_000, Mime = SourceMatch.Mime(SourceMatch.PathExtension(url)),
    };

    /// <summary>Vero se l'indirizzo porta una scadenza (<c>exp=&lt;secondi dal 1970&gt;</c>) già passata, o che passa fra meno di un minuto.</summary>
    internal static bool IsExpired(Uri url, DateTimeOffset date)
    {
        var match = Expiry.Match(url.AbsoluteUri);
        if (!match.Success || Text.Double(match.Value[4..]) is not double expiry) return false;
        return expiry < date.ToUnixTimeMilliseconds() / 1000.0 + 60;
    }
}
