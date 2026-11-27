using System.IO.Pipes;
using System.Runtime.Versioning;

namespace PlayerWindows.Discord;

/// <summary>
/// Il canale di Discord su Windows: le named pipe <c>\\.\pipe\discord-ipc-0</c>…9, provate in ordine. Ognuna aspetta
/// poco: se Discord non c'è, il giro intero dura meno di un secondo.
/// </summary>
[SupportedOSPlatform("windows")]
public sealed class NamedPipeDiscordConnector : IDiscordConnector
{
    readonly TimeSpan _wait;

    /// <param name="names">I nomi da provare; di serie quelli di Discord (le prove ne passano di loro).</param>
    public NamedPipeDiscordConnector(IReadOnlyList<string>? names = null, TimeSpan? wait = null)
    {
        Candidates = names ?? DiscordFrames.PipeNames;
        _wait = wait ?? TimeSpan.FromMilliseconds(80);
    }

    public IReadOnlyList<string> Candidates { get; }

    public async Task<Stream?> OpenAsync(string candidate, CancellationToken cancellationToken)
    {
        var pipe = new NamedPipeClientStream(".", candidate, PipeDirection.InOut, PipeOptions.Asynchronous);
        try
        {
            await pipe.ConnectAsync(_wait, cancellationToken);
            return pipe;
        }
        catch (Exception e) when (e is TimeoutException or IOException or UnauthorizedAccessException)
        {
            await pipe.DisposeAsync();
            return null;
        }
    }
}
