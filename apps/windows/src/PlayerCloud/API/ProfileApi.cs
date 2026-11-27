// Traduzione di Packages/PlayerCloud/Sources/PlayerCloud/API/ProfileAPI.swift.
// Il proprio profilo e le sue immagini; i profili degli altri e la ricerca.
using System.Globalization;
using System.Text.Json.Serialization;

namespace PlayerCloud;

/// <summary>Quale immagine del profilo.</summary>
public enum ProfileImageSlot
{
    /// <summary>La foto: al massimo 4 MB.</summary>
    Avatar,
    /// <summary>Il banner in cima: al massimo 8 MB.</summary>
    Banner,
    /// <summary>L'immagine dietro a tutta la pagina: al massimo 8 MB.</summary>
    Background,
}

public static class ProfileImageSlots
{
    /// <summary>Il nome nel percorso e nella risposta: <c>avatar</c>, <c>banner</c>, <c>background</c>.</summary>
    public static string RawValue(this ProfileImageSlot slot) => slot switch
    {
        ProfileImageSlot.Avatar => "avatar",
        ProfileImageSlot.Banner => "banner",
        _ => "background",
    };

    /// <summary>Il peso massimo che il server accetta.</summary>
    public static int MaxBytes(this ProfileImageSlot slot) => slot == ProfileImageSlot.Avatar ? 4 * 1024 * 1024 : 8 * 1024 * 1024;

    public static IReadOnlyList<ProfileImageSlot> All { get; } = [ProfileImageSlot.Avatar, ProfileImageSlot.Banner, ProfileImageSlot.Background];
}

public sealed partial class ApiClient
{
    /// <summary>I tipi di immagine che il server riconosce (dai primi byte, non dal tipo dichiarato).</summary>
    public static IReadOnlyList<string> ImageContentTypes { get; } = ["image/png", "image/jpeg", "image/webp", "image/gif"];

    sealed record UserEnvelope
    {
        [JsonPropertyName("user")] public required PublicUser User { get; init; }
    }

    static string? Text(int? number) => number?.ToString(CultureInfo.InvariantCulture);

    /// <summary><c>GET /v1/me</c>: il proprio profilo, i conteggi e i cambi di handle che restano.</summary>
    public async Task<Me> MeAsync(CancellationToken cancellationToken = default)
    {
        var me = await JsonAsync<Me>("GET", ["me"], cancellationToken: cancellationToken).ConfigureAwait(false);
        Remember(me.User);
        return me;
    }

    /// <summary><c>PATCH /v1/me</c>: cambia i campi messi in <paramref name="patch"/>, tutti o nessuno. Risponde come <see cref="MeAsync"/>.</summary>
    public async Task<Me> UpdateProfileAsync(ProfilePatch patch, CancellationToken cancellationToken = default)
    {
        var me = await JsonAsync<Me>("PATCH", ["me"], body: patch, cancellationToken: cancellationToken).ConfigureAwait(false);
        Remember(me.User);
        return me;
    }

    /// <summary>
    /// <c>PUT /v1/me/avatar</c>, <c>/banner</c>, <c>/background</c>: PNG, JPEG, WebP o GIF. Il server riconosce il tipo dai primi
    /// byte, non da <paramref name="contentType"/>. Lancia <see cref="ApiErrorKind.PayloadTooLarge"/> oltre il limite
    /// (<see cref="ProfileImageSlots.MaxBytes"/>).
    /// </summary>
    public async Task<MediaImage> UploadProfileImageAsync(ProfileImageSlot slot, byte[] data, string contentType, CancellationToken cancellationToken = default)
    {
        var reply = await PerformAsync("PUT", ["me", slot.RawValue()], body: new RequestBody.Raw(data, contentType),
                                       cancellationToken: cancellationToken).ConfigureAwait(false);
        var images = Decode<ValueMap<MediaImage>>(reply.Body, reply.Status);
        return images.TryGetValue(slot.RawValue(), out var image) ? image : throw ApiError.InvalidResponse(reply.Status, $"missing {slot.RawValue()}");
    }

    /// <summary><c>DELETE /v1/me/avatar</c>, <c>/banner</c>, <c>/background</c>.</summary>
    public Task DeleteProfileImageAsync(ProfileImageSlot slot, CancellationToken cancellationToken = default) =>
        SendAsync("DELETE", ["me", slot.RawValue()], cancellationToken: cancellationToken);

    /// <summary>
    /// <c>GET /v1/users/:handle</c>: il profilo di qualcuno come lo può vedere chi chiede. Guardarlo conta una visita
    /// al giorno. <see cref="ApiErrorKind.NotFound"/> per chi non esiste, non è verificato o è bloccato.
    /// </summary>
    public async Task<PublicUser> UserAsync(string handle, CancellationToken cancellationToken = default) =>
        (await JsonAsync<UserEnvelope>("GET", ["users", HandleRules.Normalize(handle)], cancellationToken: cancellationToken).ConfigureAwait(false)).User;

    /// <summary><c>GET /v1/users/:handle/playlists</c>: le playlist pubbliche di un profilo, a pagine.</summary>
    public Task<Page<Playlist>> UserPlaylistsAsync(string handle, string? cursor = null, int? limit = null, CancellationToken cancellationToken = default) =>
        JsonAsync<Page<Playlist>>("GET", ["users", HandleRules.Normalize(handle), "playlists"], query: Query(("cursor", cursor), ("limit", Text(limit))),
                                  cancellationToken: cancellationToken);

    /// <summary>
    /// <c>GET /v1/users/search?q=</c>: per inizio dell'handle o del nome, al massimo 20. Con meno di 2 caratteri l'elenco
    /// è vuoto, quindi si può chiamare a ogni tasto.
    /// </summary>
    public async Task<ValueList<CompactUser>> SearchUsersAsync(string text, CancellationToken cancellationToken = default) =>
        (await JsonAsync<ItemList<CompactUser>>("GET", ["users", "search"], query: Query(("q", text)), cancellationToken: cancellationToken).ConfigureAwait(false)).Items;

    /// <summary><c>GET /v1/media/:key</c>: i byte di un'immagine e il suo tipo. Non serve una sessione.</summary>
    public async Task<(byte[] Data, string ContentType)> MediaAsync(MediaImage image, CancellationToken cancellationToken = default)
    {
        var reply = await PerformAsync("GET", ["media", image.Key], authenticated: false, cancellationToken: cancellationToken).ConfigureAwait(false);
        return (reply.Body, reply.ContentType ?? image.Type);
    }
}
