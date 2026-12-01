// Traduzione di apps/mac/Sources/App/Stato/Cronologia.swift.
using System.Text.Json;
using System.Text.Json.Serialization;
using PlayerModels;

namespace App.Stato;

/// <summary>
/// Cosa si è ascoltato su questo computer, per consigliare meglio e per non rimettere le stesse canzoni.
///
/// Resta qui: un file nella cartella dell'app, uno per account, e niente va al server (nessuna richiesta in più, niente
/// da dire nell'informativa). Nelle prove e negli scatti sta solo in memoria: non scrive mai i gusti di chi li fa girare.
/// </summary>
public sealed class Cronologia : Osservabile
{
    public sealed record Voce(
        [property: JsonPropertyName("brano")] Track Brano,
        [property: JsonPropertyName("quando"), JsonConverter(typeof(SecondiDal1970))] DateTimeOffset Quando)
    {
        public string Id => $"{Brano.Key}@{Quando.ToUnixTimeMilliseconds() / 1000.0}";
    }

    /// <summary>Quante volte si è ascoltata una canzone, per sempre (le voci della cronologia sono solo le ultime).</summary>
    public sealed record Conteggio(
        [property: JsonPropertyName("brano")] Track Brano,
        [property: JsonPropertyName("volte")] int Volte,
        [property: JsonPropertyName("ultimo"), JsonConverter(typeof(SecondiDal1970))] DateTimeOffset Ultimo);

    public const int Massimo = 600;
    /// <summary>Quante canzoni diverse si contano: oltre, si lasciano andare quelle ascoltate una volta sola da più tempo.</summary>
    public const int MassimoConteggi = 2000;
    /// <summary>Quanti brani recenti contano per «non rimettere quello che hai appena sentito», anche a un altro avvio.</summary>
    public const int Memoria = 150;

    List<Voce> voci = [];
    Dictionary<string, Conteggio> conteggi = [];
    Dictionary<string, IReadOnlyList<Genre>> generi = [];
    int versione;
    string? cartella;
    /// <summary>Di chi è la cronologia in memoria; nulla finché non si sa (nessun file letto).</summary>
    string? chiave;
    CancellationTokenSource? salvataggio;
    readonly HashSet<string> chiestiGeneri = [];

    /// <summary>Dal più recente al più vecchio.</summary>
    public IReadOnlyList<Voce> Voci => voci;
    /// <summary>Per canzone (<c>SongIdentity</c>).</summary>
    public IReadOnlyDictionary<string, Conteggio> Conteggi => conteggi;
    /// <summary>Cresce a ogni brano registrato: la Home sa quando rileggere i gusti.</summary>
    public int Versione { get => versione; private set => Imposta(ref versione, value); }
    /// <summary>I generi degli album già incontrati, per identificativo dell'album: si chiedono una volta sola.</summary>
    public IReadOnlyDictionary<string, IReadOnlyList<Genre>> Generi => generi;

    /// <summary>Chi trova i generi di un album (lo imposta l'app).</summary>
    public Func<string, Task<IReadOnlyList<Genre>>>? TrovaGeneri { get; set; }

    /// <param name="cartella">Dove scrivere; nulla: solo in memoria.</param>
    public Cronologia(string? cartella = null) => UsaCartella(cartella);

    /// <summary>Da adesso legge e scrive in quella cartella (l'app la dà quando parte davvero).</summary>
    public void UsaCartella(string? nuova)
    {
        cartella = nuova;
        chiave = null;
        generi = Leggi<Dictionary<string, IReadOnlyList<Genre>>>("Generi.json") ?? [];
    }

    /// <summary>Cambia chi ascolta: si legge la cronologia di quell'account (o quella «locale», senza account).</summary>
    public void Usa(string? account)
    {
        var nuova = account is null ? "locale" : "account-" + new string(account.Where(c => char.IsLetterOrDigit(c) || c == '-').ToArray());
        if (nuova == chiave) return;
        // quello che aspettava di essere scritto va nel file di chi c'era, non in quello di chi arriva
        ScriviSubito();
        chiave = nuova;
        voci = (Leggi<List<Voce>>($"Cronologia-{chiave}.json") ?? []).OrderByDescending(v => v.Quando).ToList();
        conteggi = Leggi<Dictionary<string, Conteggio>>($"Conteggi-{chiave}.json") ?? [];
        Versione++;
    }

    /// <summary>Un brano ascoltato.</summary>
    public void Registra(Track brano, DateTimeOffset? quando = null)
    {
        var adesso = quando ?? DateTimeOffset.Now;
        // prima di sapere di chi è, la cronologia è quella «locale»
        if (chiave is null) Usa(null);
        // lo stesso brano due volte di fila (la jam che riallinea, la ripetizione) è un ascolto solo
        if (voci.Count > 0 && voci[0].Brano.Key == brano.Key && (adesso - voci[0].Quando).TotalSeconds < 60) return;
        voci.Insert(0, new Voce(brano, adesso));
        if (voci.Count > Massimo) voci.RemoveRange(Massimo, voci.Count - Massimo);
        var identita = SongIdentity.Key(brano);
        var volte = conteggi.TryGetValue(identita, out var c) ? c.Volte : 0;
        conteggi[identita] = new Conteggio(brano, volte + 1, adesso);
        if (conteggi.Count > MassimoConteggi)
        {
            var via = conteggi.OrderBy(p => p.Value.Volte).ThenBy(p => p.Value.Ultimo)
                .Take(conteggi.Count - MassimoConteggi + 100).Select(p => p.Key).ToList();
            foreach (var k in via) conteggi.Remove(k);
        }
        Versione++;
        Salva();
        CercaGeneri(brano);
    }

