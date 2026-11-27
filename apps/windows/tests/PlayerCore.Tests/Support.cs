// Traduzione di Packages/PlayerCore/Tests/PlayerCoreTests/Support.swift: gli aiuti comuni a tutte le prove.
using System.Globalization;
using System.Net;
using System.Text;
using System.Text.Json;
using PlayerModels;

namespace PlayerCore.Tests;

static class Support
{
    /// <summary>Chi siamo nelle prove: un nome qualunque, per vedere che arriva nelle intestazioni.</summary>
    public static readonly ClientIdentity TestIdentity = new("ProvaLettore", "1.0", new Uri("https://example.org/lettore"));

    /// <summary>Una risposta vera salvata (accorciata) in <c>Fixtures</c>, letta dal pacchetto Swift.</summary>
    public static byte[] Fixture(string name)
    {
        var path = Path.Combine(AppContext.BaseDirectory, "Fixtures", name);
        if (!File.Exists(path)) throw new FileNotFoundException("Missing fixture", name);
        return File.ReadAllBytes(path);
    }

    /// <summary>Una cartella vuota solo per questa prova.</summary>
    public static string TemporaryDirectory()
    {
        var path = Path.Combine(Path.GetTempPath(), "PlayerCoreTests-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(path);
        return path;
    }
}

/// <summary>Una richiesta arrivata alla rete finta, fotografata prima che la si butti.</summary>
sealed record RecordedRequest(Uri Url, string Method, IReadOnlyDictionary<string, string> Headers)
{
    public string? Header(string name) =>
        Headers.FirstOrDefault(h => string.Equals(h.Key, name, StringComparison.OrdinalIgnoreCase)).Value;
}

/// <summary>
/// Una rete finta: a ogni pezzo di indirizzo le sue risposte, in ordine (l'ultima si ripete). Vince il pezzo più lungo
/// che l'indirizzo contiene. Tiene il conto di quello che le viene chiesto. È un <see cref="HttpMessageHandler"/>: il
/// modulo la vede attraverso un <see cref="HttpClient"/> vero (<see cref="Client"/>), come in produzione.
/// </summary>
sealed class MockHTTP : HttpMessageHandler
{
    sealed record Reply(int Status, byte[] Body, IReadOnlyDictionary<string, string> Headers, bool Fails, double Delay);

    readonly object gate = new();
    readonly List<(string Fragment, List<Reply> Replies)> routes = [];
    readonly List<RecordedRequest> log = [];

    /// <summary>La rete da dare a chi si prova.</summary>
    public IHttpClient Client { get; }

    public MockHTTP() { Client = new SystemHttpClient(new HttpClient(this) { Timeout = Timeout.InfiniteTimeSpan }); }

    public void On(string fragment, int status = 200, string body = "{}", IReadOnlyDictionary<string, string>? headers = null, double delay = 0) =>
        Add(fragment, new Reply(status, Encoding.UTF8.GetBytes(body), headers ?? new Dictionary<string, string>(), false, delay));

    public void On(string fragment, byte[] data, int status = 200, IReadOnlyDictionary<string, string>? headers = null) =>
        Add(fragment, new Reply(status, data, headers ?? new Dictionary<string, string>(), false, 0));

    public void OnFixture(string fragment, string name) => On(fragment, Support.Fixture(name));

    /// <summary>Come se la rete non ci fosse.</summary>
    public void Fail(string fragment) => Add(fragment, new Reply(0, [], new Dictionary<string, string>(), true, 0));

    void Add(string fragment, Reply reply)
    {
        lock (gate)
        {
            var i = routes.FindIndex(r => r.Fragment == fragment);
            if (i >= 0) routes[i].Replies.Add(reply); else routes.Add((fragment, [reply]));
        }
    }

    public IReadOnlyList<RecordedRequest> Requests
    {
        get { lock (gate) return log.ToList(); }
    }

    /// <summary>Quante richieste hanno toccato un indirizzo che contiene <paramref name="fragment"/>.</summary>
    public int Count(string fragment) => Requests.Count(r => r.Url.AbsoluteUri.Contains(fragment, StringComparison.Ordinal));

