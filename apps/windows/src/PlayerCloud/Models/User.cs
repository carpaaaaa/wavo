// Traduzione di Packages/PlayerCloud/Sources/PlayerCloud/Models/User.swift.
using System.Globalization;
using System.Text.Json;
using System.Text.Json.Serialization;
using PlayerModels;

namespace PlayerCloud;

// Valori scelti da un elenco

[JsonConverter(typeof(OpenValueConverter<NameEffect>))]
public readonly record struct NameEffect(string RawValue) : IOpenValue<NameEffect>
{
    public static NameEffect Create(string rawValue) => new(rawValue);
    public static readonly NameEffect None = new("none");
    public static readonly NameEffect Glow = new("glow");
    public static readonly NameEffect Gradient = new("gradient");
    public static readonly NameEffect Shimmer = new("shimmer");
    public static readonly NameEffect Typewriter = new("typewriter");
    public static readonly NameEffect Tint = new("tint");
    public static readonly NameEffect Wave = new("wave");
    public static readonly NameEffect Offset = new("offset");
    public override string ToString() => RawValue;
}

[JsonConverter(typeof(OpenValueConverter<RingStyle>))]
public readonly record struct RingStyle(string RawValue) : IOpenValue<RingStyle>
{
    public static RingStyle Create(string rawValue) => new(rawValue);
    public static readonly RingStyle None = new("none");
    public static readonly RingStyle Solid = new("solid");
    public static readonly RingStyle Glow = new("glow");
    public static readonly RingStyle Double = new("double");
    public override string ToString() => RawValue;
}

[JsonConverter(typeof(OpenValueConverter<ShowcaseKind>))]
public readonly record struct ShowcaseKind(string RawValue) : IOpenValue<ShowcaseKind>
{
    public static ShowcaseKind Create(string rawValue) => new(rawValue);
    public static readonly ShowcaseKind Track = new("track");
    public static readonly ShowcaseKind Album = new("album");
    public static readonly ShowcaseKind Artist = new("artist");
    public static readonly ShowcaseKind Playlist = new("playlist");
    public override string ToString() => RawValue;
}

[JsonConverter(typeof(OpenValueConverter<LinkKind>))]
public readonly record struct LinkKind(string RawValue) : IOpenValue<LinkKind>
{
    public static LinkKind Create(string rawValue) => new(rawValue);
    public static readonly LinkKind Website = new("website");
    public static readonly LinkKind Instagram = new("instagram");
    public static readonly LinkKind Tiktok = new("tiktok");
    public static readonly LinkKind Youtube = new("youtube");
    public static readonly LinkKind X = new("x");
    public static readonly LinkKind Twitch = new("twitch");
    public static readonly LinkKind Discord = new("discord");
    public static readonly LinkKind Github = new("github");
    public static readonly LinkKind Soundcloud = new("soundcloud");
    public static readonly LinkKind Spotify = new("spotify");
    public static readonly LinkKind Other = new("other");
    public override string ToString() => RawValue;
}

/// <summary>La lingua delle email: <c>en</c> o <c>it</c>.</summary>
[JsonConverter(typeof(OpenValueConverter<AccountLanguage>))]
public readonly record struct AccountLanguage(string RawValue) : IOpenValue<AccountLanguage>
{
    public static AccountLanguage Create(string rawValue) => new(rawValue);
    public static readonly AccountLanguage English = new("en");
    public static readonly AccountLanguage Italian = new("it");
    public override string ToString() => RawValue;
}

[JsonConverter(typeof(OpenValueConverter<ShareListening>))]
public readonly record struct ShareListening(string RawValue) : IOpenValue<ShareListening>
{
    public static ShareListening Create(string rawValue) => new(rawValue);
    public static readonly ShareListening Friends = new("friends");
    public static readonly ShareListening Off = new("off");
    public override string ToString() => RawValue;
}

/// <summary>Chi può seguire la mia sessione di ascolto (src/session.js del server).</summary>
[JsonConverter(typeof(OpenValueConverter<ListenAlongPolicy>))]
public readonly record struct ListenAlongPolicy(string RawValue) : IOpenValue<ListenAlongPolicy>
{
    public static ListenAlongPolicy Create(string rawValue) => new(rawValue);
    public static readonly ListenAlongPolicy Everyone = new("everyone");
    public static readonly ListenAlongPolicy FriendsFollowers = new("friends_followers");
    public static readonly ListenAlongPolicy Friends = new("friends");
    public static readonly ListenAlongPolicy Off = new("off");
    public override string ToString() => RawValue;
}

