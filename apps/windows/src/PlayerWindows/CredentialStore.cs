// Traduzione di apps/mac/Sources/App/Stato/Portachiavi.swift: lo stesso segreto, nella Gestione credenziali di Windows.
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using System.Text;

namespace PlayerWindows;

/// <summary>
/// Un segreto (il token della sessione) nella Gestione credenziali di Windows: una credenziale generica con le stesse
/// chiavi del portachiavi del Mac. Il servizio è l'identificativo dell'app (l'app passa <c>Marchio.Identificativo</c>),
/// il conto è <c>sessione</c> di serie. Il nome della credenziale è <c>servizio/conto</c>; il segreto è il testo in UTF-8.
/// Resta su questo computer, per questo utente, anche dopo un riavvio. Ha la forma di <c>SessionStore</c>
/// (<see cref="Load"/>, <see cref="Save"/>, <see cref="Clear"/>): l'app la adatta con un involucro.
/// </summary>
[SupportedOSPlatform("windows")]
public sealed partial class CredentialStore
{
    const uint CRED_TYPE_GENERIC = 1;
    const uint CRED_PERSIST_LOCAL_MACHINE = 2;
    const int ERROR_NOT_FOUND = 1168;
    /// <summary>Il segreto più grande che Windows accetta in una credenziale generica.</summary>
    public const int MaxSecretBytes = 5 * 512;

    public string Service { get; }
    public string Account { get; }
    /// <summary>Il nome che si vede nella Gestione credenziali di Windows (il nome dell'app e «session»); lo dà l'app.</summary>
    public string? Label { get; }

    public CredentialStore(string service, string account = "sessione", string? label = null)
    {
        if (string.IsNullOrEmpty(service)) throw new ArgumentException("The service is required.", nameof(service));
        Service = service; Account = account; Label = label;
    }

    /// <summary>Il nome della credenziale in Windows.</summary>
    public string TargetName => $"{Service}/{Account}";

    /// <summary>Il segreto; <c>null</c> se non c'è o è vuoto.</summary>
    public string? Load()
    {
        if (!CredReadW(TargetName, CRED_TYPE_GENERIC, 0, out var pointer))
        {
            var error = Marshal.GetLastPInvokeError();
            if (error == ERROR_NOT_FOUND) return null;
            throw new Win32Exception(error);
        }
        try
        {
            unsafe
            {
                var credential = (CREDENTIALW*)pointer;
                if (credential->CredentialBlobSize == 0 || credential->CredentialBlob == IntPtr.Zero) return null;
                var text = Encoding.UTF8.GetString((byte*)credential->CredentialBlob, (int)credential->CredentialBlobSize);
                return text.Length == 0 ? null : text;
            }
        }
        finally { CredFree(pointer); }
    }

    /// <summary>Scrive il segreto (sostituisce quello di prima).</summary>
    public unsafe void Save(string secret)
    {
        var bytes = Encoding.UTF8.GetBytes(secret);
        if (bytes.Length > MaxSecretBytes) throw new ArgumentException($"The secret is larger than {MaxSecretBytes} bytes.", nameof(secret));
        fixed (char* target = TargetName)
        fixed (char* user = Account)
        fixed (char* comment = Label)
        fixed (byte* blob = bytes)
        {
            var credential = new CREDENTIALW
            {
                Type = CRED_TYPE_GENERIC,
                TargetName = (IntPtr)target,
                Comment = (IntPtr)comment,
                CredentialBlobSize = (uint)bytes.Length,
                CredentialBlob = (IntPtr)blob,
                Persist = CRED_PERSIST_LOCAL_MACHINE,
                UserName = (IntPtr)user,
            };
            if (!CredWriteW(&credential, 0)) throw new Win32Exception(Marshal.GetLastPInvokeError());
        }
    }

    /// <summary>Toglie il segreto; se non c'era va bene lo stesso.</summary>
    public void Clear()
    {
        if (CredDeleteW(TargetName, CRED_TYPE_GENERIC, 0)) return;
        var error = Marshal.GetLastPInvokeError();
        if (error != ERROR_NOT_FOUND) throw new Win32Exception(error);
    }

    [StructLayout(LayoutKind.Sequential)]
    struct CREDENTIALW
    {
        public uint Flags;
        public uint Type;
        public IntPtr TargetName;
        public IntPtr Comment;
        public long LastWritten;
        public uint CredentialBlobSize;
        public IntPtr CredentialBlob;
        public uint Persist;
        public uint AttributeCount;
        public IntPtr Attributes;
        public IntPtr TargetAlias;
        public IntPtr UserName;
    }

    [LibraryImport("advapi32.dll", EntryPoint = "CredReadW", SetLastError = true, StringMarshalling = StringMarshalling.Utf16)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool CredReadW(string target, uint type, uint flags, out IntPtr credential);

    [LibraryImport("advapi32.dll", EntryPoint = "CredWriteW", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static unsafe partial bool CredWriteW(CREDENTIALW* credential, uint flags);

    [LibraryImport("advapi32.dll", EntryPoint = "CredDeleteW", SetLastError = true, StringMarshalling = StringMarshalling.Utf16)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool CredDeleteW(string target, uint type, uint flags);

    [LibraryImport("advapi32.dll", EntryPoint = "CredFree")]
    private static partial void CredFree(IntPtr buffer);
}