    Reply Next(RecordedRequest request)
    {
        lock (gate)
        {
            log.Add(request);
            var address = request.Url.AbsoluteUri;
            var matching = Enumerable.Range(0, routes.Count).Where(i => address.Contains(routes[i].Fragment, StringComparison.Ordinal)).ToList();
            if (matching.Count == 0) return new Reply(404, Encoding.UTF8.GetBytes("{}"), new Dictionary<string, string>(), false, 0);
            // a parità di lunghezza vince il primo, come max(by:) nel Swift
            var best = matching.Aggregate((a, b) => routes[b].Fragment.Length > routes[a].Fragment.Length ? b : a);
            var replies = routes[best].Replies;
            if (replies.Count > 1) { var first = replies[0]; replies.RemoveAt(0); return first; }
            return replies[0];
        }
    }

    protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
    {
        var headers = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (var h in request.Headers.NonValidated) headers[h.Key] = string.Join(", ", h.Value);
        var reply = Next(new RecordedRequest(request.RequestUri!, request.Method.Method, headers));
        if (reply.Delay > 0) await Task.Delay(TimeSpan.FromSeconds(reply.Delay), cancellationToken);
        if (reply.Fails) throw new HttpRequestException("The Internet connection appears to be offline.");
        var response = new HttpResponseMessage((HttpStatusCode)reply.Status)
        {
            Content = new ByteArrayContent(reply.Body),
            RequestMessage = request,
        };
        foreach (var (name, value) in reply.Headers)
            if (!response.Headers.TryAddWithoutValidation(name, value)) response.Content.Headers.TryAddWithoutValidation(name, value);
        return response;
    }
}

/// <summary>Un orologio che va avanti solo quando qualcuno «dorme»: le prove sui limiti e sulle attese non aspettano davvero.</summary>
sealed class FakeClock
{
    readonly object gate = new();
    double time;
    readonly List<double> naps = [];
    readonly bool frozen;

    /// <param name="frozen">Vero per un orologio che resta fermo anche quando qualcuno dorme (si contano solo le attese).</param>
    public FakeClock(double start = 1000, bool frozen = false)
    {
        time = start;
        this.frozen = frozen;
    }

    public double Now
    {
        get { lock (gate) return time; }
    }

    public IReadOnlyList<double> Slept
    {
        get { lock (gate) return naps.ToList(); }
    }

    public void Advance(double seconds)
    {
        lock (gate) time += seconds;
    }

    public Func<double> Reader => () => Now;

    public Func<DateTimeOffset> Date => () => DateTimeOffset.UnixEpoch.AddSeconds(Now);

    void Nap(double seconds)
    {
        lock (gate)
        {
            naps.Add(seconds);
            if (!frozen) time += seconds;
        }
    }

    public Sleeper Sleeper => (seconds, _) => { Nap(seconds); return Task.CompletedTask; };
}

/// <summary>Un contatore da condividere fra lavori che girano insieme.</summary>
sealed class Counter
{
    readonly object gate = new();
    int count;
    readonly List<string> notes = [];

    public int Hit(string note = "")
    {
        lock (gate)
        {
            count++;
            if (note.Length > 0) notes.Add(note);
            return count;
        }
    }

    public int Value
    {
        get { lock (gate) return count; }
    }

    public IReadOnlyList<string> Log
    {
        get { lock (gate) return notes.ToList(); }
    }
}

/// <summary>Un generatore di numeri a caso che dà sempre la stessa serie: le prove sul casuale si ripetono uguali.</summary>
sealed class SeededGenerator(ulong seed) : IRandomNumberGenerator
{
    ulong state = seed;

    public ulong Next()
    {
        unchecked
        {
            state += 0x9E3779B97F4A7C15;
            var z = state;
            z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9;
            z = (z ^ (z >> 27)) * 0x94D049BB133111EB;
            return z ^ (z >> 31);
        }
    }
}

/// <summary>Canzoni inventate per le prove: nessun testo di canzoni vere.</summary>
static class Invented
{
    public static readonly string[] Verses = ["luce bianca sopra i tetti", "la città si spegne piano", "resta ancora un minuto qui",
        "corro dietro alle tue scarpe", "nel silenzio della sera", "dimmi dove vanno i treni"];

