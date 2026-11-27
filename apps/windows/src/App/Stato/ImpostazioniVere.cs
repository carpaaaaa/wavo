// Traduzione di apps/mac/Sources/App/Stato/ImpostazioniVere.swift, con l'importazione vera (Importazione.cs). Apple
// Music non si collega: su Windows non c'è MusicKit, la sua libreria arriva dal file XML (la strada dei file).
using PlayerImport;
using PlayerModels;

namespace App.Stato;

/// <summary>
/// Le impostazioni vere delle sorgenti: quali chiedere e in che ordine, la pubblicità del lettore web, l'accesso a
/// YouTube, e l'importazione vera (<see cref="Importazione"/>).
/// </summary>
public sealed class ImpostazioniVere : IServizioImpostazioni
{
    readonly Lettore lettore;
    readonly IServizioImpostazioni dentro;
    /// <summary>L'app in cui scrivere; null solo dove non si importa (allora resta la prova).</summary>
    readonly AppModel? app;
    /// <summary>Vero quando l'ultima anteprima è quella finta dei fogli di prova: allora anche l'importazione resta lì.</summary>
    bool provaInCorso;
    readonly AccessoSpotify spotify;

    public ImpostazioniVere(Lettore lettore, IServizioImpostazioni dentro, AppModel? app = null)
    {
        this.lettore = lettore;
        this.dentro = dentro;
        this.app = app;
        // la pagina di Spotify vive nell'ambiente del lettore web, che c'è solo su Windows
        spotify = new AccessoSpotify(() => Sito is { } sito ? sito.ApriPaginaSpotify() : throw new Avviso("Spotify can't be connected here."));
        if (app is not null) RegistroImport.Cartella ??= Path.Combine(Nucleo.Cartella(), "RegistroImport");
    }

    /// <summary>Il lettore web, per quello che serve all'importazione; null dove non c'è.</summary>
    ISitoImportazione? Sito => lettore.MotoreWeb as ISitoImportazione;

    /// <summary>Una riga di spiegazione per ogni sorgente conosciuta.</summary>
    static readonly Dictionary<string, string> Spiegazioni = new()
    {
        ["youtube"] = "The official YouTube Music web player, controlled by the app.",
        ["audius"] = "An open catalog of independent artists.",
        ["archive"] = "Recorded concerts and public domain records.",
        ["subsonic"] = "Your own OpenSubsonic-compatible server, like Navidrome.",
        ["preview"] = "Thirty seconds from the catalog, when nothing else has the song.",
    };

    public static bool BloccaPubblicita => Preferenze.Vero("bloccaPubblicita") ?? true;

    public Task<IReadOnlyList<VoceSorgente>> Sorgenti()
    {
        var elenco = lettore.ElencoSorgenti();
        var entrato = lettore.MotoreWeb?.Entrato ?? false;
        IReadOnlyList<VoceSorgente> voci = elenco.Select(info =>
        {
            var web = info.Id == "youtube";
            return new VoceSorgente
            {
                Id = info.Id, Nome = web ? "Web player" : info.DisplayName, Spiegazione = Spiegazioni.GetValueOrDefault(info.Id, ""),
                Accesa = info.IsEnabled, ChiedeAccesso = web, AccessoFatto = web && entrato, BloccaPubblicita = web ? BloccaPubblicita : null,
            };
        }).ToList();
        return Task.FromResult(voci);
    }

    public Task ImpostaSorgente(string id, bool accesa)
    {
        lettore.AccendiSorgente(id, accesa);
        return Task.CompletedTask;
    }

    public Task OrdinaSorgenti(IReadOnlyList<string> ids)
    {
        lettore.OrdinaSorgenti(ids);
        return Task.CompletedTask;
    }

    public Task ImpostaBloccaPubblicita(string id, bool bloccaPubblicita)
    {
        Preferenze.Imposta("bloccaPubblicita", bloccaPubblicita);
        lettore.AggiornaRegolazioni();
        return Task.CompletedTask;
    }

    /// <summary>Entrare apre la pagina del sito in una finestra: la persona scrive lei, l'app non vede mai le credenziali.</summary>
    public async Task ImpostaAccessoFatto(string id, bool accessoFatto)
    {
        if (lettore.MotoreWeb is not { } web) return;
        if (accessoFatto) await web.Entra(); else await web.Esci();
    }

    // MARK: Importazione

    /// <summary>Il link finto dei fogli di prova (<c>PROVA_IMPORTA</c>, solo nelle build di sviluppo) resta a quella di prova.</summary>
    static bool DiProva(IReadOnlyList<Uri> file, string? link) =>
#if DEBUG
        file.Count == 0 && link == Importazione.LinkDiProva && Environment.GetEnvironmentVariable("PROVA_IMPORTA") is { Length: > 0 };
#else
        false;
#endif

