// Traduzione di Packages/PlayerCloud/Sources/PlayerCloud/Jam/JamProtocol.swift.
// Il protocollo delle stanze: messaggi JSON con un campo `t`, uguali a quelli che il server legge e scrive.
using System.Buffers;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using PlayerModels;

namespace PlayerCloud;

/// <summary>Dove salta <see cref="JamCommand.Skip"/>.</summary>
public abstract record JamSkipTarget
{
    public sealed record Next : JamSkipTarget;
    public sealed record Previous : JamSkipTarget;
    /// <summary>Un elemento preciso della coda.</summary>
    public sealed record Item(string Id) : JamSkipTarget;

    internal string Wire => this switch
    {
        Next => "next",
        Previous => "prev",
        Item item => item.Id,
        _ => "next",
    };
}

/// <summary>Un messaggio dal client al server.</summary>
public abstract record JamCommand
{
    /// <summary>Quanti brani accetta un solo <see cref="QueueAdd"/>.</summary>
    public const int MaxTracksPerAdd = 50;
    /// <summary>Quanti consigliati accetta un solo <see cref="QueueAutoplay"/>.</summary>
    public const int MaxAutoplayTracks = 10;
    /// <summary>La stanza accetta i consigliati solo con meno di tanti brani davanti a quello in corso.</summary>
    public const int AutoplayLowWater = 2;

    /// <summary>
    /// I consigliati della riproduzione automatica, dopo <paramref name="After"/> (l'ultimo elemento della coda visto). La
    /// stanza li prende solo da chi la ospita e solo se la coda finisce ancora lì.
    /// </summary>
    public sealed record QueueAutoplay(ValueList<Track> Tracks, string After) : JamCommand;

    /// <summary>Il server risponde <c>pong</c> con lo stesso numero e la sua ora: da qui si stima lo scarto dell'orologio.</summary>
    public sealed record Ping(int Counter) : JamCommand;
    /// <summary>In fondo alla coda, o subito dopo il brano in corso con <paramref name="Next"/>. Non fa mai partire la riproduzione.</summary>
    public sealed record QueueAdd(ValueList<Track> Tracks, bool Next) : JamCommand;
    public sealed record QueueRemove(string Id) : JamCommand;
    /// <summary>Dopo un altro elemento, o in cima se <paramref name="After"/> manca.</summary>
    public sealed record QueueMove(string Id, string? After) : JamCommand;
    /// <summary>Senza posizione riprende da dov'era (o fa partire il primo brano, o ricomincia un brano finito).</summary>
    public sealed record Play(int? PositionMs) : JamCommand;
    public sealed record Pause : JamCommand;
    public sealed record Seek(int PositionMs) : JamCommand;
    /// <summary>Il brano scelto parte da zero, in riproduzione.</summary>
    public sealed record Skip(JamSkipTarget Target) : JamCommand;
    public sealed record Settings(bool? GuestsCanAdd, bool? GuestsCanControl, bool? OnlyFriendsAdd = null) : JamCommand;
    /// <summary>Toglie una persona: non può più rientrare in questa stanza.</summary>
    public sealed record Kick(string UserId) : JamCommand;
    /// <summary>Passa la stanza a un'altra persona presente.</summary>
    public sealed record Host(string UserId) : JamCommand;
    public sealed record React(string Emoji) : JamCommand;
    /// <summary>Chiude la stanza per tutti.</summary>
    public sealed record End : JamCommand;

    /// <summary>Il testo da mandare sul socket.</summary>
    public string Text()
    {
        var buffer = new ArrayBufferWriter<byte>();
        using (var writer = new Utf8JsonWriter(buffer, new JsonWriterOptions { Encoder = Json.Options.Encoder }))
        {
            writer.WriteStartObject();
            switch (this)
            {
                case Ping ping:
                    writer.WriteString("t", "ping");
                    writer.WriteNumber("c", ping.Counter);
                    break;
                case QueueAdd add:
                    writer.WriteString("t", "queue.add");
                    writer.WritePropertyName("tracks");
                    JsonSerializer.Serialize(writer, add.Tracks, Json.Options);
                    if (add.Next) writer.WriteBoolean("next", true);
                    break;
                case QueueAutoplay autoplay:
                    writer.WriteString("t", "queue.autoplay");
                    writer.WritePropertyName("tracks");
                    JsonSerializer.Serialize(writer, autoplay.Tracks, Json.Options);
                    writer.WriteString("after", autoplay.After);
                    break;
                case QueueRemove remove:
                    writer.WriteString("t", "queue.remove");
                    writer.WriteString("id", remove.Id);
                    break;
                case QueueMove move:
                    writer.WriteString("t", "queue.move");
                    writer.WriteString("id", move.Id);
                    if (move.After is not null) writer.WriteString("after", move.After);
                    break;
                case Play play:
                    writer.WriteString("t", "play");
                    if (play.PositionMs is int position) writer.WriteNumber("position_ms", position);
                    break;
                case Pause:
                    writer.WriteString("t", "pause");
                    break;
                case Seek seek:
                    writer.WriteString("t", "seek");
                    writer.WriteNumber("position_ms", seek.PositionMs);
                    break;
                case Skip skip:
                    writer.WriteString("t", "skip");
                    writer.WriteString("to", skip.Target.Wire);
                    break;
                case Settings settings:
                    writer.WriteString("t", "settings");
                    if (settings.GuestsCanAdd is bool add2) writer.WriteBoolean("guests_can_add", add2);
                    if (settings.GuestsCanControl is bool control) writer.WriteBoolean("guests_can_control", control);
                    if (settings.OnlyFriendsAdd is bool friends) writer.WriteBoolean("only_friends_add", friends);
                    break;
                case Kick kick:
                    writer.WriteString("t", "kick");
                    writer.WriteString("user_id", kick.UserId);
                    break;
                case Host host:
                    writer.WriteString("t", "host");
                    writer.WriteString("user_id", host.UserId);
                    break;
                case React react:
                    writer.WriteString("t", "react");
                    writer.WriteString("emoji", react.Emoji);
                    break;
                case End:
                    writer.WriteString("t", "end");
                    break;
            }
            writer.WriteEndObject();
        }
        return Encoding.UTF8.GetString(buffer.WrittenSpan);
    }
}