/// <summary>A chi si mostra la sintesi dei gusti, se è condivisa.</summary>
[JsonConverter(typeof(OpenValueConverter<TasteAudience>))]
public readonly record struct TasteAudience(string RawValue) : IOpenValue<TasteAudience>
{
    public static TasteAudience Create(string rawValue) => new(rawValue);
    public static readonly TasteAudience Friends = new("friends");
    public static readonly TasteAudience Everyone = new("everyone");
    public override string ToString() => RawValue;
}

[JsonConverter(typeof(OpenValueConverter<FriendRequestPolicy>))]
public readonly record struct FriendRequestPolicy(string RawValue) : IOpenValue<FriendRequestPolicy>
{
    public static FriendRequestPolicy Create(string rawValue) => new(rawValue);
    public static readonly FriendRequestPolicy Everyone = new("everyone");
    public static readonly FriendRequestPolicy FriendsOfFriends = new("friends_of_friends");
    public static readonly FriendRequestPolicy Nobody = new("nobody");
    public override string ToString() => RawValue;
}

/// <summary>Il rapporto fra chi guarda un profilo e chi lo ha.</summary>
[JsonConverter(typeof(OpenValueConverter<Relation>))]
public readonly record struct Relation(string RawValue) : IOpenValue<Relation>
{
    public static Relation Create(string rawValue) => new(rawValue);
    public static readonly Relation Me = new("self");
    public static readonly Relation Friend = new("friend");
    public static readonly Relation RequestSent = new("request_sent");
    public static readonly Relation RequestReceived = new("request_received");
    public static readonly Relation None = new("none");
    public override string ToString() => RawValue;
}

// I pezzi del profilo

/// <summary>
/// La sfumatura della scheda: da 1 a 3 colori <c>#RRGGBB</c>, un angolo in gradi interi da 0 a 360 e, facoltativo,
/// il carattere del nome (<c>jakarta</c>, <c>grotesk</c>, <c>serif</c>, <c>wide</c>).
/// </summary>
public sealed record ProfileTheme(
    [property: JsonPropertyName("colors")] ValueList<string> Colors,
    [property: JsonPropertyName("angle")] int Angle = 135,
    [property: JsonPropertyName("font")] string? Font = null);

/// <summary>Come la scheda del profilo sta sopra lo sfondo: opacità da 0,2 a 1, sfocatura da 0 a 40.</summary>
public sealed record ProfileCard(
    [property: JsonPropertyName("opacity")] double Opacity = 1,
    [property: JsonPropertyName("blur")] double Blur = 0);

/// <summary>L'anello attorno alla foto.</summary>
public sealed record AvatarRing(
    [property: JsonPropertyName("color")] string Color,
    [property: JsonPropertyName("style")] RingStyle Style);

/// <summary>Lo stato scritto dalla persona. Uno scaduto il server non lo mostra più.</summary>
public sealed record ProfileStatus(
    [property: JsonPropertyName("emoji")] string? Emoji = null,
    string? Text = "",
    [property: JsonPropertyName("expires_at")] ServerTime? ExpiresAt = null)
{
    [JsonPropertyName("text")] public string Text { get; init => field = value ?? ""; } = Text ?? "";

    /// <summary>Quanti caratteri può avere il testo (il limite del server).</summary>
    public const int MaxTextCharacters = 60;

    /// <summary>
    /// Vero finché non è scaduto. Uno scaduto il server non lo manda più, ma una copia tenuta in memoria sì: si controlla
    /// anche qui, senza rete.
    /// </summary>
    public bool IsActive(DateTimeOffset? now = null) => ExpiresAt is not { } expires || expires.Date > (now ?? DateTimeOffset.UtcNow);

    /// <summary>Questo stato se è ancora valido, altrimenti niente.</summary>
    public ProfileStatus? IfActive(DateTimeOffset? now = null) => IsActive(now) ? this : null;
}

/// <summary>Una cosa in vetrina sul profilo: il tipo e un'istantanea libera (al massimo 2 kB), che il server conserva com'è.</summary>
[JsonConverter(typeof(ShowcaseEntryConverter))]
public sealed record ShowcaseEntry
{
    public ShowcaseKind Kind { get; init; }
    /// <summary>Tutti i campi dell'istantanea tranne <c>kind</c>.</summary>
    public ValueMap<JsonValue> Fields { get; init => field = (value ?? ValueMap<JsonValue>.Empty).Removing("kind"); } = ValueMap<JsonValue>.Empty;