    AppModel AppPronta => app ?? throw new Avviso("The library isn't ready yet. Try again in a moment.");

    public Task<EsitoImportazione> Importa(IReadOnlyList<Uri> file, string? link, Action<double, string> avanzamento, CancellationToken annulla = default) =>
        DiProva(file, link) ? dentro.Importa(file, link, avanzamento, annulla) : Importazione.ImportaNellApp(AppPronta, file, link, avanzamento, annulla);

    public Task<AnteprimaImportazione> AnteprimaImportazione(IReadOnlyList<Uri> file, string? link, CancellationToken annulla = default)
    {
        provaInCorso = DiProva(file, link);
        return provaInCorso ? dentro.AnteprimaImportazione(file, link, annulla) : Importazione.AnteprimaNellApp(AppPronta, file, link, annulla);
    }

    public Task<EsitoImportazione> Importa(IReadOnlySet<string> scelte, Action<double, string> avanzamento, CancellationToken annulla = default) =>
        provaInCorso ? dentro.Importa(scelte, avanzamento, annulla) : Importazione.ImportaNellApp(AppPronta, scelte, avanzamento, annulla);

    public async Task Collega(ServizioMusica musica, CancellationToken annulla = default)
    {
        switch (musica)
        {
            case ServizioMusica.Spotify:
                Importazione.Imposta(spotify: await spotify.Collega(annulla));
                break;
            case ServizioMusica.Youtube:
                if (Sito is not { } sito) throw new Avviso("YouTube Music can't be connected here.");
                Importazione.Imposta(youtube: await CollegaYouTube(sito, annulla));
                break;
            default:
                throw new Avviso("Apple Music can't be connected on Windows. Use your library file instead.");
        }
    }

    /// <summary>Lo stesso accesso del lettore: se c'è si legge subito, se no si entra nella pagina del sito e si aspetta.</summary>
    public static async Task<YouTubeMusicWebLibrary> CollegaYouTube(ISitoImportazione sito, CancellationToken annulla, TimeSpan? pausa = null)
    {
        var trasporto = new TrasportoYouTube(sito) { Pausa = pausa ?? TimeSpan.FromSeconds(1.5) };
        RegistroImport.Pulisci("youtube");
        if (sito.Entrato != true)
        {
            var letta = true;
            try { await trasporto.BrowseJsonAsync("FEmusic_liked_playlists", null, annulla); }
            catch (Exception) when (!annulla.IsCancellationRequested) { letta = false; }
            annulla.ThrowIfCancellationRequested();
            if (!letta) await sito.EntraEAspetta(annulla);
        }
        return new YouTubeMusicWebLibrary(trasporto);
    }

    public Task Scollega(ServizioMusica musica)
    {
        switch (musica)
        {
            case ServizioMusica.Spotify:
                spotify.Scollega();
                Importazione.Imposta(spotify: null);
                break;
            // l'accesso a YouTube resta al lettore (serve per Premium): qui si smette solo di leggere la libreria
            case ServizioMusica.Youtube:
                Importazione.Imposta(youtube: null);
                break;
        }
        return Task.CompletedTask;
    }

    public bool Collegato(ServizioMusica musica) => musica switch
    {
        ServizioMusica.Spotify => Importazione.Comune.Spotify is not null,
        ServizioMusica.Youtube => Importazione.Comune.YouTube is not null,
        _ => false,
    };

    public async Task Risolvi(string incerto, Track? brano)
    {
        if (app is not null && await Importazione.RisolviNellApp(app, incerto, brano)) return;
        await dentro.Risolvi(incerto, brano);
    }
}

/// <summary>
/// Le pagine della libreria chieste dentro la pagina di YouTube Music del lettore. Subito dopo l'accesso le piastre
/// si ricaricano: un rifiuto in quel momento si riprova due volte prima di dire che l'accesso manca.
/// </summary>
public sealed class TrasportoYouTube(ISitoImportazione sito) : IYouTubeMusicBrowsing
{
    public TimeSpan Pausa { get; init; } = TimeSpan.FromSeconds(1.5);

    public async Task<byte[]> BrowseJsonAsync(string? browseId, string? continuation, CancellationToken cancellationToken = default)
    {
        var giri = 0;
        while (true)
        {
            try
            {
                var dati = await sito.SfogliaLibreria(browseId, continuation, cancellationToken);
                RegistroImport.Salva("youtube", browseId ?? "seguito", dati);
                return dati;
            }
            catch (ImportException e) when (e.Error is ImportError.UnauthorizedCase)
            {
                giri++;
                if (giri > 2) throw;
                await Task.Delay(Pausa, cancellationToken);
            }
        }
    }
}
