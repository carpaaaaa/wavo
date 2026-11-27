// Traduzione di Packages/PlayerImport/Sources/PlayerImport/Links/LinkImporter.swift.
namespace PlayerImport;

/// <summary>
/// Dal link incollato alla raccolta: riconosce il servizio e sceglie la strada pulita che c'è. Dove non ce n'è nessuna
/// lo dice, e indica il file.
/// </summary>
public sealed class LinkImporter
{
    readonly HttpClient http;
    readonly ClientIdentity identity;
    /// <summary>Se la persona ha collegato la propria app, le playlist di Spotify si leggono intere da lì.</summary>
    readonly SpotifyWebApi? spotify;

    /// <summary>
    /// Un lettore solo per tutti i link, così il ritmo delle richieste è uno solo. L'app lo può usare anche per chiedere il
    /// codice ISRC di un brano (<see cref="DeezerReader.TrackAsync"/>).
    /// </summary>
    public DeezerReader Deezer { get; }

    /// <param name="http">La rete; senza, quella di serie (<see cref="ImportHttp.Shared"/>).</param>
    public LinkImporter(ClientIdentity identity, HttpClient? http = null, ImportClock? clock = null, SpotifyWebApi? spotify = null)
    {
        this.http = http ?? ImportHttp.Shared;
        this.identity = identity;
        this.spotify = spotify;
        Deezer = new DeezerReader(this.http, identity, clock);
    }

    /// <summary>Legge un link scritto o incollato, seguendo anche quelli accorciati.</summary>
    public async Task<ImportBundle> ReadAsync(string text, CancellationToken cancellationToken = default) =>
        await ReadAsync(await LinkParser.ResolveAsync(text, http, identity, cancellationToken).ConfigureAwait(false), cancellationToken).ConfigureAwait(false);

    public async Task<ImportBundle> ReadAsync(ParsedLink link, CancellationToken cancellationToken = default)
    {
        if (link.Support is LinkSupport.FileOnly fileOnly) throw new ImportException(new ImportError.NoHonestReader(link.Service, fileOnly.Suggestion));
        return link.Service switch
        {
            MusicService.Deezer => await DeezerBundleAsync(link, cancellationToken).ConfigureAwait(false),
            MusicService.Spotify => await SpotifyBundleAsync(link, cancellationToken).ConfigureAwait(false),
            MusicService.AppleMusic => await new AppleMusicPageReader(http, identity).ReadAsync(link, cancellationToken).ConfigureAwait(false),
            _ => throw new ImportException(new ImportError.UnsupportedLinkKind(link.Service, link.Kind)),
        };
    }

    async Task<ImportBundle> DeezerBundleAsync(ParsedLink link, CancellationToken cancellationToken)
    {
        ImportedCollection collection;
        switch (link.Kind)
        {
            case LinkKind.Playlist: collection = await Deezer.PlaylistAsync(link.Id, cancellationToken).ConfigureAwait(false); break;
            case LinkKind.Album: collection = await Deezer.AlbumAsync(link.Id, cancellationToken).ConfigureAwait(false); break;
            case LinkKind.Artist: collection = await Deezer.ArtistAsync(link.Id, cancellationToken).ConfigureAwait(false); break;
            case LinkKind.User: return await Deezer.UserAsync(link.Id, cancellationToken).ConfigureAwait(false);
            default:
                var track = await Deezer.TrackAsync(link.Id, cancellationToken).ConfigureAwait(false);
                collection = new ImportedCollection(track.Title, CollectionKind.Playlist, ImportOrigin.DeezerApi, items: [track], sourceUrl: link.CanonicalUrl);
                break;
        }
        var bundle = new ImportBundle([collection]);
        if (collection.Completeness == ImportCompleteness.Partial)
            bundle.Warnings.Add($"{collection.Name}: only {collection.Items.Count} of {collection.DeclaredCount ?? 0} tracks could be read.");
        return bundle;
    }

    async Task<ImportBundle> SpotifyBundleAsync(ParsedLink link, CancellationToken cancellationToken)
    {
        switch (link.Kind)
        {
            case LinkKind.Playlist:
                // l'account collegato legge intere solo le playlist della persona: per le altre resta la pagina pubblica
                if (spotify is not null)
                {
                    try
                    {
                        var bundle = await spotify.PlaylistAsync(link.Id, cancellationToken).ConfigureAwait(false);
                        if (bundle.TrackCount > 0) return bundle;
                    }
                    catch (OperationCanceledException)
                    {
                        throw;
                    }
                    catch (ImportException e) when (e.Error is ImportError.UnauthorizedCase)
                    {
                        throw;
                    }
                    catch (Exception)
                    {
                        // si passa alla pagina pubblica
                    }
                }
                return await new SpotifyPageReader(http, identity).PlaylistAsync(link.Id, cancellationToken).ConfigureAwait(false);
            case LinkKind.Album:
                return await new SpotifyPageReader(http, identity).AlbumAsync(link.Id, cancellationToken).ConfigureAwait(false);
            default:
                throw new ImportException(new ImportError.UnsupportedLinkKind(MusicService.Spotify, link.Kind));
        }
    }
}
