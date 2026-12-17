// Traduzione di Packages/PlayerCloud/Tests/PlayerCloudTests/Support.swift: identità, risposte salvate, attese, brani.
using System.Globalization;
using System.Text.Json;
using PlayerModels;

namespace PlayerCloud.Tests;

static class TestSupport
{
    /// <summary>Chi siamo nelle prove: un nome qualunque, per vedere che arriva nelle intestazioni.</summary>
    public static readonly ClientIdentity TestIdentity = new("ProvaLettore", "1.2");
    public static readonly Uri TestBase = new("https://server.test");
    public const string TestToken = "ses_abcdefghijklmnopqrstuvwxyz234567abcdefgh";

    public const string AdaId = "1d414499-4411-4ee6-b64c-d0b35f17cc07";
    public const string BenId = "29a1e1d5-7518-4bb9-a81a-5fa1adb13613";

    /// <summary>Una risposta vera del server (presa da un server locale e accorciata) salvata in <c>Fixtures</c>.</summary>
    public static byte[] Fixture(string name)
    {
        var path = Path.Combine(AppContext.BaseDirectory, "Fixtures", name + ".json");
        if (!File.Exists(path)) throw new FileNotFoundException("Missing fixture", name);
        return File.ReadAllBytes(path);
    }

    public static string FixtureText(string name) => System.Text.Encoding.UTF8.GetString(Fixture(name));

    public static T DecodeFixture<T>(string name) => Coding.Decode<T>(Fixture(name));

    public static T Decode<T>(string json) => Coding.Decode<T>(System.Text.Encoding.UTF8.GetBytes(json));

    public static string Encode<T>(T value) => JsonSerializer.Serialize(value, Json.Options);

    /// <summary>Una cartella vuota solo per questa prova.</summary>
    public static string TemporaryDirectory() => Path.Combine(Path.GetTempPath(), "PlayerCloudTests-" + Guid.NewGuid().ToString("N"));

    /// <summary>
    /// Aspetta che una condizione diventi vera, guardando spesso. Le prove con lavori in parallelo e orologi finti non
    /// sanno in che ordine girano i lavori: sanno solo che cosa deve succedere.
    ///
    /// Il tetto serve solo a non restare appesi se qualcosa è rotto, ed è largo apposta: su un runner carico tutto il
    /// processo può fermarsi per qualche secondo (il 17 dic su x64 circa 6 s, con 5 s di tetto) e una prova giusta non
    /// deve cadere per questo. Finito il tetto la condizione si guarda ancora una volta: dopo una pausa così il lavoro
    /// può essere finito proprio mentre si aspettava.
    /// </summary>
    public static async Task Until(Func<bool> condition, string what = "condizione", double timeout = 30)
    {
        var deadline = DateTime.UtcNow.AddSeconds(timeout);
        while (DateTime.UtcNow < deadline)
        {
            if (condition()) return;
            await Task.Delay(2);
        }
        if (condition()) return;
        Assert.Fail($"non è mai successo: {what}");
    }

    public static Task Until(string what, Func<bool> condition, double timeout = 30) => Until(condition, what, timeout);

    /// <summary>Un momento vero di pausa, per le prove che controllano che qualcosa NON succeda.</summary>
    public static Task Settle(double seconds = 0.05) => Task.Delay(TimeSpan.FromSeconds(seconds));

    public static Track MakeTrack(int n, int? durationMs = 180_000) => new()
    {
        Key = "isrc:TEST" + n.ToString("D8", CultureInfo.InvariantCulture),
        Title = $"Brano {n}",
        Artists = [new ArtistRef("Artista di prova")],
        Album = new AlbumRef("Album di prova"),
        DurationMs = durationMs,
    };

    /// <summary>Un istante dai secondi dall'epoch Unix, al millisecondo (come <c>Date(timeIntervalSince1970:)</c> nelle prove Swift).</summary>
    public static DateTimeOffset At(double secondsSince1970) =>
        DateTimeOffset.FromUnixTimeMilliseconds((long)Math.Round(secondsSince1970 * 1000, MidpointRounding.AwayFromZero));

    // Valori JSON corti per i confronti.
    public static JsonValue S(string value) => JsonValue.String(value);
    public static JsonValue N(double value) => JsonValue.Number(value);
    public static JsonValue B(bool value) => JsonValue.Bool(value);
    public static JsonValue O(params (string Key, JsonValue Value)[] fields) => JsonValue.Object(fields);
    public static JsonValue A(params JsonValue[] values) => JsonValue.Array(values);
    public static JsonValue Parse(string json) => Decode<JsonValue>(json);
}
