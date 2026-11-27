// Traduzione di apps/mac/Sources/App/Stato/ImpostazioniVere.swift, senza l'importazione: quella resta al servizio di
// prova finché PlayerImport non è portato (si collegherà qui, al posto di `dentro`).
using PlayerModels;

namespace App.Stato;

/// <summary>
/// Le impostazioni vere delle sorgenti: quali chiedere e in che ordine, la pubblicità del lettore web, l'accesso a
/// YouTube. L'importazione passa ancora al servizio di prova.
/// </summary>
public sealed class ImpostazioniVere(Lettore lettore, IServizioImpostazioni dentro) : IServizioImpostazioni
{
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

    // L'importazione: ancora quella di prova (PlayerImport arriva dopo).

    public Task<EsitoImportazione> Importa(IReadOnlyList<Uri> file, string? link, Action<double, string> avanzamento, CancellationToken annulla = default) =>
        dentro.Importa(file, link, avanzamento, annulla);

    public Task<AnteprimaImportazione> AnteprimaImportazione(IReadOnlyList<Uri> file, string? link, CancellationToken annulla = default) =>
        dentro.AnteprimaImportazione(file, link, annulla);

    public Task<EsitoImportazione> Importa(IReadOnlySet<string> scelte, Action<double, string> avanzamento, CancellationToken annulla = default) =>
        dentro.Importa(scelte, avanzamento, annulla);

    public Task Collega(ServizioMusica musica) => dentro.Collega(musica);
    public Task Scollega(ServizioMusica musica) => dentro.Scollega(musica);
    public bool Collegato(ServizioMusica musica) => dentro.Collegato(musica);
    public Task Risolvi(string incerto, Track? brano) => dentro.Risolvi(incerto, brano);
}
