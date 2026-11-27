// Traduzione di Packages/PlayerImport/Sources/PlayerImport/Files/FileImporter.swift.
using System.Text;
using System.Text.Json;

namespace PlayerImport;

/// <summary>Un file da leggere: il nome serve a riconoscerlo e a dare un nome alla playlist.</summary>
public sealed record ImportFile(string Name, byte[] Data)
{
    /// <summary>Un file dal disco, col suo nome senza cartelle.</summary>
    public static ImportFile FromPath(string path) => new(Path.GetFileName(path), File.ReadAllBytes(path));

    public bool Equals(ImportFile? other) => other is not null && Name == other.Name && Data.AsSpan().SequenceEqual(other.Data);

    public override int GetHashCode() => HashCode.Combine(Name, Data.Length);
}

/// <summary>I formati che si riconoscono.</summary>
public enum FileFormat
{
    /// <summary>Il formato di andata e ritorno di questo modulo.</summary>
    Bundle,
    /// <summary><c>YourLibrary.json</c> dell'archivio dei dati dell'account Spotify.</summary>
    SpotifyLibrary,
    /// <summary><c>Playlist1.json</c>, <c>Playlist2.json</c>… dello stesso archivio.</summary>
    SpotifyPlaylists,
    /// <summary>La libreria di Apple Music o iTunes esportata in XML.</summary>
    AppleLibrary,
    /// <summary>I brani della libreria di YouTube Music da Google Takeout.</summary>
    TakeoutSongs,
    /// <summary>Una playlist di Takeout: solo sigle di video, senza titoli.</summary>
    TakeoutPlaylist,
    /// <summary>L'elenco delle playlist di Takeout: nomi senza brani.</summary>
    TakeoutIndex,
    /// <summary>Un file a colonne (CSV e simili).</summary>
    Table,
    M3u,
    /// <summary>Una lista JSON di <c>{title, artist, …}</c>.</summary>
    SimpleJson,
    /// <summary>Testo libero, un brano per riga.</summary>
    Text,
    /// <summary>Un archivio ancora chiuso.</summary>
    Archive,
    Unknown,
}

/// <summary>Legge i file che una persona ha esportato da sé. Non lancia: quello che non si capisce diventa un avviso.</summary>
public static class FileImporter
{
    /// <summary>Le estensioni che vale la pena aprire dentro una cartella.</summary>
    internal static readonly HashSet<string> CandidateExtensions = ["json", "csv", "tsv", "xml", "plist", "m3u", "m3u8", "txt"];

    /// <summary>File dell'archivio Spotify che non parlano della libreria: si saltano senza nemmeno aprirli, sono enormi.</summary>
    internal static readonly string[] IrrelevantPrefixes = ["streaminghistory", "streaming_history", "userdata", "identity", "inferences",
        "searchqueries", "payments", "follow", "marquee", "wrapped", "duo", "family", "read_me", "readme"];

    internal static bool IsIrrelevant(string fileName)
    {
        var stem = ImportText.Stem(fileName).ToLowerInvariant();
        return ImportText.FileExtension(fileName) == "json" && IrrelevantPrefixes.Any(p => stem.StartsWith(p, StringComparison.Ordinal));
    }

    static bool StartsWith(byte[] data, params byte[] prefix) => data.AsSpan().StartsWith(prefix);

    // MARK: Riconoscere

    public static FileFormat Detect(ImportFile file)
    {
        var ext = ImportText.FileExtension(file.Name);
        if (ext == "zip" || StartsWith(file.Data, 0x50, 0x4B, 0x03, 0x04)) return FileFormat.Archive;
        if (IsIrrelevant(file.Name)) return FileFormat.Unknown;
        if (StartsWith(file.Data, "bplist"u8.ToArray())) return FileFormat.AppleLibrary;

        switch (ext)
        {
            case "json": return DetectJson(file.Data);
            case "xml" or "plist": return AppleLibraryReader.LooksLikeLibrary(file.Data) ? FileFormat.AppleLibrary : FileFormat.Unknown;
            case "m3u" or "m3u8": return FileFormat.M3u;
        }

        // dal contenuto: i primi caratteri dicono quasi tutto
        var isUtf16 = StartsWith(file.Data, 0xFF, 0xFE) || StartsWith(file.Data, 0xFE, 0xFF);
        if (!isUtf16)
        {
            var prefixLength = Math.Min(2048, file.Data.Length);
            var head = Encoding.UTF8.GetString(file.Data, 0, prefixLength).Trimmed();
            if (head.StartsWith('{') || head.StartsWith('['))
            {
                var json = DetectJson(file.Data);
                if (json != FileFormat.Unknown) return json;
            }
            if (head.StartsWith("<?xml", StringComparison.Ordinal) || head.StartsWith("<plist", StringComparison.Ordinal)
                || head.StartsWith("<!DOCTYPE plist", StringComparison.Ordinal))
                return AppleLibraryReader.LooksLikeLibrary(file.Data) ? FileFormat.AppleLibrary : FileFormat.Unknown;
            if (head.StartsWith("#EXTM3U", StringComparison.Ordinal) || head.StartsWith("\uFEFF#EXTM3U", StringComparison.Ordinal)) return FileFormat.M3u;
            // byte nulli: non è testo
            if (file.Data.AsSpan(0, prefixLength).Contains((byte)0)) return FileFormat.Unknown;
        }
        var text = DelimitedText.Decode(file.Data);
        if (DetectTable(text) is { } table) return table;
        if (ext is "csv" or "tsv") return FileFormat.Unknown;
        return text.Trimmed().Length == 0 ? FileFormat.Unknown : FileFormat.Text;
    }