    /// <summary>Le ultime canzoni ascoltate, ognuna una volta sola, la più recente per prima.</summary>
    public IReadOnlyList<Track> Ultime(int quante)
    {
        var viste = new HashSet<string>();
        var fuori = new List<Track>();
        foreach (var voce in voci)
        {
            if (!viste.Add(SongIdentity.Key(voce.Brano))) continue;
            fuori.Add(voce.Brano);
            if (fuori.Count == quante) break;
        }
        return fuori;
    }

    /// <summary>Le canzoni ascoltate più volte, da sempre: la più ascoltata per prima. Una sola volta non basta a metterla qui.</summary>
    public IReadOnlyList<Track> PiuAscoltate(int quante, int almeno = 2) =>
        conteggi.Values.Where(c => c.Volte >= almeno)
            .OrderByDescending(c => c.Volte).ThenByDescending(c => c.Ultimo)
            .Take(quante).Select(c => c.Brano).ToList();

    /// <summary>Le canzoni sentite da poco (chiavi di <c>SongIdentity</c>): la radio non le rimette neanche dopo un riavvio.</summary>
    public IReadOnlySet<string> Recenti() => voci.Take(Memoria).Select(v => SongIdentity.Key(v.Brano)).ToHashSet();

    /// <summary>Gli ascolti nella forma che serve ai gusti.</summary>
    public IReadOnlyList<PlayerCore.Taste.Play> Ascolti => voci.Select(v => new PlayerCore.Taste.Play(v.Brano, v.Quando)).ToList();

    /// <summary>I generi più ascoltati, dai brani recenti e dai generi dei loro album.</summary>
    public IReadOnlyList<Genre> GeneriPrincipali(int limit = 4, DateTimeOffset? adesso = null)
    {
        var ora = adesso ?? DateTimeOffset.Now;
        var pesi = new List<(double Weight, IReadOnlyList<Genre> Genres)>();
        foreach (var voce in voci.Take(300))
        {
            if (voce.Brano.Album?.Id is not { } album || !generi.TryGetValue(album, out var trovati)) continue;
            var giorni = Math.Max(0, (ora - voce.Quando).TotalSeconds) / 86_400;
            pesi.Add((Math.Pow(0.5, giorni / Taste.HalfLifeDays), trovati));
        }
        return Taste.TopGenres(pesi, limit);
    }

    /// <summary>Gli album dei brani recenti, uno per album, dal più recente.</summary>
    public IReadOnlyList<Album> AlbumRecenti(int limit)
    {
        var visti = new HashSet<string>();
        var fuori = new List<Album>();
        foreach (var voce in voci)
        {
            if (voce.Brano.Album is not { Id: { } id } riferimento || !visti.Add(id)) continue;
            fuori.Add(new Album { Id = id, Title = riferimento.Title, Artists = voce.Brano.Artists, Artwork = voce.Brano.Artwork });
            if (fuori.Count == limit) break;
        }
        return fuori;
    }

    /// <summary>Per le prove e gli scatti: riempie la cronologia di brani dati, il primo il più recente.</summary>
    public void Riempi(IReadOnlyList<Track> brani, IReadOnlyDictionary<string, IReadOnlyList<Genre>>? nuovi = null, IReadOnlyList<Track>? ripetuti = null)
    {
        // i dati di prova non finiscono mai su disco
        cartella = null;
        chiave = "prova";
        var adesso = DateTimeOffset.Now;
        voci = brani.Select((b, i) => new Voce(b, adesso.AddHours(-5.0 * i))).ToList();
        conteggi = [];
        // i brani «ripetuti» hanno un conteggio che scende: il primo il più ascoltato
        foreach (var (brano, posto) in (ripetuti ?? []).Select((b, i) => (b, i)))
            conteggi[SongIdentity.Key(brano)] = new Conteggio(brano, 40 - posto * 3, adesso.AddDays(-posto));
        foreach (var (album, elenco) in nuovi ?? new Dictionary<string, IReadOnlyList<Genre>>()) generi[album] = elenco;
        Versione++;
    }

    // MARK: Generi

    /// <summary>
    /// Dei brani nuovi si chiede il genere dell'album, una volta, e si ricorda su disco: la Home non chiede mai niente
    /// per disegnarsi.
    /// </summary>
    void CercaGeneri(Track brano)
    {
        if (brano.Album?.Id is not { } album || generi.ContainsKey(album) || TrovaGeneri is not { } trova || !chiestiGeneri.Add(album)) return;
        Lavori.Avvia(async () =>
        {
            var trovati = await trova(album);
            // un album senza genere si ricorda lo stesso (vuoto): non si richiede a ogni brano
            generi[album] = trovati;
            Versione++;
            SalvaGeneri();
        });
    }

