// Traduzione di Packages/PlayerAudio/Sources/PlayerAudio/OutputDevices.swift: l'elenco delle uscite e i loro cambi.
// Su Windows con MMDevice (gli identificativi degli endpoint sono stabili fra un avvio e l'altro); altrove l'elenco è vuoto.
#if WINDOWS
using System.Runtime.Versioning;
using NAudio.CoreAudioApi;
#endif

namespace PlayerAudio;

/// <summary>Chi sa quali uscite audio ci sono e avvisa quando cambiano (anche quella di sistema).</summary>
public interface IOutputDeviceProvider : IDisposable
{
    /// <summary>Tutte le uscite attive.</summary>
    IReadOnlyList<OutputDevice> Devices();
    /// <summary>L'identificativo dell'uscita di sistema in questo momento.</summary>
    string? DefaultDeviceUid();
    /// <summary>Cambiato l'elenco o l'uscita di sistema. Può arrivare da un thread qualunque.</summary>
    event Action? Changed;
}

/// <summary>L'elenco delle uscite audio chiesto al sistema.</summary>
public static class OutputDeviceCatalog
{
    /// <summary>Il fornitore giusto per questa piattaforma.</summary>
    public static IOutputDeviceProvider CreateProvider()
    {
#if WINDOWS
        if (OperatingSystem.IsWindows()) return new MMDeviceOutputDevices();
#endif
        return new NoOutputDevices();
    }

    public static IReadOnlyList<OutputDevice> Devices()
    {
        using var provider = CreateProvider();
        return provider.Devices();
    }

    public static string? DefaultDeviceUid()
    {
        using var provider = CreateProvider();
        return provider.DefaultDeviceUid();
    }
}

/// <summary>Nessuna uscita: le prove e la build dal Mac.</summary>
public sealed class NoOutputDevices : IOutputDeviceProvider
{
    public IReadOnlyList<OutputDevice> Devices() => [];
    public string? DefaultDeviceUid() => null;
#pragma warning disable CS0067 // qui non cambia mai niente
    public event Action? Changed;
#pragma warning restore CS0067
    public void Dispose() { }
}

/// <summary>
/// Gira un segnale su un altro thread e torna subito. Chi avvisa (Windows, dentro <c>IMMNotificationClient</c>) non
/// deve aspettare niente: chi riceve (il motore) prende il suo lucchetto, rilegge le uscite e può rifare l'uscita
/// WASAPI, tutte cose che Microsoft vieta dentro quegli avvisi. I segnali arrivati mentre un giro è in corso ne fanno
/// uno solo in più, dopo.
/// </summary>
internal sealed class SignalRelay(Action fire)
{
    // 0: fermo; 1: un giro in coda o in corso; 2: in corso, e intanto ne è arrivato un altro.
    private int state;

    /// <summary>Chiede un giro di <c>fire</c> sul pool dei thread; non aspetta e non lancia.</summary>
    public void Post()
    {
        while (true)
        {
            var now = Volatile.Read(ref state);
            if (now == 2) return;
            if (Interlocked.CompareExchange(ref state, now + 1, now) != now) continue;
            if (now == 0) ThreadPool.UnsafeQueueUserWorkItem(_ => Run(), null);
            return;
        }
    }

    private void Run()
    {
        while (true)
        {
            try { fire(); }
            catch (Exception) { }
            // Nessun segnale nuovo: si torna fermi. Se no un altro giro, che vede lo stato più recente.
            if (Interlocked.CompareExchange(ref state, 0, 1) == 1) return;
            Volatile.Write(ref state, 1);
        }
    }
}

#if WINDOWS
/// <summary>Le uscite di Windows (endpoint di riproduzione attivi) e i loro cambi.</summary>
[SupportedOSPlatform("windows")]
public sealed class MMDeviceOutputDevices : IOutputDeviceProvider
{
    private readonly MMDeviceEnumerator enumerator = new();
    private readonly MMDeviceNotificationClient notifications;
    private readonly SignalRelay relay;

    public event Action? Changed;

    public MMDeviceOutputDevices()
    {
        // Gli avvisi arrivano sul thread audio di Windows: lì si posta solo il segnale e si torna, il lavoro (lucchetto
        // del motore, elenco delle uscite, uscita rifatta) gira su un altro thread.
        relay = new SignalRelay(() => Changed?.Invoke());
        notifications = enumerator.CreateNotificationClient(useSynchronizationContext: false);
        notifications.DeviceAdded += (_, _) => relay.Post();
        notifications.DeviceRemoved += (_, _) => relay.Post();
        notifications.DeviceStateChanged += (_, _) => relay.Post();
        notifications.DefaultDeviceChanged += (_, _) => relay.Post();
    }

    public IReadOnlyList<OutputDevice> Devices()
    {
        var current = DefaultDeviceUid();
        var list = new List<OutputDevice>();
        try
        {
            foreach (var device in enumerator.EnumerateAudioEndPoints(DataFlow.Render, DeviceState.Active))
            {
                using (device)
                {
                    var name = string.IsNullOrEmpty(device.FriendlyName) ? device.ID : device.FriendlyName;
                    list.Add(new OutputDevice(device.ID, name, device.ID == current));
                }
            }
        }
        catch (Exception)
        {
            // Senza servizio audio l'elenco resta vuoto: il motore va avanti con l'uscita di sistema.
        }
        return list;
    }

    public string? DefaultDeviceUid()
    {
        try
        {
            if (!enumerator.TryGetDefaultAudioEndpoint(DataFlow.Render, Role.Multimedia, out var device)) return null;
            using (device) return device.ID;
        }
        catch (Exception)
        {
            return null;
        }
    }

    /// <summary>La frequenza di mescolanza di un'uscita (quella di sistema se <c>null</c>), se il sistema la dice.</summary>
    public static int? MixRate(string? uid)
    {
        try
        {
            using var enumerator = new MMDeviceEnumerator();
            MMDevice? device = null;
            if (uid is null) enumerator.TryGetDefaultAudioEndpoint(DataFlow.Render, Role.Multimedia, out device);
            else device = enumerator.GetDevice(uid);
            if (device is null) return null;
            using (device)
            {
                var client = device.CreateAudioClient();
                try { return client.MixFormat.SampleRate; }
                finally { client.Dispose(); }
            }
        }
        catch (Exception)
        {
            return null;
        }
    }

    public void Dispose()
    {
        notifications.Dispose();
        enumerator.Dispose();
    }
}
#endif
