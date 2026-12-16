// Traduzione di Packages/PlayerCore/Sources/PlayerCore/Sources/HostedSource.swift.
using PlayerModels;

namespace PlayerCore;

/// <summary>
/// I brani caricati sul server dell'app stesso (i brani in evidenza, chiave <c>wv:&lt;id&gt;</c>). L'indirizzo dell'audio
/// si costruisce dall'id e dal server dell'app, mai da un link scritto dentro la fotografia del brano: una playlist di
/// qualcun altro non può far scaricare all'app un indirizzo qualunque.
///
/// I brani <c>wv:</c> sono suoi (<see cref="Claims"/>): il risolutore li chiede solo a lei, perché le altre sorgenti
/// troverebbero al massimo un'altra canzone con lo stesso titolo.
/// </summary>
/// <param name="server">L'indirizzo del server dell'app (quello delle impostazioni).</param>
/// <param name="displayName">Il nome da mostrare: quello dell'app.</param>
public sealed class HostedSource(Uri server, string displayName) : PlaybackSource
{
    /// <summary>L'identificativo della sorgente: è quello del server (<c>refs</c> dei brani, docs/API.md «Featured»), non il nome da mostrare.</summary>
    public const string SourceId = "wavo";
    public const string KeyPrefix = "wv:";

    public override string Id => SourceId;
    public override string DisplayName { get; } = displayName;

    /// <summary>L'id di un brano caricato sul server, se la chiave è una delle sue e l'id ha la forma giusta (16 caratteri fra <c>a-z</c> e <c>2-7</c>).</summary>
    public static string? HostedId(Track track)
    {
        if (!track.Key.StartsWith(KeyPrefix, StringComparison.Ordinal)) return null;
        var id = track.Key[KeyPrefix.Length..];
        if (id.Length != 16) return null;
        foreach (var c in id)
            if (c is not (>= 'a' and <= 'z' or >= '2' and <= '7')) return null;
        return id;
    }

    public override bool Claims(Track track) => track.Key.StartsWith(KeyPrefix, StringComparison.Ordinal);

    public override Task<Playable?> ResolveAsync(Track track, CancellationToken cancellationToken = default)
    {
        if (HostedId(track) is not { } hosted) return Task.FromResult<Playable?>(null);
        // come ApiClient: il percorso del server resta, con o senza la barra in fondo
        var root = server.GetLeftPart(UriPartial.Authority) + server.AbsolutePath.TrimEnd('/');
        var url = new Uri($"{root}/v1/tracks/{hosted}/audio");
        // il tipo dell'audio (AAC in .m4a o MP3) lo dice il server nella risposta
        return Task.FromResult<Playable?>(new Playable { Url = url, SourceId = Id, DurationMs = track.DurationMs });
    }
}
