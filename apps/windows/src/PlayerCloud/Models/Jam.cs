// Traduzione di Packages/PlayerCloud/Sources/PlayerCloud/Models/Jam.swift.
using System.Text.Json.Serialization;
using PlayerModels;

namespace PlayerCloud;

/// <summary>Cosa possono fare gli ospiti di una stanza. Chi la ospita può sempre tutto.</summary>
public sealed record JamSettings(
    // Gli ospiti possono proporre brani (di base sì).
    [property: JsonPropertyName("guests_can_add")] bool GuestsCanAdd = true,
    // Gli ospiti possono comandare la riproduzione (di base no).
    [property: JsonPropertyName("guests_can_control")] bool GuestsCanControl = false,
    // Solo gli amici di chi ospita aggiungono brani; gli altri entrano e ascoltano (di base no).
    [property: JsonPropertyName("only_friends_add")] bool OnlyFriendsAdd = false);

/// <summary>
/// Il titolo, la riga e se una stanza sta fra le pubbliche («Rooms for you»). Sceglierli è di chi ha sostenuto il progetto;
/// toglierli si può sempre. Una stanza pubblica ha sempre un titolo.
/// </summary>
public sealed record JamListing(string? Title = null, string Description = "", bool Public = false)
{
    public const int MaxTitle = 40;
    public const int MaxDescription = 80;

    /// <summary>Vero se non c'è niente da dire: niente titolo, niente riga, non pubblica.</summary>
    public bool IsEmpty => Title is null && Description.Length == 0 && !Public;

    /// <summary>
    /// <paramref name="text"/> tagliato perché il server lo accetti: il server conta i code point (gli scalari Unicode), non i
    /// caratteri che si vedono. Il taglio cade fra un carattere e l'altro, così niente resta a metà.
    /// </summary>
    public static string Clipped(string text, int max)
    {
        var scalari = 0;
        var fine = 0;
        var elementi = System.Globalization.StringInfo.GetTextElementEnumerator(text);
        while (elementi.MoveNext())
        {
            var pezzo = (string)elementi.Current;
            var quanti = pezzo.EnumerateRunes().Count();
            if (scalari + quanti > max) break;
            scalari += quanti;
            fine = elementi.ElementIndex + pezzo.Length;
        }
        return text[..fine];
    }
}

/// <summary><c>POST /v1/jams</c>: la stanza appena aperta.</summary>
public sealed record JamCreated
{
    /// <summary>6 caratteri senza quelli che si confondono; si accetta anche in minuscolo.</summary>
    [JsonPropertyName("code")] public required string Code { get; init; }
    [JsonPropertyName("host")] public required CompactUser Host { get; init; }
    [JsonPropertyName("settings")] public JamSettings Settings { get; init => field = value ?? new(); } = new();
    [JsonPropertyName("title")] public string? Title { get; init; }
    [JsonPropertyName("description")] public string? Description { get; init; }
    [JsonPropertyName("public")] public bool Public { get; init; }

    /// <summary>Titolo, riga e pubblica (un server di prima non li manda: stanza senza titolo).</summary>
    [JsonIgnore] public JamListing Listing => new(string.IsNullOrEmpty(Title) ? null : Title, Description ?? "", Public);
}

/// <summary>Una stanza pubblica nei consigliati (<c>GET /v1/jams</c>): chi la ospita, quante persone ci sono e cosa suona.</summary>
public sealed record PublicRoom
{
    /// <summary>Cosa suona: titolo, primo artista e copertina se c'è.</summary>
    public sealed record NowPlayingInfo
    {
        [JsonPropertyName("title")] public string Title { get; init => field = value ?? ""; } = "";
        [JsonPropertyName("artist")] public string Artist { get; init => field = value ?? ""; } = "";
        [JsonPropertyName("artwork")] public string? Artwork { get; init; }
    }

    /// <summary>Un artista della musica della stanza e quanti dei suoi brani ci sono.</summary>
    public sealed record MusicArtist
    {
        [JsonPropertyName("name")] public string Name { get; init => field = value ?? ""; } = "";
        [JsonPropertyName("tracks")] public int Tracks { get; init; } = 1;
    }

    /// <summary>La musica della stanza, in breve: gli artisti del brano in corso e dei successivi, contati, e gli album.</summary>
    public sealed record MusicInfo
    {
        [JsonPropertyName("artists")] public ValueList<MusicArtist> Artists { get; init => field = value ?? []; } = [];
        [JsonPropertyName("album_ids")] public ValueList<string> AlbumIds { get; init => field = value ?? []; } = [];
    }

    [JsonPropertyName("code")] public required string Code { get; init; }
    [JsonPropertyName("title")] public string Title { get; init => field = value ?? ""; } = "";
    [JsonPropertyName("description")] public string Description { get; init => field = value ?? ""; } = "";
    [JsonPropertyName("host")] public required CompactUser Host { get; init; }
    [JsonPropertyName("listeners")] public int Listeners { get; init; }
    [JsonPropertyName("now_playing")] public NowPlayingInfo? NowPlaying { get; init; }
    [JsonPropertyName("music")] public MusicInfo Music { get; init => field = value ?? new(); } = new();
}

sealed record PublicRoomList
{
    [JsonPropertyName("rooms")] public ValueList<PublicRoom> Rooms { get; init => field = value ?? []; } = [];
}

/// <summary>Una persona presente in una stanza.</summary>
public sealed record JamPerson
{
    [JsonPropertyName("user_id")] public required string UserId { get; init; }
    [JsonPropertyName("handle")] public required string Handle { get; init; }
    [JsonPropertyName("display_name")] public required string DisplayName { get; init; }
    [JsonPropertyName("avatar")] public MediaImage? Avatar { get; init; }
    [JsonPropertyName("accent")] public string? Accent { get; init; }
    [JsonPropertyName("joined_at")] public required ServerTime JoinedAt { get; init; }

