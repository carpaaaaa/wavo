// Traduzione di Packages/PlayerImport/Tests/PlayerImportTests/TestSupport.swift.
using System.Net;
using System.Text;
using PlayerModels;

namespace PlayerImport.Tests;

/// <summary>I file di prova, copiati accanto alle prove.</summary>
static class Fixture
{
    public static string Path(string path) => System.IO.Path.Combine(AppContext.BaseDirectory, "Fixtures", path);
    public static byte[] Data(string path) => System.IO.File.ReadAllBytes(Path(path));
    public static string Text(string path) => Encoding.UTF8.GetString(Data(path));
    public static ImportFile File(string path) => new(System.IO.Path.GetFileName(path), Data(path));
}

static class Shared
{
    public static readonly ClientIdentity TestIdentity = new("TestPlayer", "0.1", new Uri("https://example.invalid"));

    public static byte[] Utf8(string text) => Encoding.UTF8.GetBytes(text);

    /// <summary>Un modello JSON coi segnaposto <c>@0@</c>, <c>@1@</c>… al posto dei valori (le graffe del JSON restano com'è).</summary>
    public static string Fill(string template, params object[] values)
    {
        var text = template;
        for (var i = 0; i < values.Length; i++)
            text = text.Replace($"@{i}@", Convert.ToString(values[i], System.Globalization.CultureInfo.InvariantCulture));
        return text;
    }

    /// <summary>L'errore portato dall'eccezione che il lavoro deve lanciare.</summary>
    public static async Task<ImportError> ThrowsImport(Func<Task> work) => (await Assert.ThrowsAsync<ImportException>(work)).Error;

    public static ImportError ThrowsImport(Action work) => Assert.Throws<ImportException>(work).Error;

    /// <summary>Un brano di catalogo per le prove.</summary>
    public static Track MakeTrack(string title, string artist, int? ms = null, string? isrc = null, string? album = null, string id = "") => new()
    {
        Key = isrc is null ? TrackKey.Provider("dz", id) : TrackKey.Isrc(isrc),
        Title = title,
        Artists = [new ArtistRef(artist)],
        Album = album is null ? null : new AlbumRef(album),
        DurationMs = ms,
        Isrc = isrc,
        Refs = new Dictionary<string, string> { ["deezer"] = id },
    };
}

/// <summary>
/// Una rete finta: a ogni indirizzo le sue risposte, in ordine; l'ultima resta buona per le richieste dopo. Un indirizzo
/// non previsto risponde 404, così una prova non esce mai davvero in rete.
/// </summary>
sealed class FakeHttp : HttpMessageHandler
{
    public sealed record Reply(int Status = 200, Dictionary<string, string>? Headers = null, byte[]? Body = null, string? FinalUrl = null)
    {
        public static Reply Json(string text, int status = 200, Dictionary<string, string>? headers = null) => new(status, headers, Encoding.UTF8.GetBytes(text));
    }

    /// <summary>Una richiesta com'è partita: metodo, indirizzo, intestazioni e corpo.</summary>
    public sealed record Sent(string Method, string Url, Dictionary<string, string> Headers, byte[] Body)
    {
        public string? Header(string name) => Headers.TryGetValue(name, out var value) ? value : null;
        public string BodyText => Encoding.UTF8.GetString(Body);
    }

    readonly object gate = new();
    readonly Dictionary<string, List<Reply>> queues = [];
    readonly List<Sent> log = [];

    public HttpClient Client => new(this, disposeHandler: false);

    static string Key(string url) => new Uri(url).AbsoluteUri;

    public void On(string url, params Reply[] replies)
    {
        lock (gate)
        {
            if (!queues.TryGetValue(Key(url), out var queue)) queues[Key(url)] = queue = [];
            queue.AddRange(replies);
        }
    }

    public void OnFixture(string url, string fixture) => On(url, new Reply(Body: Fixture.Data(fixture)));

    public List<Sent> Requests { get { lock (gate) return [.. log]; } }
    public List<string> Urls => Requests.Select(r => r.Url).ToList();

    protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
    {
        var headers = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (var (name, values) in request.Headers.NonValidated) headers[name] = values.ToString();
        var body = Array.Empty<byte>();
        if (request.Content is not null)
        {
            foreach (var (name, values) in request.Content.Headers.NonValidated) headers[name] = values.ToString();
            body = await request.Content.ReadAsByteArrayAsync(cancellationToken);
        }
        var url = request.RequestUri!;
        Reply? reply;
        lock (gate)
        {
            log.Add(new Sent(request.Method.Method, url.OriginalString, headers, body));
            reply = null;
            if (queues.TryGetValue(url.AbsoluteUri, out var queue) && queue.Count > 0)
            {
                reply = queue[0];
                if (queue.Count > 1) queue.RemoveAt(0);
            }
        }
        var response = new HttpResponseMessage((HttpStatusCode)(reply?.Status ?? 404))
        {
            Content = new ByteArrayContent(reply?.Body ?? []),
            RequestMessage = reply?.FinalUrl is { } final ? new HttpRequestMessage(request.Method, final) : request,
        };
        foreach (var (name, value) in reply?.Headers ?? [])
            if (!response.Headers.TryAddWithoutValidation(name, value)) response.Content.Headers.TryAddWithoutValidation(name, value);
        return response;
    }
}

/// <summary>Un orologio che non aspetta: dormire fa solo avanzare il tempo, e si ricorda quanto.</summary>
sealed class TestClock
{
    readonly object gate = new();
    double time = 1000;
    readonly List<double> naps = [];

    public List<double> Sleeps { get { lock (gate) return [.. naps]; } }
    public double Now { get { lock (gate) return time; } }

    public ImportClock Clock => new(() => Now, (seconds, _) =>
    {
        lock (gate)
        {
            naps.Add(seconds);
            time += seconds;
        }
        return Task.CompletedTask;
    });
}

/// <summary>Un permesso finto che conta quante volte gli si chiede di rinnovarsi.</summary>
sealed class FakeTokens : ISpotifyTokenSource
{
    readonly object gate = new();
    int refreshes;
    string current = "token-1";

    public int Refreshes { get { lock (gate) return refreshes; } }

    public Task<string> AccessTokenAsync(bool forceRefresh, CancellationToken cancellationToken = default)
    {
        lock (gate)
        {
            if (forceRefresh)
            {
                refreshes++;
                current = $"token-{refreshes + 1}";
            }
            return Task.FromResult(current);
        }
    }
}
