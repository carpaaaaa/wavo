using System.Net;
using System.Security.Cryptography;
using System.Text;

namespace App.Tests;

/// <summary>
/// La rete delle prove: risponde con quello che ha registrato su disco (fuori dal progetto). Senza registrazione
/// risponde 404 e l'app si disegna coi dati inventati del mondo di prova. Con <c>REGISTRA=1</c> chiede alla rete
/// vera quello che manca e lo salva: è l'unico momento in cui le prove escono di casa.
/// </summary>
public sealed class Registrazioni : HttpMessageHandler
{
    static readonly HttpClient Vera = new();
    static readonly SemaphoreSlim Pochi = new(6);

    public static string Cartella => Environment.GetEnvironmentVariable("REGISTRAZIONI_CARTELLA")
        ?? Path.Combine(Cache(), "registrazioni");

    /// <summary>La cartella delle cose rifacibili: ~/Library/Caches sul Mac, %LOCALAPPDATA% su Windows.</summary>
    public static string Cache() => OperatingSystem.IsWindows()
        ? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "player-windows")
        : Path.Combine(Environment.GetEnvironmentVariable("HOME") ?? ".", "Library", "Caches", "player-windows");

    static bool Registra => Environment.GetEnvironmentVariable("REGISTRA") == "1";

    static string File(Uri url) => Path.Combine(Cartella, Convert.ToHexStringLower(SHA1.HashData(Encoding.UTF8.GetBytes(url.ToString()))));

    protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage richiesta, CancellationToken annulla)
    {
        var url = richiesta.RequestUri!;
        var file = File(url);
        if (System.IO.File.Exists(file)) return Risposta(await System.IO.File.ReadAllBytesAsync(file, annulla));
        if (!Registra) return new HttpResponseMessage(HttpStatusCode.NotFound);
        await Pochi.WaitAsync(annulla);
        try
        {
            using var vera = await Vera.GetAsync(url, annulla);
            if (!vera.IsSuccessStatusCode) return new HttpResponseMessage(vera.StatusCode);
            var dati = await vera.Content.ReadAsByteArrayAsync(annulla);
            Directory.CreateDirectory(Cartella);
            await System.IO.File.WriteAllBytesAsync(file, dati, annulla);
            return Risposta(dati);
        }
        finally { Pochi.Release(); }
    }

    static HttpResponseMessage Risposta(byte[] dati) => new(HttpStatusCode.OK) { Content = new ByteArrayContent(dati) };
}
