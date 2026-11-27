// Traduzione di apps/mac/Sources/App/Stato/ImportazioneApp.swift. Sul Mac il foglio registra l'app in una variabile
// comune; qui ImpostazioniVere la riceve quando nasce (in AppModel.Accendi) e la passa. La prova senza finestre del
// Mac (`provaSenzaFinestre`) qui sono le prove xUnit dell'importazione.
using Avalonia.Threading;
using PlayerImport;
using PlayerModels;
using ClientIdentity = PlayerImport.ClientIdentity;

namespace App.Stato;

/// <summary>Il collegamento fra l'importazione e l'app: quale libreria, quale catalogo, chi avvisare dopo.</summary>
public sealed partial class Importazione
{
    static Importazione? comune, diProva;

    /// <summary>Una sola per tutta l'app. Le playlist create si ricordano nella cartella dei dati, accanto al resto.</summary>
    public static Importazione Comune => comune ??= new Importazione(IdentitaApp, Path.Combine(global::App.Stato.Nucleo.Cartella(), "Importazioni.json"));
    /// <summary>Per la libreria di prova, che vive solo in memoria: anche il ricordo delle playlist create resta in memoria.</summary>
    public static Importazione DiProva => diProva ??= new Importazione(IdentitaApp, null);

    public static Importazione Motore(AppModel app) => app.Servizi.Libreria is ProvaLibreria ? DiProva : Comune;

    public static ClientIdentity IdentitaApp =>
        new(Marchio.Nome, Marchio.Versione, Uri.TryCreate(Marchio.Sito, UriKind.Absolute, out var sito) ? sito : null);

    public static Task<EsitoImportazione> ImportaNellApp(AppModel app, IReadOnlyList<Uri> file, string? link, Action<double, string> avanzamento,
                                                         CancellationToken annulla) =>
        Motore(app).Importa(file, link, app, avanzamento, annulla);

    public static Task<AnteprimaImportazione> AnteprimaNellApp(AppModel app, IReadOnlyList<Uri> file, string? link, CancellationToken annulla)
    {
        var motore = Motore(app);
        motore.ChiaveYouTube = Preferenze.Testo("chiaveYouTube");
        return motore.Leggi(file, link, null, annulla);
    }

    public static Task<EsitoImportazione> ImportaNellApp(AppModel app, IReadOnlySet<string> scelte, Action<double, string> avanzamento, CancellationToken annulla) =>
        Motore(app).Importa(scelte, app, avanzamento, annulla);

    /// <summary>Gli account valgono per le due librerie (prova e vera): è la stessa persona.</summary>
    public static void Imposta(ISpotifyLibraryReading? spotify)
    {
        Comune.Spotify = spotify;
        DiProva.Spotify = spotify;
    }

    public static void Imposta(IYouTubeLibraryReading? youtube)
    {
        Comune.YouTube = youtube;
        DiProva.YouTube = youtube;
    }

    /// <summary>Falso se l'incerto non viene da un'importazione vera.</summary>
    public static async Task<bool> RisolviNellApp(AppModel app, string id, Track? brano)
    {
        var motore = Motore(app);
        motore.Collega(app);
        if (!await motore.Risolvi(id, brano, app.Servizi.Libreria)) return false;
        await motore.Aggiorna(app);
        return true;
    }

    async Task<EsitoImportazione> Importa(IReadOnlyList<Uri> file, string? link, AppModel app, Action<double, string> avanzamento, CancellationToken annulla)
    {
        Collega(app);
        try
        {
            var esito = await Importa(file, link, app.Servizi.Libreria, CatalogoDi(app), Ambito(app), avanzamento, annulla);
            await Aggiorna(app);
            return esito;
        }
        catch (Exception)
        {
            // anche fermata a metà, quello che è già scritto deve vedersi
            await Aggiorna(app);
            throw;
        }
    }

    async Task<EsitoImportazione> Importa(IReadOnlySet<string> scelte, AppModel app, Action<double, string> avanzamento, CancellationToken annulla)
    {
        Collega(app);
        try
        {
            var esito = await Importa(scelte, app.Servizi.Libreria, CatalogoDi(app), Ambito(app), avanzamento, annulla);
            await Aggiorna(app);
            return esito;
        }
        catch (Exception)
        {
            await Aggiorna(app);
            throw;
        }
    }

    CatalogoImportazione CatalogoDi(AppModel app) =>
        app.Nucleo is { } nucleo ? Catalogo(nucleo.Catalogo) : throw new Avviso("The library isn't ready yet. Try again in a moment.");

    /// <summary>I cuori nuovi vanno detti al lettore prima di scriverli: la Libreria allinea la libreria ai cuori del lettore.</summary>
    void Collega(AppModel app)
    {
        var debole = new WeakReference<AppModel>(app);
        Cuori = (chiavi, accesi) =>
        {
            void Di()
            {
                if (!debole.TryGetTarget(out var modello)) return;
                if (accesi) modello.Lettore.Preferiti.UnionWith(chiavi); else modello.Lettore.Preferiti.ExceptWith(chiavi);
                modello.Lettore.PreferitiCambiati();
            }
            if (Dispatcher.UIThread.CheckAccess()) Di(); else Dispatcher.UIThread.Invoke(Di);
        };
    }

    /// <summary>Le pagine della libreria e la fila a sinistra rileggono.</summary>
    async Task Aggiorna(AppModel app)
    {
        if (!HaScritto) return;
        try { await app.Scaffale.Cambiata(); } catch (Exception) { }
    }

    /// <summary>Di chi è la libreria: le playlist create da un'importazione si riusano solo nella stessa.</summary>
    public static string Ambito(AppModel app) => $"{app.Servizi.Libreria.GetType().Name}|{app.Servizi.Account.Account?.Id ?? "local"}";
}