    public ShowcaseEntry(ShowcaseKind kind, ValueMap<JsonValue> fields)
    {
        Kind = kind; Fields = fields;
    }

    /// <summary>Un brano in vetrina, con la sua istantanea intera.</summary>
    public ShowcaseEntry(Track track)
        : this(ShowcaseKind.Track, ObjectOf(Snapshot.Fitting(track)) ?? ValueMap.Of(("key", JsonValue.String(track.Key)), ("title", JsonValue.String(track.Title)))) { }

    public ShowcaseEntry(AlbumSnapshot album)
        : this(ShowcaseKind.Album, ObjectOf(album) ?? ValueMap.Of(("key", JsonValue.String(album.Key)), ("title", JsonValue.String(album.Title)))) { }

    public ShowcaseEntry(ArtistSnapshot artist)
        : this(ShowcaseKind.Artist, ObjectOf(artist) ?? ValueMap.Of(("key", JsonValue.String(artist.Key)), ("name", JsonValue.String(artist.Name)))) { }

    /// <summary>Una playlist in vetrina: l'id e il nome bastano per aprirla.</summary>
    public ShowcaseEntry(string playlistId, string name)
        : this(ShowcaseKind.Playlist, ValueMap.Of(("id", JsonValue.String(playlistId)), ("name", JsonValue.String(name)))) { }

    static ValueMap<JsonValue>? ObjectOf<T>(T value)
    {
        try { return JsonValue.Encoding(value).ObjectValue; }
        catch (JsonException) { return null; }
    }

    public string? Key => Fields.TryGetValue("key", out var key) ? key.StringValue : null;
    public string? Title => (Fields.TryGetValue("title", out var title) ? title.StringValue : null)
                            ?? (Fields.TryGetValue("name", out var name) ? name.StringValue : null);

    /// <summary>Il brano, se questa voce è un brano con un'istantanea leggibile.</summary>
    public Track? Track => Kind == ShowcaseKind.Track ? Try(() => JsonValue.Object(Fields).Decoded<Track>()) : null;
    public AlbumSnapshot? Album => Kind == ShowcaseKind.Album ? Try(() => JsonValue.Object(Fields).Decoded<AlbumSnapshot>()) : null;
    public ArtistSnapshot? Artist => Kind == ShowcaseKind.Artist ? Try(() => JsonValue.Object(Fields).Decoded<ArtistSnapshot>()) : null;

    static T? Try<T>(Func<T> read) where T : class
    {
        try { return read(); }
        catch (Exception error) when (error is JsonException or FormatException or InvalidOperationException or NotSupportedException) { return null; }
    }
}

sealed class ShowcaseEntryConverter : JsonConverter<ShowcaseEntry>
{
    public override ShowcaseEntry Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        var value = JsonValue.Read(ref reader);
        var fields = value.ObjectValue ?? throw new JsonException("A showcase entry must be an object.");
        var kind = fields.TryGetValue("kind", out var raw) ? raw.StringValue ?? "" : "";
        return new ShowcaseEntry(ShowcaseKind.Create(kind), fields);
    }

    public override void Write(Utf8JsonWriter writer, ShowcaseEntry value, JsonSerializerOptions options) =>
        JsonValue.Object(value.Fields.Setting("kind", JsonValue.String(value.Kind.RawValue ?? ""))).Write(writer);
}

/// <summary>Un link del profilo: solo https, al massimo 200 caratteri.</summary>
public sealed record ProfileLink(
    [property: JsonPropertyName("kind")] LinkKind Kind,
    [property: JsonPropertyName("url")] string Url,
    [property: JsonPropertyName("label")] string? Label = null);

/// <summary>L'account Discord collegato.</summary>
public sealed record DiscordAccount([property: JsonPropertyName("username")] string Username);

