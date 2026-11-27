// Traduzione di Packages/PlayerCloud/Sources/PlayerCloud/Client/SessionStore.swift.
using System.Text;

namespace PlayerCloud;

/// <summary>
/// Dove sta il token della sessione fra un avvio e l'altro. L'app ci mette il deposito sicuro del sistema (su Windows
/// il suo, nello strato della piattaforma); qui ci sono una versione in memoria e una su file.
/// </summary>
public interface ISessionStore
{
    string? Load();
    void Save(string token);
    void Clear();
}

/// <summary>Solo in memoria: sparisce con il processo. Per le prove e per chi non vuole restare dentro.</summary>
public sealed class InMemorySessionStore(string? token = null) : ISessionStore
{
    readonly Lock gate = new();
    string? token = token;

    public string? Load()
    {
        lock (gate) return token;
    }

    public void Save(string token)
    {
        lock (gate) this.token = token;
    }

    public void Clear()
    {
        lock (gate) token = null;
    }
}

/// <summary>
/// Su un file leggibile solo dal proprietario (permessi 0600 dove il sistema li ha), in una cartella scelta da chi lo
/// crea. Su Windows i permessi Unix non ci sono: lì il token va nel deposito della piattaforma, non qui.
/// </summary>
public sealed class FileSessionStore(string directory, string fileName = "session") : ISessionStore
{
    const UnixFileMode OwnerOnly = UnixFileMode.UserRead | UnixFileMode.UserWrite;
    const UnixFileMode OwnerFolder = UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute;

    public string Directory { get; } = directory;
    public string FileName { get; } = fileName;
    public string FilePath => Path.Combine(Directory, FileName);

    public string? Load()
    {
        var path = FilePath;
        if (!File.Exists(path)) return null;
        // Se qualcuno ha allargato i permessi, tornano stretti alla prima lettura.
        if (!OperatingSystem.IsWindows())
        {
            try { File.SetUnixFileMode(path, OwnerOnly); } catch (IOException) { } catch (UnauthorizedAccessException) { }
        }
        var text = Encoding.UTF8.GetString(File.ReadAllBytes(path)).Trim();
        return text.Length == 0 ? null : text;
    }

    public void Save(string token)
    {
        if (!System.IO.Directory.Exists(Directory))
        {
            if (OperatingSystem.IsWindows()) System.IO.Directory.CreateDirectory(Directory);
            else System.IO.Directory.CreateDirectory(Directory, OwnerFolder);
        }
        // Il file nasce già chiuso agli altri e prende il posto di quello vecchio con un cambio di nome: il token non
        // sta mai, nemmeno per un momento, in un file che altri possono leggere, e non resta mai scritto a metà.
        var temporary = Path.Combine(Directory, $".{FileName}.{Guid.NewGuid():N}");
        try
        {
            var options = new FileStreamOptions { Mode = FileMode.CreateNew, Access = FileAccess.Write };
            if (!OperatingSystem.IsWindows()) options.UnixCreateMode = OwnerOnly;
            using (var stream = new FileStream(temporary, options))
                stream.Write(Encoding.UTF8.GetBytes(token));
            File.Move(temporary, FilePath, overwrite: true);
        }
        catch
        {
            try { File.Delete(temporary); } catch (IOException) { }
            throw;
        }
        if (!OperatingSystem.IsWindows()) File.SetUnixFileMode(FilePath, OwnerOnly);
    }

    public void Clear()
    {
        if (File.Exists(FilePath)) File.Delete(FilePath);
    }
}
