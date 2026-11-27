// Traduzione di Packages/PlayerWeb/Tests/PlayerWebTests/Support.swift.
using PlayerWeb;

namespace PlayerWeb.Tests;

static class Fixture
{
    public static string Text(string name) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "Fixtures", name + ".json"));
}

/// <summary>Un trasporto finto: ridà quello che gli si è dato e conta quante volte è stato chiamato.</summary>
sealed class FakeTransport : IWebSearchTransport
{
    readonly object _lock = new();
    readonly List<string> _answers;
    readonly List<(string Query, string? Params)> _calls = [];

    public FakeTransport(IEnumerable<string>? answers = null, WebSearchException? failure = null)
    {
        _answers = answers?.ToList() ?? [];
        Failure = failure;
    }

    public WebSearchException? Failure { get; set; }

    public Task<string> SearchJsonAsync(string query, string? searchParams, CancellationToken cancellationToken = default)
    {
        lock (_lock)
        {
            _calls.Add((query, searchParams));
            if (Failure is { } failure) throw failure;
            if (_answers.Count == 0) return Task.FromResult("{}");
            var answer = _answers[0];
            if (_answers.Count > 1) _answers.RemoveAt(0);
            return Task.FromResult(answer);
        }
    }

    public IReadOnlyList<(string Query, string? Params)> Calls { get { lock (_lock) return _calls.ToList(); } }
    public int CallCount { get { lock (_lock) return _calls.Count; } }
}

/// <summary>Una cartella temporanea che si cancella alla fine della prova.</summary>
sealed class TempDir : IDisposable
{
    public string Path { get; } = System.IO.Path.Combine(System.IO.Path.GetTempPath(), "playerweb-tests-" + Guid.NewGuid().ToString("N"));
    public TempDir() => Directory.CreateDirectory(Path);
    public void Dispose() { try { Directory.Delete(Path, recursive: true); } catch (IOException) { } }
}

/// <summary>Un orologio che si muove solo quando glielo si dice.</summary>
sealed class FakeClock(double start = 1_000)
{
    readonly object _lock = new();
    double _value = start;
    readonly List<double> _naps = [];

    public double Now { get { lock (_lock) return _value; } }
    public IReadOnlyList<double> Slept { get { lock (_lock) return _naps.ToList(); } }
    public void Advance(double seconds) { lock (_lock) _value += seconds; }
    public Task Sleep(double seconds) { lock (_lock) { _naps.Add(seconds); _value += seconds; } return Task.CompletedTask; }
}