/// <summary>Perché il server ha rifiutato un messaggio. Un codice nuovo resta com'è scritto.</summary>
[JsonConverter(typeof(OpenValueConverter<JamErrorCode>))]
public readonly record struct JamErrorCode(string RawValue) : IOpenValue<JamErrorCode>
{
    public static JamErrorCode Create(string rawValue) => new(rawValue);
    public static readonly JamErrorCode Forbidden = new("forbidden");
    public static readonly JamErrorCode NotFound = new("not_found");
    public static readonly JamErrorCode BadMessage = new("bad_message");
    public static readonly JamErrorCode UnknownType = new("unknown_type");
    public static readonly JamErrorCode InvalidTracks = new("invalid_tracks");
    public static readonly JamErrorCode InvalidTrack = new("invalid_track");
    public static readonly JamErrorCode SnapshotTooLarge = new("snapshot_too_large");
    public static readonly JamErrorCode QueueFull = new("queue_full");
    public static readonly JamErrorCode EmptyQueue = new("empty_queue");
    public static readonly JamErrorCode NothingPlaying = new("nothing_playing");
    public static readonly JamErrorCode EndOfQueue = new("end_of_queue");
    public static readonly JamErrorCode InvalidPosition = new("invalid_position");
    public static readonly JamErrorCode InvalidSettings = new("invalid_settings");
    public static readonly JamErrorCode InvalidEmoji = new("invalid_emoji");
    /// <summary>Tolto dalla stanza da chi la ospita: subito dopo il socket si chiude (codice 4003).</summary>
    public static readonly JamErrorCode Kicked = new("kicked");
    /// <summary>L'account è stato eliminato: subito dopo il socket si chiude (codice 4004).</summary>
    public static readonly JamErrorCode AccountDeleted = new("account_deleted");
    /// <summary>Un <c>queue.autoplay</c> non entrato perché la coda è cambiata in fondo nel frattempo.</summary>
    public static readonly JamErrorCode AutoplayStale = new("autoplay_stale");
    /// <summary>
    /// Vero per i rifiuti di <c>queue.autoplay</c> (<c>autoplay_not_host</c>, <c>autoplay_stale</c>, <c>autoplay_not_needed</c>,
    /// <c>autoplay_invalid</c>, <c>autoplay_duplicates</c>): non li ha causati una persona, non si mostrano.
    /// </summary>
    public bool IsAutoplay => RawValue.StartsWith("autoplay_", StringComparison.Ordinal);
    public override string ToString() => RawValue;
}

/// <summary>Un messaggio dal server al client.</summary>
public abstract record JamMessage
{
    /// <summary><paramref name="C"/>: il numero del ping a cui risponde (nullo se il server non l'ha riconosciuto). <paramref name="ServerTime"/>: l'ora del server.</summary>
    public sealed record Pong(int? C, ServerTime ServerTime) : JamMessage;
    public sealed record State(JamState Value) : JamMessage;
    /// <summary>Arriva a tutti, anche a chi l'ha mandata.</summary>
    public sealed record Reaction(string UserId, string Emoji) : JamMessage;
    public sealed record Error(JamErrorCode Code) : JamMessage;
    /// <summary>La stanza è finita: subito dopo il socket si chiude (codice 4000).</summary>
    public sealed record Ended : JamMessage;
    /// <summary>Un tipo che questo client non conosce ancora: si ignora.</summary>
    public sealed record Unknown(string Type) : JamMessage;

    /// <summary>Un messaggio arrivato sul socket. Lancia <see cref="JsonException"/> se non è un messaggio.</summary>
    public static JamMessage Parse(string text)
    {
        using var document = JsonDocument.Parse(text);
        var root = document.RootElement;
        if (root.ValueKind != JsonValueKind.Object || !root.TryGetProperty("t", out var t) || t.ValueKind != JsonValueKind.String)
            throw new JsonException("A room message needs a type.");
        switch (t.GetString())
        {
            case "pong":
                int? counter = root.TryGetProperty("c", out var c) && c.ValueKind == JsonValueKind.Number && c.TryGetInt32(out var number) ? number : null;
                if (!root.TryGetProperty("s", out var s)) throw new JsonException("A pong needs the server time.");
                return new Pong(counter, s.Deserialize<ServerTime>(Json.Options));
            case "state":
                return new State(root.Deserialize<JamState>(Json.Options) ?? throw new JsonException("Empty state."));
            case "reaction":
                return new Reaction(Required(root, "user_id"), Required(root, "emoji"));
            case "error":
                return new Error(JamErrorCode.Create(Required(root, "code")));
            case "ended":
                return new Ended();
            default:
                return new Unknown(t.GetString()!);
        }
    }

    static string Required(JsonElement root, string name) =>
        root.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.String ? value.GetString()! : throw new JsonException($"Missing {name}.");
}

/// <summary>I codici con cui il server chiude il socket di una stanza.</summary>
public static class JamCloseCode
{
    /// <summary>La stanza è finita.</summary>
    public const int Ended = 4000;
    /// <summary>Tolto da chi la ospita.</summary>
    public const int Kicked = 4003;
    /// <summary>L'account non c'è più.</summary>
    public const int Removed = 4004;
}
