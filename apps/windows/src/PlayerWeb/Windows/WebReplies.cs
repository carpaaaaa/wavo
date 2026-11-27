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
    readonly Dictionary<long, TaskCompletionSource<string?>> _pending = new();
    long _next;

    /// <summary>
    /// Fa girare il corpo e aspetta la risposta: il valore tornato, in JSON; <c>null</c> se la pagina ha lanciato un
    /// errore, è cambiata nel frattempo o non ha risposto in tempo.
    /// </summary>
    public async Task<string?> RunAsync(CoreWebView2 view, string body, IReadOnlyList<KeyValuePair<string, object?>>? arguments,
                                        TimeSpan timeout, CancellationToken cancellationToken = default)
    {
        var call = ++_next;
        var reply = new TaskCompletionSource<string?>(TaskCreationOptions.RunContinuationsAsynchronously);
        _pending[call] = reply;
        try
        {
            await view.ExecuteScriptAsync(WebScripts.CallWithReply(body, call, arguments));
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

    /// <summary>Se il messaggio è una risposta la consegna e dice vero; se no lo lascia a chi lo aspetta.</summary>
    public bool Handle(JsonElement message)
    {
        if (!message.TryGetProperty("type", out var type) || type.ValueKind != JsonValueKind.String || type.GetString() != "__reply") return false;
        if (message.TryGetProperty("call", out var c) && c.TryGetInt64(out var call) && _pending.TryGetValue(call, out var reply))
            reply.TrySetResult(message.TryGetProperty("value", out var value) ? value.GetRawText() : null);
        return true;
    }

    /// <summary>La pagina è cambiata o la vista se ne va: chi aspettava riceve <c>null</c>.</summary>
    public void FailAll()
    {
        foreach (var reply in _pending.Values) reply.TrySetResult(null);
        _pending.Clear();
    }
}
