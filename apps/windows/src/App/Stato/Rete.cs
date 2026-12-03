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
    readonly ConcurrentDictionary<(Uri, int), Lazy<Task<Bitmap?>>> immagini = new();
    /// <summary>L'ordine in cui le immagini sono entrate: oltre <see cref="Massimo"/> escono le più vecchie.</summary>
    readonly ConcurrentQueue<(Uri, int)> ordine = new();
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
    public Task<Bitmap?> Immagine(Uri url, int larghezza = 500)
    {
        var chiave = (url, larghezza);
        Lazy<Task<Bitmap?>>? mia = null;
        mia = new Lazy<Task<Bitmap?>>(() => Carica(chiave, mia!));
        return Lavori.Segui(immagini.GetOrAdd(chiave, mia).Value);
    }

    /// <summary>
    /// Quante immagini restano in memoria al massimo. Prima non c'era un limite: ogni copertina e ogni foto vista restava
    /// decodificata finché l'app era aperta, e scorrendo una libreria grande la memoria cresceva senza fine.
    /// </summary>
    internal int Massimo { get; set; } = 300;

    /// <summary>
    /// Dopo quanto un'immagine che non si è letta si richiede. Prima il «niente» restava per sempre: una copertina
    /// mancata per un attimo di rete non tornava più fino al riavvio. Non subito, però: le viste che si ridisegnano a
    /// ogni play la chiederebbero di continuo a un indirizzo che non risponde.
    /// </summary>
    internal TimeSpan AttesaDopoErrore { get; set; } = TimeSpan.FromSeconds(30);

    async Task<Bitmap?> Carica((Uri Url, int Larghezza) chiave, Lazy<Task<Bitmap?>> voce)
    {
        ordine.Enqueue(chiave);
        while (immagini.Count > Massimo && ordine.TryDequeue(out var vecchia))
            if (vecchia != chiave) immagini.TryRemove(vecchia, out _);
        var immagine = await Task.Run(() => Leggi(chiave.Url, chiave.Larghezza)).ConfigureAwait(false);
        if (immagine is null)
            _ = Task.Delay(AttesaDopoErrore).ContinueWith(_ => immagini.TryRemove(KeyValuePair.Create(((Uri, int))chiave, voce)), TaskScheduler.Default);
        return immagine;
    }

    /// <summary>
    /// L'immagine se è già stata letta, subito; altrimenti null. Le viste che si ridisegnano (la barra a ogni play e pausa)
    /// la mettono così senza aspettare un giro del filo dell'interfaccia: prima per un attimo si vedeva il fondo vuoto.
    /// </summary>
    public Bitmap? ImmaginePronta(Uri url, int larghezza = 500) =>
        immagini.TryGetValue((url, larghezza), out var voce) && voce.IsValueCreated && voce.Value.IsCompletedSuccessfully ? voce.Value.Result : null;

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
