// Traduzione di CorniceDiscord in apps/mac/Sources/App/Stato/PresenzaDiscord.swift: le stesse cornici, lo stesso JSON.
using System.Buffers.Binary;
using System.Globalization;
using System.Text;
using System.Text.Encodings.Web;
using System.Text.Json;

namespace PlayerWindows.Discord;

/// <summary>
/// Le cornici del canale locale di Discord: codice e lunghezza a 32 bit dal byte meno pesante, poi un corpo JSON.
/// Funzioni pure, che si provano da sole senza Discord. Su Windows il canale è una named pipe, su Mac e Linux un socket:
/// le cornici sono le stesse.
/// </summary>
public static class DiscordFrames
{
    public const uint Handshake = 0, Frame = 1, Close = 2, Ping = 3, Pong = 4;

    /// <summary>I nomi delle named pipe che Discord apre su Windows, nel suo ordine: <c>\\.\pipe\discord-ipc-0</c>…9.</summary>
    public static IReadOnlyList<string> PipeNames { get; } = Enumerable.Range(0, 10).Select(i => $"discord-ipc-{i}").ToList();

    /// <summary>Dove può stare il socket su Mac e Linux: le cartelle che Discord guarda, nel suo ordine, poi <c>/tmp</c>.</summary>
    public static List<string> SocketPaths(IReadOnlyDictionary<string, string> environment)
    {
        var folders = new List<string>();
        foreach (var key in new[] { "XDG_RUNTIME_DIR", "TMPDIR", "TMP", "TEMP" })
        {
            if (!environment.TryGetValue(key, out var value) || string.IsNullOrEmpty(value)) continue;
            var clean = value.Length > 1 && value.EndsWith('/') ? value[..^1] : value;
            if (!folders.Contains(clean)) folders.Add(clean);
        }
        if (!folders.Contains("/tmp")) folders.Add("/tmp");
        return folders.SelectMany(f => Enumerable.Range(0, 10).Select(i => $"{f}/discord-ipc-{i}")).ToList();
    }

    /// <summary>Una cornice intera: intestazione di otto byte e corpo, tutto in un pezzo.</summary>
    public static byte[] Encode(uint opcode, ReadOnlySpan<byte> body)
    {
        var frame = new byte[8 + body.Length];
        BinaryPrimitives.WriteUInt32LittleEndian(frame, opcode);
        BinaryPrimitives.WriteUInt32LittleEndian(frame.AsSpan(4), (uint)body.Length);
        body.CopyTo(frame.AsSpan(8));
        return frame;
    }

    /// <summary>Il primo messaggio: la versione del protocollo e l'applicazione che si presenta.</summary>
    public static byte[] HandshakeBody(string clientId) => Write(new SortedDictionary<string, object?>(StringComparer.Ordinal)
    {
        ["v"] = 1, ["client_id"] = clientId,
    });

    /// <summary>
    /// Quello che si vede su Discord: tipo «ascolta», titolo, artista, copertina con il nome dell'album, inizio e fine in
    /// millisecondi dal 1970. I testi stanno fra 2 e 128 caratteri.
    /// </summary>
    public static SortedDictionary<string, object?> Activity(string title, string artist, string? album, Uri? artwork,
                                                             DateTimeOffset start, double duration)
    {
        var begin = (long)Math.Round((start - DateTimeOffset.UnixEpoch).TotalMilliseconds);
        var times = Sorted();
        times["start"] = begin;
        if (duration > 0) times["end"] = begin + (long)Math.Round(duration * 1000);
        var activity = Sorted();
        activity["type"] = 2;
        activity["details"] = Measured(title);
        activity["timestamps"] = times;
        if (artist.Length > 0) activity["state"] = Measured(artist);
        var images = Sorted();
        // un'immagine esterna si passa con il suo indirizzo
        if (artwork is { Scheme: "https" }) images["large_image"] = artwork.OriginalString;
        if (!string.IsNullOrEmpty(album) && images.ContainsKey("large_image")) images["large_text"] = Measured(album);
        if (images.Count > 0) activity["assets"] = images;
        return activity;
    }

    /// <summary>Il comando che imposta l'attività. Senza attività la toglie.</summary>
    public static byte[] CommandBody(int pid, SortedDictionary<string, object?>? activity, string nonce)
    {
        var arguments = Sorted();
        arguments["pid"] = pid;
        if (activity is not null) arguments["activity"] = activity;
        var command = Sorted();
        command["cmd"] = "SET_ACTIVITY";
        command["args"] = arguments;
        command["nonce"] = nonce;
        return Write(command);
    }

    /// <summary>Fra 2 e 128 caratteri (lettere come le vede una persona): più corto si allunga con uno spazio, più lungo si taglia.</summary>
    public static string Measured(string text)
    {
        var info = new StringInfo(text);
        var cut = info.LengthInTextElements > 128 ? info.SubstringByTextElements(0, 128) : text;
        var length = new StringInfo(cut).LengthInTextElements;
        return length < 2 ? cut + new string(' ', 2 - length) : cut;
    }

    static SortedDictionary<string, object?> Sorted() => new(StringComparer.Ordinal);

    /// <summary>JSON con le chiavi in ordine e senza barre protette, come <c>[.sortedKeys, .withoutEscapingSlashes]</c> in Swift.</summary>
    internal static byte[] Write(SortedDictionary<string, object?> value)
    {
        using var stream = new MemoryStream();
        using (var writer = new Utf8JsonWriter(stream, new JsonWriterOptions { Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping }))
            WriteValue(writer, value);
        return stream.ToArray();
    }

    static void WriteValue(Utf8JsonWriter writer, object? value)
    {
        switch (value)
        {
            case null: writer.WriteNullValue(); break;
            case string s: writer.WriteStringValue(s); break;
            case int i: writer.WriteNumberValue(i); break;
            case long l: writer.WriteNumberValue(l); break;
            case double d: writer.WriteNumberValue(d); break;
            case bool b: writer.WriteBooleanValue(b); break;
            case SortedDictionary<string, object?> map:
                writer.WriteStartObject();
                foreach (var (key, item) in map)
                {
                    writer.WritePropertyName(key);
                    WriteValue(writer, item);
                }
                writer.WriteEndObject();
                break;
            default: throw new ArgumentException($"unsupported JSON value {value.GetType()}");
        }
    }
}

/// <summary>Quello che arriva dal canale, a pezzi: si staccano le cornici intere una alla volta.</summary>
public sealed class DiscordFrameBuffer
{
    byte[] _data = new byte[4096];
    int _count;

    public int Count => _count;

    public void Append(ReadOnlySpan<byte> bytes)
    {
        if (_count + bytes.Length > _data.Length) Array.Resize(ref _data, Math.Max(_data.Length * 2, _count + bytes.Length));
        bytes.CopyTo(_data.AsSpan(_count));
        _count += bytes.Length;
    }

    /// <summary>La prima cornice intera; falso se manca ancora qualcosa.</summary>
    public bool TryTake(out uint opcode, out byte[] body)
    {
        opcode = 0; body = [];
        if (_count < 8) return false;
        var span = _data.AsSpan(0, _count);
        opcode = BinaryPrimitives.ReadUInt32LittleEndian(span);
        var length = BinaryPrimitives.ReadUInt32LittleEndian(span[4..]);
        if (length > int.MaxValue - 8 || _count < 8 + (int)length) return false;
        body = span.Slice(8, (int)length).ToArray();
        var rest = _count - 8 - (int)length;
        span.Slice(8 + (int)length, rest).CopyTo(_data);
        _count = rest;
        return true;
    }

    public void Clear() => _count = 0;
}