    internal static FileFormat DetectJson(byte[] data)
    {
        if (JsonTree.Parse(data) is not { } value || value is JsonNull) return FileFormat.Unknown;
        if (JsonTree.Dict(value) is { } dict)
        {
            if (JsonTree.Text(dict.Get("format")) == ImportBundleCodec.FormatName || JsonTree.Array(dict.Get("collections")) is not null) return FileFormat.Bundle;
            if (JsonTree.Array(dict.Get("playlists")) is not null) return FileFormat.SpotifyPlaylists;
            if (JsonTree.Array(dict.Get("tracks")) is { } tracks)
            {
                var first = JsonTree.Dicts(tracks).FirstOrDefault();
                if (first.Has("title") || first.Has("name")) return FileFormat.SimpleJson;
                return FileFormat.SpotifyLibrary;
            }
            if (JsonTree.Array(dict.Get("albums")) is not null || JsonTree.Array(dict.Get("artists")) is not null) return FileFormat.SpotifyLibrary;
            return FileFormat.Unknown;
        }
        if (JsonTree.Array(value) is { } list)
        {
            var first = JsonTree.Dicts(list).FirstOrDefault();
            return first.Has("title") || first.Has("name") || first.Has("track") ? FileFormat.SimpleJson : FileFormat.Unknown;
        }
        return FileFormat.Unknown;
    }

    /// <summary>Un file a colonne si riconosce dall'intestazione: deve avere nomi che si conoscono.</summary>
    internal static FileFormat? DetectTable(string text)
    {
        // per l'intestazione basta l'inizio del file
        var start = text.Length > 65_536 ? text[..65_536] : text;
        if (DelimitedText.Records(start, limit: 1).FirstOrDefault() is not { Count: > 0 } header) return null;
        var keys = header.Select(ImportText.ColumnKey).ToHashSet();
        if (keys.Contains("playlistid"))
        {
            // il formato vecchio di Takeout ha due blocchi: i dati della playlist, poi i video
            var hasVideoBlock = text.Lines().Any(line =>
                new string(line.SkipWhile(c => c == '"' || char.IsWhiteSpace(c)).ToArray()).ToLowerInvariant().StartsWith("video id", StringComparison.Ordinal));
            return hasVideoBlock ? FileFormat.TakeoutPlaylist : FileFormat.TakeoutIndex;
        }
        if (keys.Contains("songtitle")) return FileFormat.TakeoutSongs;
        var columns = new TableColumns(header);
        if (keys.Contains("videoid") && columns.Title is null) return FileFormat.TakeoutPlaylist;
        if (!columns.LooksLikeTracks) return null;
        // una colonna sola: dev'essere proprio un'intestazione, non la prima riga di una lista scritta a mano
        if (header.Count == 1) return TableColumns.StrictTitleKeys.Contains(keys.FirstOrDefault() ?? "") ? FileFormat.Table : null;
        return FileFormat.Table;
    }

    // MARK: Leggere

    public static ImportBundle Read(ImportFile file) => Read([file]);