public sealed record PrivacySettings
{
    // Quello che manca vale come le impostazioni di base del server.
    [JsonPropertyName("share_listening")] public ShareListening ShareListening { get; init; } = ShareListening.Friends;
    /// <summary>Fino a quando l'ascolto non si condivide (una sessione privata), o nullo.</summary>
    [JsonPropertyName("private_until")] public ServerTime? PrivateUntil { get; init; }
    [JsonPropertyName("friend_requests")] public FriendRequestPolicy FriendRequests { get; init; } = FriendRequestPolicy.Everyone;
    [JsonPropertyName("discoverable")] public bool Discoverable { get; init; } = true;
    [JsonPropertyName("show_playlists")] public bool ShowPlaylists { get; init; } = true;
    [JsonPropertyName("leaderboard")] public bool Leaderboard { get; init; } = true;
    [JsonPropertyName("show_views")] public bool ShowViews { get; init; } = true;
    [JsonPropertyName("show_discord")] public bool ShowDiscord { get; init; }
    /// <summary>Vero se la sintesi dei gusti è condivisa (su Windows si legge soltanto: la pubblica il Mac).</summary>
    [JsonPropertyName("share_taste")] public bool ShareTaste { get; init; }
    /// <summary>A chi si mostrano i gusti condivisi (un server di prima non lo manda: amici).</summary>
    [JsonPropertyName("taste_audience")] public TasteAudience TasteAudience { get; init; } = TasteAudience.Friends;
    /// <summary>Chi può seguire la mia sessione (un server di prima non lo manda: amici).</summary>
    [JsonPropertyName("listen_along")] public ListenAlongPolicy ListenAlong { get; init; } = ListenAlongPolicy.Friends;
}

// Il profilo

/// <summary>
/// La parte del profilo uguale nelle due viste (quella privata e quella che vedono gli altri). <see cref="PrivateUser"/>
/// e <see cref="PublicUser"/> la estendono: nel JSON i campi stanno tutti nello stesso oggetto.
/// </summary>
public record UserProfile : IJsonOnDeserialized
{
    [JsonPropertyName("id")] public required string Id { get; init; }
    [JsonPropertyName("handle")] public required string Handle { get; init; }
    [JsonPropertyName("display_name")] public string DisplayName { get => displayName ?? Handle; init => displayName = value; }
    [JsonPropertyName("bio")] public string Bio { get; init => field = value ?? ""; } = "";
    [JsonPropertyName("pronouns")] public string Pronouns { get; init => field = value ?? ""; } = "";
    [JsonPropertyName("location")] public string Location { get; init => field = value ?? ""; } = "";
    [JsonPropertyName("accent")] public string? Accent { get; init; }
    /// <summary>Il colore del banner quando non c'è un'immagine.</summary>
    [JsonPropertyName("banner_color")] public string? BannerColor { get; init; }
    [JsonPropertyName("avatar")] public MediaImage? Avatar { get; init; }
    [JsonPropertyName("banner")] public MediaImage? Banner { get; init; }
    /// <summary>L'immagine dietro a tutta la pagina del profilo.</summary>
    [JsonPropertyName("background")] public MediaImage? Background { get; init; }
    [JsonPropertyName("theme")] public ProfileTheme? Theme { get; init; }
    [JsonPropertyName("card")] public ProfileCard? Card { get; init; }
    [JsonPropertyName("name_effect")] public NameEffect NameEffect { get; init; } = NameEffect.None;
    [JsonPropertyName("avatar_ring")] public AvatarRing? AvatarRing { get; init; }
    [JsonPropertyName("status")] public ProfileStatus? Status { get; init; }
    [JsonPropertyName("showcase")] public ValueList<ShowcaseEntry> Showcase { get; init => field = value ?? []; } = [];
    /// <summary>La canzone del profilo: la prima di <see cref="Anthems"/>.</summary>
    [JsonPropertyName("anthem"), JsonConverter(typeof(TolerantTrackConverter))] public Track? Anthem { get; init; }
    /// <summary>Le canzoni del profilo, fino a 3, in ordine. Un server più vecchio manda solo <c>anthem</c>: diventa un elenco di uno.</summary>
    [JsonPropertyName("anthems"), JsonConverter(typeof(TolerantTrackListConverter))]
    public ValueList<Track> Anthems { get => anthems ?? (Anthem is { } one ? [one] : []); init => anthems = value; }
    [JsonPropertyName("links")] public ValueList<ProfileLink> Links { get; init => field = value ?? []; } = [];
    /// <summary>Nell'ordine del catalogo, poi dal più recente.</summary>
    [JsonPropertyName("badges")] public ValueList<Badge> Badges { get; init => field = value ?? []; } = [];
    [JsonPropertyName("featured_badges")] public ValueList<FeaturedBadge> FeaturedBadges { get; init => field = value ?? []; } = [];
    [JsonPropertyName("created_at")] public required ServerTime CreatedAt { get; init; }
    /// <summary>La nota veloce sopra la foto (24 ore); nulla se non c'è, se è scaduta o per chi non è amico.</summary>
    [JsonPropertyName("note")] public ProfileNote? Note { get; init; }

