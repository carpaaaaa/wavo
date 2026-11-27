// Il socket finto di Support.swift: la prova ci spinge dentro i messaggi del server e legge quelli che il client manda.
using static PlayerCloud.Tests.TestSupport;

namespace PlayerCloud.Tests;

sealed class FakeSocket : ISocketConnection
{
    readonly Lock gate = new();
    readonly Queue<(string? Text, Exception? Error)> inbox = new();
    TaskCompletionSource<string>? waiter;
    readonly List<string> outbox = [];
    SocketClose? closing;
    Exception? sendError;

    /// <summary>Un messaggio dal server.</summary>
    public void Push(string text) => Deliver(text, null);

    /// <summary>Il server chiude, o la rete cade.</summary>
    public void Drop(Exception? error = null) => Deliver(null, error ?? new SocketClose(1006));

    public void FailSends(Exception error)
    {
        lock (gate) sendError = error;
    }

    void Deliver(string? text, Exception? error)
    {
        TaskCompletionSource<string>? waiting;
        lock (gate)
        {
            waiting = waiter;
            waiter = null;
            if (waiting is null) inbox.Enqueue((text, error));
        }
        if (waiting is null) return;
        if (error is not null) waiting.TrySetException(error);
        else waiting.TrySetResult(text!);
    }

    /// <summary>I messaggi mandati dal client, letti come JSON.</summary>
    public List<JsonValue> Sent
    {
        get
        {
            lock (gate) return outbox.Select(text => { try { return Parse(text); } catch { return null; } }).OfType<JsonValue>().ToList();
        }
    }

    /// <summary>Quelli che non sono ping.</summary>
    public List<JsonValue> Commands => Sent.Where(message => message["t"]?.StringValue != "ping").ToList();

    public List<int> Pings => Sent.Where(message => message["t"]?.StringValue == "ping").Select(message => message["c"]?.IntValue).OfType<int>().ToList();

    public SocketClose? ClosedWith
    {
        get { lock (gate) return closing; }
    }

    public Task SendAsync(string text, CancellationToken cancellationToken = default)
    {
        lock (gate)
        {
            if (sendError is not null) return Task.FromException(sendError);
            if (closing is not null) return Task.FromException(closing);
            outbox.Add(text);
        }
        return Task.CompletedTask;
    }

    public Task<string> ReceiveAsync(CancellationToken cancellationToken = default)
    {
        lock (gate)
        {
            if (inbox.Count > 0)
            {
                var (text, error) = inbox.Dequeue();
                return error is not null ? Task.FromException<string>(error) : Task.FromResult(text!);
            }
            if (closing is not null) return Task.FromException<string>(closing);
            waiter = new TaskCompletionSource<string>(TaskCreationOptions.RunContinuationsAsynchronously);
            return waiter.Task;
        }
    }

    public Task CloseAsync(int code, string? reason)
    {
        TaskCompletionSource<string>? waiting;
        SocketClose close;
        lock (gate)
        {
            close = closing = new SocketClose(code, reason);
            waiting = waiter;
            waiter = null;
        }
        waiting?.TrySetException(close);
        return Task.CompletedTask;
    }
}

/// <summary>Chi apre i socket finti: tiene quelli aperti e gli indirizzi chiesti; si può dirgli di rifiutare i prossimi.</summary>
sealed class FakeSocketTransport : ISocketTransport
{
    readonly Lock gate = new();
    readonly List<FakeSocket> opened = [];
    readonly List<Uri> asked = [];
    readonly Queue<Exception> refusals = new();

    /// <summary>I prossimi tentativi falliscono con questi errori, uno a testa.</summary>
    public void RefuseNext(params Exception[] errors)
    {
        lock (gate) foreach (var error in errors) refusals.Enqueue(error);
    }

    public List<FakeSocket> Sockets
    {
        get { lock (gate) return [.. opened]; }
    }

    public List<Uri> Urls
    {
        get { lock (gate) return [.. asked]; }
    }

    public Task<ISocketConnection> ConnectAsync(Uri url, string userAgent, CancellationToken cancellationToken = default)
    {
        lock (gate)
        {
            asked.Add(url);
            if (refusals.Count > 0) return Task.FromException<ISocketConnection>(refusals.Dequeue());
            var socket = new FakeSocket();
            opened.Add(socket);
            return Task.FromResult<ISocketConnection>(socket);
        }
    }
}

static class RoomMessages
{
    /// <summary>Uno stato di stanza scritto come lo scrive il server.</summary>
    public static string StateMessage(int rev, long serverTime, string host = AdaId, (string Id, int? DurationMs)[]? queue = null,
                                      (string Item, int PositionMs, long At, bool Playing)? current = null)
    {
        var items = string.Join(",", (queue ?? []).Select(item =>
        {
            var duration = item.DurationMs is int ms ? $",\"duration_ms\":{ms}" : "";
            return $$"""{"id":"{{item.Id}}","track":{"key":"isrc:{{item.Id}}","title":"Brano {{item.Id}}"{{duration}}},"added_by":"{{AdaId}}","added_at":{{serverTime}}}""";
        }));
        var now = current is { } c
            ? $$"""{"item_id":"{{c.Item}}","position_ms":{{c.PositionMs}},"at":{{c.At}},"playing":{{(c.Playing ? "true" : "false")}}}"""
            : "null";
        return $$"""{"t":"state","rev":{{rev}},"server_time":{{serverTime}},"host_id":"{{host}}","settings":{"guests_can_add":true,"guests_can_control":false},"people":[{"user_id":"{{AdaId}}","handle":"ada","display_name":"Ada","avatar":null,"accent":null,"joined_at":{{serverTime - 10}}}],"queue":[{{items}}],"current":{{now}}}""";
    }
}
