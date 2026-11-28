#if WINDOWS
// L'uscita vera su Windows: WASAPI in modo condiviso, una sola per motore. Senza un'uscita scelta segue quella di
// sistema da sola (instradamento automatico di Windows 10 1607 e poi): cuffie attaccate o staccate, l'audio passa lì
// senza codice nostro. Con un'uscita scelta la si apre per nome e, se sparisce, il motore torna a quella di sistema.
using System.Runtime.Versioning;
using NAudio.CoreAudioApi;
using NAudio.Wave;

namespace PlayerAudio;

[SupportedOSPlatform("windows")]
public sealed class WasapiAudioOutput : IAudioOutput
{
    private readonly object gate = new();
    private readonly int latencyMilliseconds;
    private IWaveProvider? source;
    private WasapiPlayer? player;
    private Task? building;
    private bool wantsPlay;
    private bool disposed;
    private int version;

    public int SampleRate { get; }
    public bool IsRealTime => true;
    public bool WaitsForSources => false;
    public string? DeviceUid { get; private set; }
    public event EventHandler<Exception?>? Stopped;

    /// <param name="deviceUid">L'uscita da aprire; <c>null</c> per quella di sistema.</param>
    /// <param name="latencyMilliseconds">La misura del buffer del dispositivo.</param>
    public WasapiAudioOutput(string? deviceUid = null, int latencyMilliseconds = 100)
    {
        DeviceUid = deviceUid;
        this.latencyMilliseconds = latencyMilliseconds;
        // Si rende alla frequenza dell'uscita di partenza: niente ricampionamento doppio. Se poi l'uscita cambia, il
        // modo condiviso di Windows converte da solo.
        SampleRate = MMDeviceOutputDevices.MixRate(deviceUid) ?? 48_000;
    }

    public double Latency
    {
        get
        {
            lock (gate) return (player?.LatencyMilliseconds ?? latencyMilliseconds) / 1000.0;
        }
    }

    public void Init(ISampleProvider provider)
    {
        lock (gate) source = provider.ToWaveProvider();
    }

    // Play e Pause del lettore si chiamano fuori dal lucchetto: possono svegliare il thread audio, che tira dal mixer.
    public void Play()
    {
        WasapiPlayer? current;
        lock (gate)
        {
            wantsPlay = true;
            current = player;
            if (current is null) building ??= Build(version);
        }
        current?.Play();
    }

    public void Pause()
    {
        WasapiPlayer? current;
        lock (gate)
        {
            wantsPlay = false;
            current = player;
        }
        current?.Pause();
    }

    public void SelectDevice(string? uid)
    {
        WasapiPlayer? old;
        lock (gate)
        {
            if (uid == DeviceUid && (player is not null || building is not null)) return;
            DeviceUid = uid;
            version++;
            old = player;
            player = null;
            building = wantsPlay ? Build(version) : null;
        }
        if (old is not null)
        {
            old.PlaybackStopped -= OnStopped;
            old.Dispose();
        }
    }

    private async Task Build(int mine)
    {
        WasapiPlayer? made = null;
        try
        {
            var builder = new WasapiPlayerBuilder().WithSharedMode().WithEventSync().WithLatency(latencyMilliseconds);
            string? uid;
            IWaveProvider? provider;
            lock (gate)
            {
                uid = DeviceUid;
                provider = source;
            }
            if (provider is null) return;
            if (uid is null)
            {
                made = await builder.WithDefaultDeviceStreamRouting().BuildAsync().ConfigureAwait(false);
            }
            else
            {
                using var enumerator = new MMDeviceEnumerator();
                made = builder.WithDevice(enumerator.GetDevice(uid)).Build();
            }
            made.Init(provider);
            made.PlaybackStopped += OnStopped;
            var play = false;
            lock (gate)
            {
                if (disposed || mine != version)
                {
                    made.PlaybackStopped -= OnStopped;
                    made.Dispose();
                    return;
                }
                player = made;
                building = null;
                play = wantsPlay;
            }
            if (play) made.Play();
        }
        catch (Exception e)
        {
            // Init o Play falliti: il lettore fatto non resta aperto (se era già quello in uso, si toglie).
            if (made is not null)
            {
                lock (gate) if (ReferenceEquals(player, made)) player = null;
                made.PlaybackStopped -= OnStopped;
                DisposeLater(made);
            }
            lock (gate) if (mine == version) building = null;
            Stopped?.Invoke(this, e);
        }
    }

    private void OnStopped(object? sender, StoppedEventArgs e)
    {
        if (e.Exception is null) return;
        WasapiPlayer stopped;
        lock (gate)
        {
            if (sender is not WasapiPlayer current || !ReferenceEquals(current, player)) return;
            stopped = current;
            player = null;
        }
        stopped.PlaybackStopped -= OnStopped;
        // L'avviso può arrivare dal thread del lettore stesso: lo si chiude da un altro, per non aspettare sé stessi.
        DisposeLater(stopped);
        Stopped?.Invoke(this, e.Exception);
    }

    private static void DisposeLater(WasapiPlayer done) => _ = Task.Run(() =>
    {
        try { done.Dispose(); }
        catch (Exception) { }
    });

    public void Dispose()
    {
        WasapiPlayer? old;
        lock (gate)
        {
            disposed = true;
            old = player;
            player = null;
        }
        if (old is not null)
        {
            old.PlaybackStopped -= OnStopped;
            old.Dispose();
        }
    }
}
#endif