    string? displayName;
    ValueList<Track>? anthems;

    void IJsonOnDeserialized.OnDeserialized()
    {
        displayName ??= Handle;
        anthems ??= Anthem is { } one ? [one] : [];
    }

    /// <summary>Lo stesso utente com'è dentro agli elenchi.</summary>
    [JsonIgnore] public CompactUser Compact => new(Id, Handle, DisplayName, Avatar, Accent);

    /// <summary>Solo la parte comune del profilo, anche da un <see cref="PrivateUser"/> o un <see cref="PublicUser"/>.</summary>
    [JsonIgnore] public UserProfile Profile => new UserProfile(this);
}

/// <summary>Il profilo come lo vede solo chi lo ha: <c>GET /v1/me</c>, verifica, accesso.</summary>
public sealed record PrivateUser : UserProfile
{
    [JsonPropertyName("views")] public int Views { get; init; }
    [JsonPropertyName("discord")] public DiscordAccount? Discord { get; init; }
    /// <summary>Nulla per un account nato da Discord senza un'email verificata.</summary>
    [JsonPropertyName("email")] public string? Email { get; init; }
    [JsonPropertyName("email_verified")] public bool EmailVerified { get; init; }
    [JsonPropertyName("has_password")] public bool HasPassword { get; init; }
    /// <summary>Vero se all'account è collegato un account Google (si entra anche con Google).</summary>
    [JsonPropertyName("google")] public bool GoogleConnected { get; init; }
    /// <summary>Vero per un account nato da Discord che non ha ancora scelto il suo handle: la prima scelta non conta fra i cambi.</summary>
    [JsonPropertyName("needs_handle_review")] public bool NeedsHandleReview { get; init; }
    [JsonPropertyName("language")] public AccountLanguage Language { get; init; } = AccountLanguage.English;
    [JsonPropertyName("privacy")] public required PrivacySettings Privacy { get; init; }
}

/// <summary>Il profilo come lo può vedere un altro: <c>GET /v1/users/:handle</c>.</summary>
public sealed record PublicUser : UserProfile
{
    /// <summary>Nullo quando chi ha il profilo nasconde le visite.</summary>
    [JsonPropertyName("views")] public int? Views { get; init; }
    /// <summary>Nullo se Discord non è collegato o se non vuole mostrarlo.</summary>
    [JsonPropertyName("discord")] public DiscordAccount? Discord { get; init; }
    [JsonPropertyName("relation")] public Relation Relation { get; init; } = Relation.None;
    /// <summary>L'id della richiesta di amicizia aperta, per <see cref="Relation.RequestSent"/> e <see cref="Relation.RequestReceived"/>.</summary>
    [JsonPropertyName("request_id")] public string? RequestId { get; init; }
    /// <summary>Cosa sta ascoltando, solo per un amico che condivide (nulla anche per un server di prima).</summary>
    [JsonPropertyName("now_playing")] public NowPlaying? NowPlaying { get; init; }
    /// <summary>La stanza che ospita adesso, solo per un amico che condivide.</summary>
    [JsonPropertyName("jam")] public JamHint? Jam { get; init; }
    /// <summary>Vero se chi guarda può seguire adesso la sessione di questa persona (un server di prima non lo manda: falso).</summary>
    [JsonPropertyName("can_listen_along")] public bool CanListenAlong { get; init; }
}

/// <summary>I numeri che accompagnano il proprio profilo.</summary>
public sealed record MeCounts
{
    [JsonPropertyName("friends")] public int Friends { get; init; }
    [JsonPropertyName("friend_requests")] public int FriendRequests { get; init; }
    [JsonPropertyName("playlists")] public int Playlists { get; init; }
    [JsonPropertyName("unread_notifications")] public int UnreadNotifications { get; init; }
    /// <summary>Quanto pesano tutte le immagini dell'account e quanto possono pesare.</summary>
    [JsonPropertyName("media_bytes")] public long MediaBytes { get; init; }
    [JsonPropertyName("media_allowance_bytes")] public long MediaAllowanceBytes { get; init; }
    [JsonPropertyName("views_today")] public int ViewsToday { get; init; }
}

/// <summary><c>GET /v1/me</c> e la risposta di <c>PATCH /v1/me</c>.</summary>
public sealed record Me
{
    [JsonPropertyName("user")] public required PrivateUser User { get; init; }
    [JsonPropertyName("counts")] public required MeCounts Counts { get; init; }
    /// <summary>Quanti cambi di handle restano nella finestra di 14 giorni.</summary>
    [JsonPropertyName("handle_changes_left")] public required int HandleChangesLeft { get; init; }
    [JsonPropertyName("perks")] public Perks Perks { get; init => field = value ?? new(); } = new();
}

