using System.Collections.Concurrent;
using Avalonia.Media.Imaging;

namespace App.Stato;

/// <summary>
/// La rete dell'interfaccia: un solo <see cref="HttpClient"/>, iniettabile (le prove gli danno un gestore finto),
/// e le immagini già lette, tenute in memoria.
/// </summary>
public sealed class Rete
{
    public HttpClient Http { get; }
    readonly ConcurrentDictionary<(Uri, int), Task<Bitmap?>> immagini = new();

    public Rete(HttpClient? http = null)
    {
        Http = http ?? new HttpClient();
        if (!Http.DefaultRequestHeaders.UserAgent.Any())
            Http.DefaultRequestHeaders.UserAgent.ParseAdd($"{(global::App.Marchio.Nome)}/{(global::App.Marchio.Versione)}");
    }

    /// <summary>Il JSON di un indirizzo, o null se la rete non risponde o la risposta non si legge.</summary>
    public async Task<System.Text.Json.JsonElement?> Json(string indirizzo, CancellationToken annulla = default)
    {
        try
        {
            using var risposta = await Http.GetAsync(indirizzo, annulla).ConfigureAwait(false);
            if (!risposta.IsSuccessStatusCode) return null;
            var testo = await risposta.Content.ReadAsStringAsync(annulla).ConfigureAwait(false);
            using var documento = System.Text.Json.JsonDocument.Parse(testo);
            return documento.RootElement.Clone();
        }
        catch (OperationCanceledException) when (annulla.IsCancellationRequested) { throw; }
        catch { return null; }
    }

    /// <summary>
    /// Un'immagine dalla rete (o dal disco), decodificata fuori dal filo dell'interfaccia alla larghezza chiesta.
    /// La stessa immagine chiesta due volte si legge una volta sola.
    /// </summary>
    public Task<Bitmap?> Immagine(Uri url, int larghezza = 500) =>
        Lavori.Segui(immagini.GetOrAdd((url, larghezza), chiave => Task.Run(() => Leggi(chiave.Item1, chiave.Item2))));

    async Task<Bitmap?> Leggi(Uri url, int larghezza)
    {
        try
        {
            byte[] dati = url.IsFile ? await File.ReadAllBytesAsync(url.LocalPath).ConfigureAwait(false)
                                     : await Http.GetByteArrayAsync(url).ConfigureAwait(false);
            using var flusso = new MemoryStream(dati);
            return Bitmap.DecodeToWidth(flusso, larghezza, BitmapInterpolationMode.HighQuality);
        }
        catch { return null; }
    }
}