    public static ImportBundle Read(IReadOnlyList<ImportFile> files)
    {
        var bundle = new ImportBundle();
        var unknown = new List<string>();
        foreach (var file in files)
        {
            switch (Detect(file))
            {
                case FileFormat.Bundle:
                    try { bundle.Append(ImportBundleCodec.Decode(file.Data)); }
                    catch (JsonException) { bundle.Warnings.Add($"{file.Name}: the backup could not be read."); }
                    break;
                case FileFormat.SpotifyLibrary: bundle.Append(SpotifyExportReader.ReadLibrary(file.Data, file.Name)); break;
                case FileFormat.SpotifyPlaylists: bundle.Append(SpotifyExportReader.ReadPlaylists(file.Data, file.Name)); break;
                case FileFormat.AppleLibrary: bundle.Append(AppleLibraryReader.Read(file.Data, file.Name)); break;
                case FileFormat.TakeoutSongs: bundle.Append(TakeoutReader.ReadSongs(DelimitedText.Decode(file.Data), file.Name)); break;
                case FileFormat.TakeoutPlaylist: bundle.Append(TakeoutReader.ReadPlaylist(DelimitedText.Decode(file.Data), file.Name)); break;
                case FileFormat.TakeoutIndex: break;
                case FileFormat.Table: bundle.Append(TableReader.Read(DelimitedText.Decode(file.Data), file.Name)); break;
                case FileFormat.M3u: bundle.Append(M3UReader.Read(DelimitedText.Decode(file.Data), file.Name)); break;
                case FileFormat.SimpleJson: bundle.Append(SimpleJsonReader.Read(file.Data, file.Name)); break;
                case FileFormat.Text: bundle.Append(TextListReader.Read(DelimitedText.Decode(file.Data), file.Name)); break;
                case FileFormat.Archive: bundle.Warnings.Add($"{file.Name}: this is an archive. Unzip it and choose the folder."); break;
                default: unknown.Add(file.Name); break;
            }
        }
        if (files.Count == 1 && unknown.Count > 0)
            bundle.Warnings.Add($"{unknown[0]}: the format was not recognised.");
        else if (bundle.Collections.Count == 0 && bundle.Warnings.Count == 0)
            bundle.Warnings.Add(files.Count == 0 ? "No files to import." : $"Nothing to import was found in {files.Count} files.");
        return bundle;
    }

    /// <summary>Un file o una cartella (anche annidata).</summary>
    /// <exception cref="FileNotFoundException">Il percorso non esiste.</exception>
    public static ImportBundle ReadPath(string path) => Read(Files([path]));

    public static ImportBundle ReadPaths(IEnumerable<string> paths) => Read(Files(paths));

    /// <summary>Apre i file indicati; delle cartelle prende solo i tipi che si sanno leggere, in ordine di nome.</summary>
    public static List<ImportFile> Files(IEnumerable<string> paths, long maxBytes = 512L * 1024 * 1024)
    {
        var result = new List<ImportFile>();
        foreach (var path in paths)
        {
            if (File.Exists(path)) { result.Add(ImportFile.FromPath(path)); continue; }
            if (!Directory.Exists(path)) throw new FileNotFoundException("The file does not exist.", path);
            var inside = new List<string>();
            Walk(path, inside, maxBytes);
            // l'ordine numerico mette Playlist2 prima di Playlist10
            inside.Sort(NaturalComparer.Instance);
            foreach (var entry in inside)
                result.Add(new ImportFile(Path.GetRelativePath(path, entry), File.ReadAllBytes(entry)));
        }
        return result;
    }

    static bool IsHidden(FileSystemInfo info) => info.Name.StartsWith('.') || info.Attributes.HasFlag(FileAttributes.Hidden);

    static void Walk(string directory, List<string> found, long maxBytes)
    {
        DirectoryInfo dir = new(directory);
        IEnumerable<FileSystemInfo> entries;
        try { entries = dir.EnumerateFileSystemInfos().ToList(); }
        catch (Exception e) when (e is UnauthorizedAccessException or IOException) { return; }
        foreach (var entry in entries)
        {
            if (IsHidden(entry)) continue;
            if (entry is DirectoryInfo sub) { Walk(sub.FullName, found, maxBytes); continue; }
            if (entry is not FileInfo file || file.LinkTarget is not null && !File.Exists(file.FullName)) continue;
            if (!CandidateExtensions.Contains(file.Extension.TrimStart('.').ToLowerInvariant()) || IsIrrelevant(file.Name)) continue;
            if (file.Length > maxBytes) continue;
            found.Add(file.FullName);
        }
    }

    /// <summary>Confronta i percorsi come il Finder: senza maiuscole, e i numeri per il loro valore.</summary>
    sealed class NaturalComparer : IComparer<string>
    {
        public static readonly NaturalComparer Instance = new();

        public int Compare(string? a, string? b)
        {
            if (a is null || b is null) return string.CompareOrdinal(a, b);
            int i = 0, j = 0;
            while (i < a.Length && j < b.Length)
            {
                if (char.IsAsciiDigit(a[i]) && char.IsAsciiDigit(b[j]))
                {
                    var si = i; while (i < a.Length && char.IsAsciiDigit(a[i])) i++;
                    var sj = j; while (j < b.Length && char.IsAsciiDigit(b[j])) j++;
                    var na = a[si..i].TrimStart('0'); var nb = b[sj..j].TrimStart('0');
                    if (na.Length != nb.Length) return na.Length.CompareTo(nb.Length);
                    var cmp = string.CompareOrdinal(na, nb);
                    if (cmp != 0) return cmp;
                    continue;
                }
                var ca = char.ToLowerInvariant(a[i]); var cb = char.ToLowerInvariant(b[j]);
                if (ca != cb) return ca.CompareTo(cb);
                i++; j++;
            }
            return (a.Length - i).CompareTo(b.Length - j);
        }
    }
}