/// <summary>
/// I bonus dell'account, in due regole (dal 30 novembre 2026): <c>member</c>, la personalizzazione del profilo (membership,
/// founder o founder_friend, cioè GOAT, dall'11 dicembre 2026); <c>rooms</c>, le stanze pubbliche (titolo, riga, «Rooms for
/// you»): qualsiasi sostegno, cioè supporter (una donazione qualsiasi), member, founder, founder_friend o contributor. Un server di prima manda solo <c>member</c>: allora vale quello.
/// </summary>
public sealed record Perks
{
    [JsonPropertyName("member")] public bool Member { get; init; }
    [JsonPropertyName("rooms")] public bool? RoomsSent { get; init; }
    [JsonIgnore] public bool Rooms => RoomsSent ?? Member;
}

// Account

/// <summary>La risposta alla registrazione: l'account aspetta il codice arrivato per email.</summary>
public sealed record PendingSignup
{
    [JsonPropertyName("pending")] public bool Pending { get; init; } = true;
    [JsonPropertyName("email")] public required string Email { get; init; }
    /// <summary>Solo su un server di sviluppo (<c>DEV_RETURN_CODES</c>): il codice, senza passare dalla posta.</summary>
    [JsonPropertyName("dev_code")] public string? DevCode { get; init; }
}

sealed record DevCode
{
    [JsonPropertyName("dev_code")] public string? Code { get; init; }
}

/// <summary>Una sessione appena aperta.</summary>
sealed record OpenedSession
{
    [JsonPropertyName("session_token")] public required string SessionToken { get; init; }
    [JsonPropertyName("user")] public required PrivateUser User { get; init; }
}

/// <summary>Una sessione dell'account (un dispositivo entrato).</summary>
public sealed record DeviceSession
{
    [JsonPropertyName("id")] public required string Id { get; init; }
    [JsonPropertyName("device")] public string? Device { get; init; }
    [JsonPropertyName("created_at")] public required ServerTime CreatedAt { get; init; }
    [JsonPropertyName("last_used_at")] public required ServerTime LastUsedAt { get; init; }
    /// <summary>Vero per la sessione con cui è stata fatta la richiesta.</summary>
    [JsonPropertyName("current")] public required bool Current { get; init; }
}

sealed record DeviceSessionList
{
    [JsonPropertyName("sessions")] public required ValueList<DeviceSession> Sessions { get; init; }
}

/// <summary>Perché un handle non si può avere.</summary>
[JsonConverter(typeof(OpenValueConverter<HandleProblem>))]
public readonly record struct HandleProblem(string RawValue) : IOpenValue<HandleProblem>
{
    public static HandleProblem Create(string rawValue) => new(rawValue);
    public static readonly HandleProblem Invalid = new("invalid");
    public static readonly HandleProblem Reserved = new("reserved");
    public static readonly HandleProblem Taken = new("taken");
    public override string ToString() => RawValue;
}

public sealed record HandleAvailability(
    [property: JsonPropertyName("available")] bool Available,
    [property: JsonPropertyName("reason")] HandleProblem? Reason = null);

/// <summary>Le regole degli handle, uguali a quelle del server: per dire subito «non va» senza una richiesta.</summary>
public static class HandleRules
{
    public const int MinLength = 1;
    public const int MaxLength = 24;

    /// <summary>Come lo scrive il server: senza spazi ai bordi, senza <c>@</c> davanti, minuscolo.</summary>
    public static string Normalize(string raw)
    {
        var text = raw.Trim();
        if (text.StartsWith('@')) text = text[1..];
        return text.ToLowerInvariant();
    }

    /// <summary>Da 1 a 24 caratteri fra a-z, 0-9, <c>_</c> e punto; niente punto all'inizio, alla fine o due di fila.</summary>
    public static bool IsWellFormed(string handle)
    {
        var count = handle.EnumerateRunes().Count();
        if (count < MinLength || count > MaxLength) return false;
        if (!handle.All(c => c is >= 'a' and <= 'z' or >= '0' and <= '9' or '_' or '.')) return false;
        return !handle.StartsWith('.') && !handle.EndsWith('.') && !handle.Contains("..", StringComparison.Ordinal);
    }
}
