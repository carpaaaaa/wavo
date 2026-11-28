using System.Runtime.InteropServices.WindowsRuntime;
using System.Runtime.Versioning;
using Windows.Media;
using Windows.Storage.Streams;

namespace PlayerWindows;

/// <summary>I comandi che arrivano dai controlli multimediali di Windows (tasti della tastiera, cuffie, pannello del volume).</summary>
public enum MediaCommand { Play, Pause, PlayPause, Next, Previous, Stop }

/// <summary>Quello che i controlli multimediali mostrano del brano.</summary>
public sealed record NowPlaying
{
    public required string Title { get; init; }
    public string Artist { get; init; } = "";
    public string? Album { get; init; }
    /// <summary>La copertina da un indirizzo (Windows la scarica da sé).</summary>
    public Uri? ArtworkUrl { get; init; }
    /// <summary>La copertina già in memoria (PNG o JPEG); vince su <see cref="ArtworkUrl"/>.</summary>
    public byte[]? ArtworkBytes { get; init; }
    /// <summary>Durata in secondi; zero se non si sa.</summary>
    public double Duration { get; init; }
}

/// <summary>
/// La voce dell'app nei controlli multimediali di Windows (SystemMediaTransportControls), legata alla finestra
/// principale. È il <c>MPNowPlayingInfoCenter</c> del Mac. La voce che WebView2 metterebbe da sé si spegne con
/// il flag di <c>PlayerWeb.WebEnvironment.MediaKeysArgument</c>, così ne resta una sola.
///
/// Gli eventi arrivano da un filo di Windows qualunque: l'app li porta sul suo filo dell'interfaccia.
/// </summary>
[SupportedOSPlatform("windows10.0.10240.0")]
public sealed class MediaControls : IDisposable
{
    readonly SystemMediaTransportControls _controls;
    bool _disposed;

    /// <summary>Un comando dalla tastiera o dal pannello di Windows.</summary>
    public event Action<MediaCommand>? CommandReceived;
    /// <summary>Chi ascolta ha spostato la posizione dal pannello di Windows: la nuova posizione in secondi.</summary>
    public event Action<double>? SeekRequested;

    /// <summary>La voce della finestra <paramref name="hwnd"/> (la finestra principale dell'app).</summary>
    public MediaControls(IntPtr hwnd)
    {
        _controls = SystemMediaTransportControlsInterop.GetForWindow(hwnd);
        _controls.IsEnabled = true;
        _controls.IsPlayEnabled = true;
        _controls.IsPauseEnabled = true;
        _controls.IsStopEnabled = true;
        _controls.IsNextEnabled = false;
        _controls.IsPreviousEnabled = false;
        _controls.PlaybackStatus = MediaPlaybackStatus.Closed;
        _controls.ButtonPressed += OnButton;
        _controls.PlaybackPositionChangeRequested += OnSeek;
    }

    void OnButton(SystemMediaTransportControls sender, SystemMediaTransportControlsButtonPressedEventArgs args)
    {
        MediaCommand? command = args.Button switch
        {
            SystemMediaTransportControlsButton.Play => MediaCommand.Play,
            SystemMediaTransportControlsButton.Pause => MediaCommand.Pause,
            SystemMediaTransportControlsButton.Next => MediaCommand.Next,
            SystemMediaTransportControlsButton.Previous => MediaCommand.Previous,
            SystemMediaTransportControlsButton.Stop => MediaCommand.Stop,
            _ => null,
        };
        if (command is { } c) CommandReceived?.Invoke(c);
    }

    void OnSeek(SystemMediaTransportControls sender, PlaybackPositionChangeRequestedEventArgs args) =>
        SeekRequested?.Invoke(args.RequestedPlaybackPosition.TotalSeconds);

    /// <summary>Il brano che suona; <c>null</c> per togliere la voce (niente in coda).</summary>
    public async Task SetNowPlayingAsync(NowPlaying? item)
    {
        if (_disposed) return;
        var updater = _controls.DisplayUpdater;
        if (item is null)
        {
            updater.ClearAll();
            updater.Update();
            _controls.PlaybackStatus = MediaPlaybackStatus.Closed;
            return;
        }
        updater.Type = MediaPlaybackType.Music;
        updater.MusicProperties.Title = item.Title;
        updater.MusicProperties.Artist = item.Artist;
        updater.MusicProperties.AlbumTitle = item.Album ?? "";
        if (item.ArtworkBytes is { Length: > 0 } bytes)
        {
            var stream = new InMemoryRandomAccessStream();
            await stream.WriteAsync(bytes.AsBuffer());
            stream.Seek(0);
            updater.Thumbnail = RandomAccessStreamReference.CreateFromStream(stream);
        }
        else if (item.ArtworkUrl is { Scheme: "https", IsUnc: false } url)
        {
            // Windows scarica da sé: solo https, come vuole RemoteAddress dell'app (un file:// aprirebbe una cartella di rete)
            updater.Thumbnail = RandomAccessStreamReference.CreateFromUri(url);
        }
        else
        {
            updater.Thumbnail = null;
        }
        updater.Update();
        SetTimeline(0, item.Duration);
    }

    /// <summary>Se suona o è in pausa (cambia l'icona e il tasto nei controlli di Windows).</summary>
    public void SetPlaying(bool playing)
    {
        if (_disposed) return;
        _controls.PlaybackStatus = playing ? MediaPlaybackStatus.Playing : MediaPlaybackStatus.Paused;
    }

    /// <summary>Quali tasti si possono premere adesso.</summary>
    public void SetAvailable(bool canPrevious, bool canNext)
    {
        if (_disposed) return;
        _controls.IsPreviousEnabled = canPrevious;
        _controls.IsNextEnabled = canNext;
    }

    /// <summary>A che punto è (secondi): basta a un cambio di brano, a un salto, a una pausa; Windows non ha bisogno di ticchettii.</summary>
    public void SetTimeline(double position, double duration)
    {
        if (_disposed) return;
        var end = TimeSpan.FromSeconds(Math.Max(0, double.IsFinite(duration) ? duration : 0));
        var at = TimeSpan.FromSeconds(Math.Clamp(double.IsFinite(position) ? position : 0, 0, end.TotalSeconds));
        _controls.UpdateTimelineProperties(new SystemMediaTransportControlsTimelineProperties
        {
            StartTime = TimeSpan.Zero, EndTime = end, MinSeekTime = TimeSpan.Zero, MaxSeekTime = end, Position = at,
        });
    }

    public void Dispose()
    {
        if (_disposed) return;
        _disposed = true;
        _controls.ButtonPressed -= OnButton;
        _controls.PlaybackPositionChangeRequested -= OnSeek;
        _controls.DisplayUpdater.ClearAll();
        _controls.DisplayUpdater.Update();
        _controls.IsEnabled = false;
    }
}
