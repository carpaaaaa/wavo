using System.Runtime.Versioning;
using System.Text.Json;
using Microsoft.Web.WebView2.Core;

namespace PlayerWeb;

/// <summary>
/// Le risposte della pagina ai corpi con <c>await</c>: <c>ExecuteScriptAsync</c> non aspetta le promesse, quindi lo
/// script risponde con un messaggio <c>{ type: '__reply', call, value | error }</c> e qui lo si aspetta.
/// Va usato dal filo della vista.
/// </summary>
[SupportedOSPlatform("windows")]
internal sealed class WebReplies
{
    readonly Dictionary<long, (TaskCompletionSource<string?> Reply, string? Host)> _pending = new();
    long _next;

    /// <summary>
    /// Fa girare il corpo e aspetta la risposta: il valore tornato, in JSON; <c>null</c> se la pagina ha lanciato un
    /// errore, è cambiata nel frattempo o non ha risposto in tempo.
    /// </summary>
    public async Task<string?> RunAsync(CoreWebView2 view, string body, IReadOnlyList<KeyValuePair<string, object?>>? arguments,
                                        TimeSpan timeout, CancellationToken cancellationToken = default)
    {
        // la risposta vale solo se arriva dalla pagina a cui si è chiesto (lo stesso sito, in https)
        if (WebSite.HttpsHost(view.Source) is not { } host) return null;
        var (call, reply) = Register(host);
        try
        {
            // anche il lancio ha un limite: dato mentre la pagina si ricarica può non tornare mai
            try { await view.ExecuteScriptAsync(WebScripts.CallWithReply(body, call, arguments)).WaitAsync(timeout, cancellationToken); }
            catch (TimeoutException) { return null; }
            using var limit = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
            limit.CancelAfter(timeout);
            using (limit.Token.Register(() => reply.TrySetResult(null)))
                return await reply.Task;
        }
        catch (Exception e) when (e is InvalidOperationException or System.Runtime.InteropServices.COMException or ArgumentException)
        {
            return null;
        }
        finally { _pending.Remove(call); }
    }

    /// <summary>Una chiamata in attesa, che accetta risposte solo da <paramref name="host"/> (null: da nessuno).</summary>
    internal (long Call, TaskCompletionSource<string?> Reply) Register(string? host)
    {
        var call = ++_next;
        var reply = new TaskCompletionSource<string?>(TaskCreationOptions.RunContinuationsAsynchronously);
        _pending[call] = (reply, host);
        return (call, reply);
    }

    /// <summary>
    /// Se il messaggio è una risposta la consegna e dice vero; se no lo lascia a chi lo aspetta. Una risposta che arriva
    /// da un'altra pagina (<paramref name="sourceHost"/> diverso da quello della chiamata) si butta: la si tiene per sé.
    /// </summary>
    public bool Handle(JsonElement message, string? sourceHost)
    {
        if (!message.TryGetProperty("type", out var type) || type.ValueKind != JsonValueKind.String || type.GetString() != "__reply") return false;
        if (message.TryGetProperty("call", out var c) && c.TryGetInt64(out var call) && _pending.TryGetValue(call, out var pending) &&
            pending.Host is not null && pending.Host == sourceHost)
            pending.Reply.TrySetResult(message.TryGetProperty("value", out var value) ? value.GetRawText() : null);
        return true;
    }

    /// <summary>La pagina è cambiata o la vista se ne va: chi aspettava riceve <c>null</c>.</summary>
    public void FailAll()
    {
        foreach (var pending in _pending.Values) pending.Reply.TrySetResult(null);
        _pending.Clear();
    }
}
