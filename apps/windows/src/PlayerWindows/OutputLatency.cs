using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using System.Text.Json;
using PlayerModels;

namespace PlayerWindows;

/// <summary>
/// Il ritardo di ogni uscita audio, scelto a mano e ricordato. Windows non dice il ritardo vero delle cuffie Bluetooth
/// (di solito fra 150 e 300 millisecondi): chi ascolta lo regola una volta per dispositivo, e l'orologio dei testi lo
/// toglie (il testo resta indietro di quanto il suono arriva tardi alle orecchie).
///
/// Le chiavi sono gli identificativi dei dispositivi MMDevice (<see cref="AudioOutputs.Default"/>), che restano uguali
/// fra un avvio e l'altro. Il file è un piccolo JSON: identificativo → millisecondi.
/// </summary>
public sealed class OutputLatencyStore
{
    public const string FileName = "output-latency.json";
    /// <summary>Il ritardo più grande che si può impostare, in millisecondi.</summary>
    public const double MaxMilliseconds = 1000;

    readonly string _file;
    readonly object _lock = new();
    Dictionary<string, double>? _offsets;

    public OutputLatencyStore(string directory) { _file = Path.Combine(directory, FileName); }

    /// <summary>Il ritardo di un'uscita in millisecondi; zero se non è mai stato impostato (o non si sa l'uscita).</summary>
    public double Milliseconds(string? endpointId)
    {
        if (string.IsNullOrEmpty(endpointId)) return 0;
        lock (_lock) return Load().TryGetValue(endpointId, out var ms) ? ms : 0;
    }

    /// <summary>Lo stesso in secondi, come lo vuole l'orologio dei testi: <c>tempo del testo = tempo del brano - ritardo</c>.</summary>
    public double Seconds(string? endpointId) => Milliseconds(endpointId) / 1000;

    /// <summary>Imposta il ritardo di un'uscita (tenuto fra zero e <see cref="MaxMilliseconds"/>); zero lo toglie.</summary>
    public void Set(string endpointId, double milliseconds)
    {
        var ms = double.IsFinite(milliseconds) ? Math.Clamp(Math.Round(milliseconds), 0, MaxMilliseconds) : 0;
        lock (_lock)
        {
            var all = Load();
            if (ms == 0) all.Remove(endpointId); else all[endpointId] = ms;
            Save(all);
        }
    }

    public void Remove(string endpointId) => Set(endpointId, 0);

    /// <summary>Tutti i ritardi impostati.</summary>
    public IReadOnlyDictionary<string, double> All
    {
        get { lock (_lock) return new Dictionary<string, double>(Load()); }
    }

    Dictionary<string, double> Load()
    {
        if (_offsets is not null) return _offsets;
        Dictionary<string, double>? loaded = null;
        try
        {
            // un file rovinato non è un errore: si riparte da vuoto
            if (File.Exists(_file)) loaded = JsonSerializer.Deserialize<Dictionary<string, double>>(File.ReadAllBytes(_file), Json.Options);
        }
        catch (Exception e) when (e is JsonException or IOException or UnauthorizedAccessException) { }
        _offsets = loaded is null ? new(StringComparer.Ordinal) : new Dictionary<string, double>(loaded, StringComparer.Ordinal);
        return _offsets;
    }

    void Save(Dictionary<string, double> all)
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(_file)!);
            var temp = _file + ".tmp";
            File.WriteAllBytes(temp, JsonSerializer.SerializeToUtf8Bytes(new SortedDictionary<string, double>(all, StringComparer.Ordinal), Json.Options));
            File.Move(temp, _file, overwrite: true);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }
}

/// <summary>Un'uscita audio di Windows: l'identificativo MMDevice e il nome che si vede nelle impostazioni.</summary>
public sealed record AudioOutput(string Id, string Name);

/// <summary>Le uscite audio di Windows (MMDevice), quanto basta per sapere qual è quella di adesso.</summary>
[SupportedOSPlatform("windows")]
public static unsafe partial class AudioOutputs
{
    static readonly Guid ClsidEnumerator = new("BCDE0395-E52F-467C-8E3D-C4579291692E");
    static readonly Guid IidEnumerator = new("A95664D2-9614-4F35-A746-DE8DB63617E6");
    // PKEY_Device_FriendlyName
    static readonly Guid FriendlyNameKey = new("A45C254E-DF1C-4EFD-8020-67D146A850E0");
    const int FriendlyNameId = 14;
    const ushort VT_LPWSTR = 31;

    /// <summary>L'uscita predefinita per la musica; <c>null</c> se non ce n'è nessuna.</summary>
    public static AudioOutput? Default()
    {
        if (CoCreateInstance(ClsidEnumerator, IntPtr.Zero, 1 /* CLSCTX_INPROC_SERVER */, IidEnumerator, out var enumerator) < 0) return null;
        IntPtr device = IntPtr.Zero, store = IntPtr.Zero, idText = IntPtr.Zero;
        try
        {
            // IMMDeviceEnumerator::GetDefaultAudioEndpoint(eRender, eMultimedia, &device)
            if (((delegate* unmanaged[Stdcall]<IntPtr, int, int, IntPtr*, int>)Slot(enumerator, 4))(enumerator, 0, 1, &device) < 0) return null;
            // IMMDevice::GetId
            if (((delegate* unmanaged[Stdcall]<IntPtr, IntPtr*, int>)Slot(device, 5))(device, &idText) < 0) return null;
            var id = Marshal.PtrToStringUni(idText) ?? "";
            var name = id;
            // IMMDevice::OpenPropertyStore(STGM_READ), poi IPropertyStore::GetValue(PKEY_Device_FriendlyName)
            if (((delegate* unmanaged[Stdcall]<IntPtr, int, IntPtr*, int>)Slot(device, 4))(device, 0, &store) >= 0)
            {
                var key = new PropertyKey { Format = FriendlyNameKey, Id = FriendlyNameId };
                var value = stackalloc byte[24];
                new Span<byte>(value, 24).Clear();
                if (((delegate* unmanaged[Stdcall]<IntPtr, PropertyKey*, byte*, int>)Slot(store, 5))(store, &key, value) >= 0)
                {
                    if (*(ushort*)value == VT_LPWSTR && *(IntPtr*)(value + 8) is var text && text != IntPtr.Zero)
                        name = Marshal.PtrToStringUni(text) ?? id;
                    PropVariantClear(value);
                }
            }
            return new AudioOutput(id, name);
        }
        finally
        {
            if (idText != IntPtr.Zero) Marshal.FreeCoTaskMem(idText);
            Release(store);
            Release(device);
            Release(enumerator);
        }
    }

    static IntPtr Slot(IntPtr instance, int index) => (*(IntPtr**)instance)[index];

    static void Release(IntPtr instance)
    {
        if (instance != IntPtr.Zero) ((delegate* unmanaged[Stdcall]<IntPtr, uint>)Slot(instance, 2))(instance);
    }

    [StructLayout(LayoutKind.Sequential)]
    struct PropertyKey
    {
        public Guid Format;
        public int Id;
    }

    [LibraryImport("ole32.dll")]
    private static partial int CoCreateInstance(in Guid clsid, IntPtr outer, uint context, in Guid iid, out IntPtr instance);

    [LibraryImport("ole32.dll")]
    private static partial int PropVariantClear(byte* value);
}
