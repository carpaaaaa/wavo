// Traduzione di Packages/PlayerCloud/Sources/PlayerCloud/API/FeaturedAPI.swift.
// I brani in evidenza: canzoni caricate sul server dell'app stesso, che la Home mette in cima a «Popular right now». La
// lista è pubblica (niente token) e il server la tiene in cache cinque minuti. L'audio lo suona HostedSource di
// PlayerCore, dall'id della chiave wv:<id>.
using System.Text.Json.Serialization;
using PlayerModels;

namespace PlayerCloud;

/// <summary>La risposta di <c>GET /v1/featured</c>: i brani letti uno per uno, senza far cadere tutto per uno scritto male.</summary>
sealed record FeaturedAnswer
{
    [JsonPropertyName("tracks"), JsonConverter(typeof(TolerantTrackListConverter))]
    public ValueList<Track> Tracks { get; init => field = value ?? []; } = [];
}

public sealed partial class ApiClient
{
    /// <summary><c>GET /v1/featured</c>: i brani in evidenza, in ordine. Quelli senza chiave <c>wv:</c> o senza titolo si scartano.</summary>
    public async Task<IReadOnlyList<Track>> FeaturedTracksAsync(CancellationToken cancellationToken = default)
    {
        var answer = await JsonAsync<FeaturedAnswer>("GET", ["featured"], authenticated: false, cancellationToken: cancellationToken).ConfigureAwait(false);
        return answer.Tracks.Where(track => track.Key.StartsWith("wv:", StringComparison.Ordinal) && track.Title.Length > 0).ToList();
    }
}
