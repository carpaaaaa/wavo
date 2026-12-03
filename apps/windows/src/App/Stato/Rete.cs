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
    readonly ConcurrentDictionary<Uri, byte> sceltiQui = new();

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
    /// Un file che la persona ha appena scelto qui (una copertina, una foto): solo questi si leggono dal disco. Un
    /// indirizzo <c>file://</c> arrivato dal server o da un amico resta vuoto, anche se punta allo stesso posto.
    /// </summary>
    public Uri FileScelto(Uri file)
    {
        if (file.IsFile && !file.IsUnc) sceltiQui[file] = 0;
        return file;
    }

    /// <summary>Vero se l'indirizzo si può aprire: un file scelto qui, o un indirizzo https (<see cref="PlayerCore.RemoteAddress"/>).</summary>
    public bool SiApre(Uri url) => url.IsFile ? sceltiQui.ContainsKey(url) : PlayerCore.RemoteAddress.IsAllowed(url);

    /// <summary>I byte di un'immagine (o di un file scelto qui); null se l'indirizzo non si apre o non risponde.</summary>
    public async Task<byte[]?> Dati(Uri url)
    {
        if (!SiApre(url)) return null;
        try
        {
            return url.IsFile ? await File.ReadAllBytesAsync(url.LocalPath).ConfigureAwait(false)
                              : await Http.GetByteArrayAsync(url).ConfigureAwait(false);
        }
        catch { return null; }
    }

    /// <summary>
    /// Un'immagine dalla rete (o da un file scelto qui), decodificata fuori dal filo dell'interfaccia alla larghezza
    /// chiesta. La stessa immagine chiesta due volte si legge una volta sola.
    /// </summary>
    public Task<Bitmap?> Immagine(Uri url, int larghezza = 500) =>
        Lavori.Segui(immagini.GetOrAdd((url, larghezza), chiave => Task.Run(() => Leggi(chiave.Item1, chiave.Item2))));

    /// <summary>
    /// L'immagine se è già stata letta, subito; altrimenti null. Le viste che si ridisegnano (la barra a ogni play e pausa)
    /// la mettono così senza aspettare un giro del filo dell'interfaccia: prima per un attimo si vedeva il fondo vuoto.
    /// </summary>
    public Bitmap? ImmaginePronta(Uri url, int larghezza = 500) =>
        immagini.TryGetValue((url, larghezza), out var compito) && compito.IsCompletedSuccessfully ? compito.Result : null;

    async Task<Bitmap?> Leggi(Uri url, int larghezza)
    {
        if (await Dati(url).ConfigureAwait(false) is not { } dati) return null;
        try
        {
            using var flusso = new MemoryStream(dati);
            return Bitmap.DecodeToWidth(flusso, larghezza, BitmapInterpolationMode.HighQuality);
        }
        catch { return null; }
    }
}
