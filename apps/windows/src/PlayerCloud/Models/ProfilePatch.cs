// Traduzione di Packages/PlayerCloud/Sources/PlayerCloud/Models/ProfilePatch.swift e di Field in Playlist.swift.
using System.Text.Json;
using System.Text.Json.Serialization;
using PlayerModels;

namespace PlayerCloud;

/// <summary>
/// Un valore che una modifica può lasciare com'è, svuotare o cambiare: nel JSON sono un campo assente, <c>null</c> e il
/// valore. Il valore di base (<c>default</c>) è <see cref="Unchanged"/>.
/// </summary>
public readonly record struct Field<T>
{
    enum State { Unchanged, Clear, Set }

    readonly State state;
    readonly T? value;

    Field(State state, T? value) { this.state = state; this.value = value; }

    public static Field<T> Unchanged => default;
    public static Field<T> Clear => new(State.Clear, default);
    public static Field<T> Set(T value) => new(State.Set, value);

    public static implicit operator Field<T>(T value) => Set(value);

    public bool IsUnchanged => state == State.Unchanged;
    public bool IsClear => state == State.Clear;
    public bool IsSet => state == State.Set;
    /// <summary>Il valore nuovo, solo per <see cref="Set"/>.</summary>
    public T? Value => value;

    /// <summary>Scrive il campo solo se cambia: <c>null</c> per svuotarlo.</summary>
    internal void Write(Utf8JsonWriter writer, string name, JsonSerializerOptions options, Func<T, object?>? transform = null)
    {
        switch (state)
        {
            case State.Clear:
                writer.WriteNull(name);
                break;
            case State.Set:
                writer.WritePropertyName(name);
                var written = transform is null ? (object?)value : transform(value!);
                JsonSerializer.Serialize(writer, written, written?.GetType() ?? typeof(object), options);
                break;
        }
    }
}

/// <summary>Scrittura dei campi facoltativi: un valore nullo non parte.</summary>
static class PatchWriter
{
    public static void Optional<T>(Utf8JsonWriter writer, string name, T? value, JsonSerializerOptions options)
    {
        if (value is null) return;
        writer.WritePropertyName(name);
        JsonSerializer.Serialize(writer, value, options);
    }
}

/// <summary>Le modifiche alla privacy: solo i campi messi partono.</summary>
[JsonConverter(typeof(PrivacyPatchConverter))]
public sealed record PrivacyPatch
{
    public ShareListening? ShareListening { get; init; }
    /// <summary>Una sessione privata fino a quel momento; <see cref="Field{T}.Clear"/> la chiude subito.</summary>
    public Field<DateTimeOffset> PrivateUntil { get; init; }
    public FriendRequestPolicy? FriendRequests { get; init; }
    public bool? Discoverable { get; init; }
    public bool? ShowPlaylists { get; init; }
    public bool? Leaderboard { get; init; }
    public bool? ShowViews { get; init; }
    public bool? ShowDiscord { get; init; }
    public ListenAlongPolicy? ListenAlong { get; init; }
    public TasteAudience? TasteAudience { get; init; }
}

sealed class PrivacyPatchConverter : JsonConverter<PrivacyPatch>
{
    public override PrivacyPatch Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options) =>
        throw new NotSupportedException("A privacy patch is only written.");

    public override void Write(Utf8JsonWriter writer, PrivacyPatch value, JsonSerializerOptions options)
    {
        writer.WriteStartObject();
        PatchWriter.Optional(writer, "share_listening", value.ShareListening, options);
        value.PrivateUntil.Write(writer, "private_until", options, date => new ServerTime(date));
        PatchWriter.Optional(writer, "friend_requests", value.FriendRequests, options);
        PatchWriter.Optional(writer, "discoverable", value.Discoverable, options);
        PatchWriter.Optional(writer, "show_playlists", value.ShowPlaylists, options);
        PatchWriter.Optional(writer, "leaderboard", value.Leaderboard, options);
        PatchWriter.Optional(writer, "show_views", value.ShowViews, options);
        PatchWriter.Optional(writer, "show_discord", value.ShowDiscord, options);
        PatchWriter.Optional(writer, "listen_along", value.ListenAlong, options);
        PatchWriter.Optional(writer, "taste_audience", value.TasteAudience, options);
        writer.WriteEndObject();
    }
}

/// <summary>
/// Le modifiche al proprio profilo (<c>PATCH /v1/me</c>): solo i campi messi partono, e il server le applica tutte o
/// nessuna. I testi si svuotano con una stringa vuota, gli elenchi con un elenco vuoto, il resto con <see cref="Field{T}.Clear"/>.
/// </summary>
[JsonConverter(typeof(ProfilePatchConverter))]
public sealed record ProfilePatch
{
    public string? DisplayName { get; init; }
    public string? Bio { get; init; }
    public string? Pronouns { get; init; }
    public string? Location { get; init; }
    public Field<string> Accent { get; init; }
    public Field<string> BannerColor { get; init; }
    public Field<ProfileTheme> Theme { get; init; }
    public Field<ProfileCard> Card { get; init; }
    public NameEffect? NameEffect { get; init; }
    public Field<AvatarRing> AvatarRing { get; init; }
    public Field<ProfileStatus> Status { get; init; }
    public ValueList<ShowcaseEntry>? Showcase { get; init; }
    public Field<Track> Anthem { get; init; }
    /// <summary>Le canzoni del profilo, fino a 3: nullo non le tocca, un elenco vuoto le toglie. Vince su <see cref="Anthem"/>.</summary>
    public ValueList<Track>? Anthems { get; init; }
    public ValueList<ProfileLink>? Links { get; init; }
    public ValueList<FeaturedBadge>? FeaturedBadges { get; init; }
    public string? Handle { get; init; }
    public AccountLanguage? Language { get; init; }
    public PrivacyPatch? Privacy { get; init; }
}

sealed class ProfilePatchConverter : JsonConverter<ProfilePatch>
{
    public override ProfilePatch Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options) =>
        throw new NotSupportedException("A profile patch is only written.");

    public override void Write(Utf8JsonWriter writer, ProfilePatch value, JsonSerializerOptions options)
    {
        writer.WriteStartObject();
        PatchWriter.Optional(writer, "display_name", value.DisplayName, options);
        PatchWriter.Optional(writer, "bio", value.Bio, options);
        PatchWriter.Optional(writer, "pronouns", value.Pronouns, options);
        PatchWriter.Optional(writer, "location", value.Location, options);
        value.Accent.Write(writer, "accent", options);
        value.BannerColor.Write(writer, "banner_color", options);
        value.Theme.Write(writer, "theme", options);
        value.Card.Write(writer, "card", options);
        PatchWriter.Optional(writer, "name_effect", value.NameEffect, options);
        value.AvatarRing.Write(writer, "avatar_ring", options);
        value.Status.Write(writer, "status", options);
        PatchWriter.Optional(writer, "showcase", value.Showcase, options);
        value.Anthem.Write(writer, "anthem", options, track => Snapshot.Fitting(track));
        PatchWriter.Optional(writer, "anthems", value.Anthems?.Take(3).Select(Snapshot.Fitting).ToValueList(), options);
        PatchWriter.Optional(writer, "links", value.Links, options);
        PatchWriter.Optional(writer, "featured_badges", value.FeaturedBadges, options);
        PatchWriter.Optional(writer, "handle", value.Handle, options);
        PatchWriter.Optional(writer, "language", value.Language, options);
        PatchWriter.Optional(writer, "privacy", value.Privacy, options);
        writer.WriteEndObject();
    }
}