    /// <summary>Gli album senza genere fra quelli dati (per i cuori e gli album salvati, che non passano da <see cref="Registra"/>).</summary>
    public async Task CompletaGeneri(IEnumerable<string> album, int massimo = 6)
    {
        if (TrovaGeneri is not { } trova) return;
        var fatti = 0;
        foreach (var id in album)
        {
            if (generi.ContainsKey(id) || !chiestiGeneri.Add(id)) continue;
            if (fatti >= massimo) break;
            try { generi[id] = await trova(id); } catch (Exception) { generi[id] = []; }
            fatti++;
        }
        if (fatti > 0) { Versione++; SalvaGeneri(); }
    }

    // MARK: Disco

    static readonly JsonSerializerOptions Opzioni = new(PlayerModels.Json.Options) { WriteIndented = false };

    string? Percorso(string nome) => cartella is null ? null : Path.Combine(cartella, nome);

    T? Leggi<T>(string nome) where T : class
    {
        if (Percorso(nome) is not { } percorso || !File.Exists(percorso)) return null;
        try { return JsonSerializer.Deserialize<T>(File.ReadAllText(percorso), Opzioni); }
        catch (Exception)
        {
            // un file che non si legge non si butta: si mette da parte, e il prossimo salvataggio non lo cancella
            try { File.Move(percorso, percorso + ".bak", overwrite: true); } catch (Exception) { }
            return null;
        }
    }

    /// <summary>Le scritture dei file di questa cartella, una alla volta.</summary>
    static readonly Lock scritture = new();

    void Scrivi<T>(T valore, string nome, bool attendi = false)
    {
        if (Percorso(nome) is not { } percorso) return;
        byte[] dati;
        try { dati = JsonSerializer.SerializeToUtf8Bytes(valore, Opzioni); } catch (Exception) { return; }
        void Fai()
        {
            // Una scrittura alla volta, ciascuna col suo file provvisorio: due insieme (due album che finiscono nello
            // stesso istante) sullo stesso «.tmp» su Windows si bloccano a vicenda e una andava persa in silenzio. E se
            // un antivirus tiene il file per un attimo, si riprova.
            lock (scritture)
            {
                var provvisorio = $"{percorso}.{Guid.NewGuid():N}.tmp";
                for (var tentativo = 0; tentativo < 4; tentativo++)
                {
                    try
                    {
                        File.WriteAllBytes(provvisorio, dati);
                        File.Move(provvisorio, percorso, overwrite: true);
                        return;
                    }
                    catch (IOException) { Thread.Sleep(60); }
                    catch (Exception) { break; }
                }
                try { File.Delete(provvisorio); } catch (Exception) { }
            }
        }
        // fuori dal filo dell'interfaccia: sono poche centinaia di brani, ma non si scrive mai mentre si disegna.
        // All'uscita invece si aspetta, se no l'app si chiude prima.
        if (attendi) Fai(); else _ = Task.Run(Fai);
    }

    /// <summary>Dopo un attimo dall'ultimo brano: più brani di fila fanno una scrittura sola.</summary>
    void Salva()
    {
        if (cartella is null) return;
        salvataggio?.Cancel();
        var mio = salvataggio = new CancellationTokenSource();
        _ = Rimanda(mio.Token);
    }

    async Task Rimanda(CancellationToken annulla)
    {
        try { await Task.Delay(TimeSpan.FromSeconds(2), annulla); } catch (OperationCanceledException) { return; }
        if (!annulla.IsCancellationRequested) ScriviSubito();
    }

    /// <summary>Scrive adesso la cronologia dell'account in uso (<paramref name="attendi"/>: prima di tornare, all'uscita).</summary>
    public void ScriviSubito(bool attendi = false)
    {
        var cera = salvataggio is not null;
        salvataggio?.Cancel();
        salvataggio = null;
        if (cartella is null || chiave is null || (attendi && !cera)) return;
        Scrivi(voci, $"Cronologia-{chiave}.json", attendi);
        Scrivi(conteggi, $"Conteggi-{chiave}.json", attendi);
    }

    void SalvaGeneri()
    {
        if (cartella is null) return;
        Scrivi(generi, "Generi.json");
    }

    /// <summary>Le date come le scrive il Mac: secondi dal 1970, con i decimali.</summary>
    sealed class SecondiDal1970 : JsonConverter<DateTimeOffset>
    {
        public override DateTimeOffset Read(ref Utf8JsonReader lettore, Type tipo, JsonSerializerOptions opzioni) =>
            DateTimeOffset.FromUnixTimeMilliseconds((long)Math.Round(lettore.GetDouble() * 1000));

        public override void Write(Utf8JsonWriter scrittore, DateTimeOffset valore, JsonSerializerOptions opzioni) =>
            scrittore.WriteNumberValue(valore.ToUnixTimeMilliseconds() / 1000.0);
    }
}
