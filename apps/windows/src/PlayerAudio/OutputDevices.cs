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

#if WINDOWS
/// <summary>Le uscite di Windows (endpoint di riproduzione attivi) e i loro cambi.</summary>
[SupportedOSPlatform("windows")]
public sealed class MMDeviceOutputDevices : IOutputDeviceProvider
{
    private readonly MMDeviceEnumerator enumerator = new();
    private readonly MMDeviceNotificationClient notifications;

    public event Action? Changed;

    public MMDeviceOutputDevices()
    {
        // Gli avvisi arrivano sul thread audio di Windows: si gira solo il segnale, senza lavorarci sopra.
        notifications = enumerator.CreateNotificationClient(useSynchronizationContext: false);
        notifications.DeviceAdded += (_, _) => Changed?.Invoke();
        notifications.DeviceRemoved += (_, _) => Changed?.Invoke();
        notifications.DeviceStateChanged += (_, _) => Changed?.Invoke();
        notifications.DefaultDeviceChanged += (_, _) => Changed?.Invoke();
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