    [JsonIgnore] public string Id => UserId;
    [JsonIgnore] public CompactUser Compact => new(UserId, Handle, DisplayName, Avatar, Accent);
}

/// <summary><c>GET /v1/jams/:code</c>: chi ospita, chi c'è e cosa suona. Basta avere il codice.</summary>
public sealed record JamInfo
{
    [JsonPropertyName("code")] public required string Code { get; init; }
    [JsonPropertyName("host")] public CompactUser? Host { get; init; }
    [JsonPropertyName("settings")] public JamSettings Settings { get; init => field = value ?? new(); } = new();
    [JsonPropertyName("people")] public ValueList<JamPerson> People { get; init => field = value ?? []; } = [];
    [JsonPropertyName("track"), JsonConverter(typeof(TolerantTrackConverter))] public Track? Track { get; init; }
    [JsonPropertyName("playing")] public bool Playing { get; init; }
    [JsonPropertyName("title")] public string? Title { get; init; }
    [JsonPropertyName("description")] public string? Description { get; init; }
    [JsonPropertyName("public")] public bool Public { get; init; }

    /// <summary>Titolo, riga e pubblica (un server di prima non li manda: stanza senza titolo).</summary>
    [JsonIgnore] public JamListing Listing => new(string.IsNullOrEmpty(Title) ? null : Title, Description ?? "", Public);
}

/// <summary>Il biglietto monouso che apre il WebSocket di una stanza: vale 30 secondi.</summary>
public sealed record JamTicket
{
    [JsonPropertyName("ticket")] public required string Ticket { get; init; }
    [JsonPropertyName("expires_at")] public required ServerTime ExpiresAt { get; init; }
}

sealed record JamInvited
{
    [JsonPropertyName("invited")] public required ValueList<string> Invited { get; init; }
}

/// <summary>Il tempo di una stanza: la posizione era <see cref="PositionMs"/> all'istante <see cref="At"/> del server.</summary>
public sealed record JamCurrent(
    [property: JsonPropertyName("item_id")] string ItemId,
    // La posizione può arrivare con la virgola (la fine esatta di un brano): qui vale al millisecondo.
    [property: JsonPropertyName("position_ms"), JsonConverter(typeof(RoundedIntConverter))] int PositionMs,
    [property: JsonPropertyName("at")] ServerTime At,
    [property: JsonPropertyName("playing")] bool Playing = false);

/// <summary>Lo stato intero di una stanza: il server lo manda a tutti a ogni cambiamento, con una revisione più alta.</summary>
public sealed record JamState
{
    [JsonPropertyName("rev")] public required int Rev { get; init; }
    [JsonPropertyName("server_time")] public required ServerTime ServerTime { get; init; }
    [JsonPropertyName("host_id")] public required string HostId { get; init; }
    [JsonPropertyName("settings")] public JamSettings Settings { get; init => field = value ?? new(); } = new();
    /// <summary>Da chi è nella stanza da più tempo.</summary>
    [JsonPropertyName("people")] public ValueList<JamPerson> People { get; init => field = value ?? []; } = [];
    [JsonPropertyName("queue")] public ValueList<PlaylistItem> Queue { get; init => field = value ?? []; } = [];
    /// <summary>Nullo finché non è partito niente.</summary>
    [JsonPropertyName("current")] public JamCurrent? Current { get; init; }

    /// <summary>L'elemento della coda che sta suonando (o è fermo), se c'è.</summary>
    [JsonIgnore] public PlaylistItem? CurrentItem => Current is { } current ? Queue.FirstOrDefault(item => item.Id == current.ItemId) : null;

    public bool IsHost(string userId) => HostId == userId;

    /// <summary>Vero se questa persona può comandare la riproduzione.</summary>
    public bool CanControl(string userId) => IsHost(userId) || Settings.GuestsCanControl;

    /// <summary>
    /// Vero se questa persona può aggiungere brani. Con <see cref="JamSettings.OnlyFriendsAdd"/> serve anche essere amici di
    /// chi ospita (<paramref name="friendOfHost"/>: lo sa chi chiama, dalla sua lista di amici; il server ricontrolla).
    /// </summary>
    public bool CanAdd(string userId, bool friendOfHost = true) =>
        IsHost(userId) || (Settings.GuestsCanAdd && (!Settings.OnlyFriendsAdd || friendOfHost));

    /// <summary>Quanti elementi vengono dopo quello in corso; nullo se non c'è niente in corso.</summary>
    [JsonIgnore]
    public int? UpcomingCount
    {
        get
        {
            if (Current is not { } current) return null;
            for (var index = 0; index < Queue.Count; index++)
                if (Queue[index].Id == current.ItemId) return Queue.Count - index - 1;
            return null;
        }
    }

    /// <summary>
    /// Da dove continua la riproduzione automatica, se tocca a <paramref name="userId"/>: l'ultimo elemento della coda, quando
    /// questa persona ospita la stanza, c'è un brano in corso e davanti ne restano meno di <see cref="JamCommand.AutoplayLowWater"/>.
    /// È anche l'<c>after</c> da mandare con <c>queue.autoplay</c>. Nullo se non serve, o se non tocca a lei.
    /// </summary>
    public PlaylistItem? AutoplayAnchor(string userId) =>
        IsHost(userId) && UpcomingCount is int upcoming && upcoming < JamCommand.AutoplayLowWater && Queue.Count > 0 ? Queue[^1] : null;
}
