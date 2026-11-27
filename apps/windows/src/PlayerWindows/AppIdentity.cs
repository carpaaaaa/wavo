using System.Runtime.InteropServices;
using System.Runtime.Versioning;

namespace PlayerWindows;

/// <summary>
/// L'identità del processo per la barra delle applicazioni e i controlli multimediali (AppUserModelID).
///
/// Va impostata all'avvio, prima di creare qualunque finestra. L'app passa il suo identificativo
/// (<c>Marchio.Identificativo</c>). Perché Windows mostri nome e icona dell'app nei controlli multimediali invece di
/// «App sconosciuta», un'app non pacchettizzata ha bisogno anche di un collegamento nel menu Start con lo stesso
/// identificativo: lo crea l'installatore.
/// </summary>
[SupportedOSPlatform("windows")]
public static partial class AppIdentity
{
    /// <summary>Imposta l'AppUserModelID del processo. Lancia se Windows lo rifiuta.</summary>
    public static void SetAppUserModelId(string id)
    {
        if (!IsValid(id)) throw new ArgumentException("An AppUserModelID has at most 128 characters and no spaces.", nameof(id));
        var hr = SetCurrentProcessExplicitAppUserModelID(id);
        if (hr < 0) Marshal.ThrowExceptionForHR(hr);
    }

    /// <summary>Quello impostato adesso; <c>null</c> se non c'è.</summary>
    public static string? AppUserModelId()
    {
        if (GetCurrentProcessExplicitAppUserModelID(out var text) < 0 || text == IntPtr.Zero) return null;
        try { return Marshal.PtrToStringUni(text); }
        finally { Marshal.FreeCoTaskMem(text); }
    }

    /// <summary>Le regole di Windows: al massimo 128 caratteri, niente spazi.</summary>
    public static bool IsValid(string? id) => !string.IsNullOrEmpty(id) && id.Length <= 128 && !id.Any(char.IsWhiteSpace);

    [LibraryImport("shell32.dll", StringMarshalling = StringMarshalling.Utf16)]
    private static partial int SetCurrentProcessExplicitAppUserModelID(string appId);

    [LibraryImport("shell32.dll")]
    private static partial int GetCurrentProcessExplicitAppUserModelID(out IntPtr appId);
}