    /// <summary>Una canzone di <paramref name="count"/> righe, una ogni 3,2 s da 5 s; il ritornello torna ogni sei righe.</summary>
    public static List<(double Time, string Text)> Song(int count = 36) =>
        Enumerable.Range(0, count).Select(i =>
        {
            var time = 5 + 3.2 * i;
            var text = i % 6 == 0 ? "Luce bianca sopra i tetti" : Verses[i % Verses.Length] + " " + i.ToString(CultureInfo.InvariantCulture);
            return (time, text);
        }).ToList();

    /// <summary>Un rumore fisso, diverso per ogni <paramref name="seed"/>: due sincronizzazioni fatte a mano non coincidono mai al centesimo.</summary>
    public static double Jitter(int i, int seed, double amount)
    {
        var x = Math.Sin(i * 7919 + seed * 104_729) * 43758.5453;
        return (x - Math.Floor(x) - 0.5) * 2 * amount;
    }

    public static string Lrc(IEnumerable<(double Time, string Text)> lines) =>
        string.Join("\n", lines.Select(l =>
        {
            var minutes = (int)l.Time / 60;
            var seconds = l.Time - minutes * 60;
            return string.Create(CultureInfo.InvariantCulture, $"[{minutes:00}:{seconds:00.00}] {l.Text}");
        }));

    public static LrclibRecord Record(int id, IEnumerable<(double Time, string Text)> lines, double duration = 125) =>
        new() { Id = id, TrackName = "Luce bianca", ArtistName = "Le Onde", Duration = duration, SyncedLyrics = Lrc(lines) };

    /// <summary>Una sincronizzazione fatta da qualcun altro: stessi versi, tempi giusti a meno di <paramref name="amount"/>.</summary>
    public static List<(double Time, string Text)> Other(int seed, double amount = 0.2, double shift = 0) =>
        Song().Select((l, i) => (l.Time + Jitter(i, seed, amount) + shift, l.Text)).ToList();

    /// <summary>La versione rotta: alcune righe spostate di 2-3,5 s.</summary>
    public static List<(double Time, string Text)> Broken()
    {
        var s = Song();
        foreach (var (i, d) in new[] { (3, -2.5), (9, 2.0), (15, -2.4), (21, 2.6), (27, -2.2), (33, 3.0) }) s[i] = (s[i].Time + d, s[i].Text);
        return s.OrderBy(l => l.Time).ToList();
    }

    /// <summary>Il file delle parole di una canzone: ogni parola un quarto di secondo dopo quella prima.</summary>
    public static string WordFile(IEnumerable<(double Time, string Text)> lines)
    {
        var sb = new StringBuilder("version: '1.0'\nlines:\n");
        foreach (var (t, text) in lines)
        {
            var ms = (int)(t * 1000);
            sb.Append(CultureInfo.InvariantCulture, $"- text: {text}\n  start_ms: {ms}\n  end_ms: {ms + 1500}\n  words:\n");
            var words = text.Split(' ', StringSplitOptions.RemoveEmptyEntries);
            for (var k = 0; k < words.Length; k++)
                sb.Append(CultureInfo.InvariantCulture, $"  - text: '{words[k]} '\n    start_ms: {ms + k * 250}\n");
        }
        return sb.Append("plain: |\n  x\n").ToString();
    }

    public static string Json(IEnumerable<LrclibRecord> records) => JsonSerializer.Serialize(records.ToList(), PlayerModels.Json.Options);

    public static string Json(LrclibRecord record) => JsonSerializer.Serialize(record, PlayerModels.Json.Options);

    public static Track Track(string title = "Luce bianca", string artist = "Le Onde", string? album = "Tetti", int? seconds = 125,
        string? isrc = null, string? key = null, IReadOnlyDictionary<string, string>? refs = null, Uri? preview = null)
    {
        int? durationMs = seconds is int s ? s * 1000 : null;
        return new Track
        {
            Key = key ?? TrackKey.Best(isrc, null, title, artist, durationMs),
            Title = title,
            Artists = [new ArtistRef(artist)],
            Album = album is null ? null : new AlbumRef(album),
            DurationMs = durationMs,
            Isrc = isrc,
            Refs = refs ?? new Dictionary<string, string>(),
            Preview = preview,
        };
    }
}
