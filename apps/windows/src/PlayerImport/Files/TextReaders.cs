// Traduzione di Packages/PlayerImport/Sources/PlayerImport/Files/TextListReader.swift, M3UReader.swift e
// SimpleJSONReader.swift.
using System.Text.RegularExpressions;

namespace PlayerImport;

/// <summary>Una lista scritta a mano: un brano per riga, «Artista - Titolo» oppure «Titolo by Artista».</summary>
internal static class TextListReader
{
    static readonly Regex Numbering = new(@"^(\d{1,4}[.)]\s+|[-*\u2022\u00B7]\s+)", RegexOptions.CultureInvariant);

    public static ImportBundle Read(string text, string fileName)
    {
        var lines = new List<string>();
        var links = 0;
        foreach (var rawLine in text.Lines())
        {
            var line = StripNumbering(rawLine);
            // un commento è «# testo»: un titolo può cominciare con «#» attaccato a una parola
            if (line.Length == 0 || line == "#" || line.StartsWith("# ", StringComparison.Ordinal) || line.StartsWith("//", StringComparison.Ordinal)) continue;
            var lower = line.ToLowerInvariant();
            if (lower.StartsWith("http://", StringComparison.Ordinal) || lower.StartsWith("https://", StringComparison.Ordinal)) { links++; continue; }
            lines.Add(line);
        }

        // il formato si decide una volta per tutto il file: «by» è anche una parola dei titoli
        var dashed = lines.Count(l => ImportText.SplitDash(l) is not null);
        var byed = lines.Count(l => ImportText.SplitDash(l) is null && ImportText.SplitBy(l) is not null);
        var useBy = byed > dashed;

        var items = new List<ImportedTrack>();
        var titleOnly = 0;
        foreach (var line in lines)
        {
            if ((ImportText.SplitDash(line) ?? (useBy ? ImportText.SplitBy(line) : null)) is (var artist, var title))
            {
                items.Add(new ImportedTrack(title, artist));
            }
            else
            {
                titleOnly++;
                items.Add(new ImportedTrack(line, ""));
            }
        }

        var bundle = new ImportBundle();
        if (items.Count == 0)
            bundle.Warnings.Add($"{fileName}: no songs were found.");
        else
            bundle.Collections.Add(new ImportedCollection(ImportText.Stem(fileName), CollectionKind.Playlist, ImportOrigin.Text, items: items));
        if (titleOnly > 0 && items.Count > 0)
            bundle.Warnings.Add($"{fileName}: {titleOnly} lines have no artist. They are kept, but will need to be confirmed by hand.");
        if (links > 0) bundle.Warnings.Add($"{fileName}: {links} lines are links and were skipped. Paste a link in the link import instead.");
        return bundle;
    }

    /// <summary>Toglie «1. », «12) », i pallini e i trattini da elenco in testa alla riga.</summary>
    public static string StripNumbering(string line) => Numbering.Replace(line.Trimmed(), "").Trimmed();
}

/// <summary>Playlist M3U e M3U8: quello che conta sono le righe <c>#EXTINF</c>, che portano durata, artista e titolo.</summary>
internal static class M3UReader
{
    static readonly Regex TrackNumber = new(@"^\d{1,3}[\s._-]+(?=\D)", RegexOptions.CultureInvariant);

    public static ImportBundle Read(string text, string fileName)
    {
        var name = ImportText.Stem(fileName);
        var items = new List<ImportedTrack>();
        ImportedTrack? pending = null;
        string? nextAlbum = null, nextArtist = null;
        var streams = 0;

        void Flush()
        {
            if (pending is not null) items.Add(pending);
            pending = null;
        }

        foreach (var rawLine in text.Lines())
        {
            var line = rawLine.Trimmed();
            if (line.Length == 0) continue;
            var upper = line.ToUpperInvariant();
            if (upper.StartsWith("#EXTINF:", StringComparison.Ordinal))
            {
                // due #EXTINF di fila: la lista non ha percorsi, ogni riga è un brano
                Flush();
                pending = Track(line["#EXTINF:".Length..], nextArtist, nextAlbum);
                nextAlbum = null; nextArtist = null;
            }
            else if (upper.StartsWith("#PLAYLIST:", StringComparison.Ordinal))
            {
                if (line["#PLAYLIST:".Length..].Trimmed().NilIfEmpty() is { } title) name = title;
            }
            else if (upper.StartsWith("#EXTALB:", StringComparison.Ordinal))
            {
                nextAlbum = line["#EXTALB:".Length..].Trimmed().NilIfEmpty();
            }
            else if (upper.StartsWith("#EXTART:", StringComparison.Ordinal))
            {
                nextArtist = line["#EXTART:".Length..].Trimmed().NilIfEmpty();
            }
            else if (line.StartsWith('#'))
            {
                continue;
            }
            else if (pending is not null)
            {
                Flush();
            }
            else if (TrackFromPath(line) is { } track)
            {
                // nessuna riga di informazioni: resta il nome del file
                items.Add(track);
            }
            else
            {
                streams++;
            }
        }
        Flush();

        var bundle = new ImportBundle();
        if (items.Count == 0)
            bundle.Warnings.Add($"{fileName}: no songs were found.");
        else
            bundle.Collections.Add(new ImportedCollection(name, CollectionKind.Playlist, ImportOrigin.M3u, items: items));
        if (streams > 0) bundle.Warnings.Add($"{fileName}: {streams} entries with no title (streams or bare links) were skipped.");
        return bundle;
    }

    /// <summary><c>215,Artista - Titolo</c>, anche con attributi fra la durata e la virgola.</summary>
    public static ImportedTrack? Track(string info, string? artist, string? album)
    {
        var inQuotes = false;
        var comma = -1;
        for (var index = 0; index < info.Length; index++)
        {
            if (info[index] == '"') inQuotes = !inQuotes;
            if (info[index] == ',' && !inQuotes) { comma = index; break; }
        }
        if (comma < 0) return null;
        var label = info[(comma + 1)..].Trimmed();
        if (label.Length == 0) return null;
        var first = info[..comma].Split(' ', StringSplitOptions.RemoveEmptyEntries).FirstOrDefault() ?? "";
        var duration = Numbers.ParseDouble(first) is double seconds ? ImportText.PlausibleMs(seconds * 1000) : null;
        if (ImportText.SplitDash(label) is (var labelArtist, var title))
            return new ImportedTrack(title, labelArtist, album: album, durationMs: duration);
        return new ImportedTrack(label, artist ?? "", album: album, durationMs: duration);
    }

    /// <summary>Da un percorso senza altre informazioni: <c>…/03 Artista - Titolo.mp3</c>. Un indirizzo di rete non dice niente.</summary>
    public static ImportedTrack? TrackFromPath(string path)
    {
        var lower = path.ToLowerInvariant();
        if (lower.StartsWith("http://", StringComparison.Ordinal) || lower.StartsWith("https://", StringComparison.Ordinal)
            || lower.StartsWith("rtmp", StringComparison.Ordinal)) return null;
        var decoded = path;
        if (path.StartsWith("file://", StringComparison.Ordinal))
        {
            try { decoded = Uri.UnescapeDataString(path); }
            catch (UriFormatException) { decoded = path; }
        }
        var stem = ImportText.Stem(decoded);
        // il numero di traccia davanti al nome
        stem = TrackNumber.Replace(stem, "").Trimmed();
        if (stem.Length == 0) return null;
        if (ImportText.SplitDash(stem) is (var artist, var title)) return new ImportedTrack(title, artist);
        return new ImportedTrack(stem, "");
    }
}

/// <summary>Una lista JSON semplice: <c>[{title, artist, album?, duration_ms?, isrc?}]</c>, da sola o dentro <c>{name, tracks}</c>.</summary>
internal static class SimpleJsonReader
{
    public static ImportBundle Read(byte[] data, string fileName)
    {
        var value = JsonTree.Parse(data);
        var root = JsonTree.Dict(value);
        var entries = JsonTree.Dicts(root.Has("tracks") ? root.Get("tracks") : value);
        var items = new List<ImportedTrack>();
        var skipped = 0;
        foreach (var entry in entries)
        {
            if ((JsonTree.Text(entry.Get("title")) ?? JsonTree.Text(entry.Get("name")) ?? JsonTree.Text(entry.Get("track"))) is not { } title)
            {
                skipped++;
                continue;
            }
            var names = (JsonTree.Array(entry.Get("artists")) ?? [])
                .Select(a => JsonTree.Text(a) ?? JsonTree.Text(JsonTree.Dict(a).Get("name"))).OfType<string>().ToList();
            var track = names.Count == 0 ? new ImportedTrack(title, JsonTree.Text(entry.Get("artist")) ?? "") : new ImportedTrack(title, artists: names);
            var duration = ImportText.PlausibleMs(JsonTree.Long(entry.Get("duration_ms")) ?? JsonTree.Long(entry.Get("durationMs")));
            if (duration is null && JsonTree.Double(entry.Get("duration")) is double seconds)
                duration = ImportText.PlausibleMs(seconds >= 10_000 ? seconds : seconds * 1000);
            var added = JsonTree.Text(entry.Get("added_at")) ?? JsonTree.Text(entry.Get("addedAt"));
            items.Add(track with
            {
                Album = JsonTree.Text(entry.Get("album")),
                DurationMs = duration,
                Isrc = ImportText.Isrc(JsonTree.Text(entry.Get("isrc"))),
                AddedAt = added is null ? null : ImportDates.Parse(added),
            });
        }

        var bundle = new ImportBundle();
        if (items.Count == 0)
        {
            bundle.Warnings.Add($"{fileName}: no songs were found.");
        }
        else
        {
            var name = JsonTree.Text(root.Get("name")) ?? JsonTree.Text(root.Get("title")) ?? ImportText.Stem(fileName);
            bundle.Collections.Add(new ImportedCollection(name, CollectionKind.Playlist, ImportOrigin.Json, description: JsonTree.Text(root.Get("description")),
                items: items));
        }
        if (skipped > 0) bundle.Warnings.Add($"{fileName}: {skipped} entries without a title were skipped.");
        return bundle;
    }
}
