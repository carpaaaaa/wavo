// Traduzione di apps/mac/Sources/App/Stato/Nucleo.swift.
using PlayerCore;
using PlayerModels;

namespace App.Stato;

/// <summary>I pezzi veri che stanno dietro all'interfaccia: catalogo, testi, sorgenti. Uno solo per tutta l'app.</summary>
public sealed class Nucleo
{
    public ClientIdentity Identita { get; }
    public IHttpClient Rete { get; }
    public CatalogRouter Catalogo { get; }
    /// <summary>Chi trova musica nuova: la radio dei brani, i consigli della Home.</summary>
    public Discovery Consigli { get; }
    public LyricsService Testi { get; }
    public LyricsOffsetStore Scarti { get; }
    public IReadOnlyList<IPlaybackSource> SorgentiAperte { get; }

    /// <param name="http">Il client HTTP di tutta l'app (le prove gliene danno uno finto).</param>
    /// <param name="cartella">Dove tenere memorie e testi; senza, solo in memoria.</param>
    public Nucleo(HttpClient? http = null, string? cartella = null)
    {
        Identita = new ClientIdentity(Marchio.Nome, Marchio.Versione, Uri.TryCreate(Marchio.Sito, UriKind.Absolute, out var sito) ? sito : null);
        Rete = new PoliteHttpClient(new SystemHttpClient(http));
        var deezer = new DeezerCatalog(Rete, Identita);
        var paese = System.Globalization.RegionInfo.CurrentRegion.TwoLetterISORegionName;
        var itunes = new ITunesCatalog(Rete, Identita, paese.Length == 2 ? paese : "US");
        Catalogo = new CatalogRouter(deezer, itunes);
        Consigli = new Discovery(Catalogo);
        var testi = cartella is null ? null : Path.Combine(cartella, "Testi");
        Testi = new LyricsService(Rete, Identita, testi);
        Scarti = new LyricsOffsetStore(testi);
        // Le sorgenti aperte: chi ha il brano intero, per ultima l'anteprima di trenta secondi. Il lettore ci mette
        // davanti il lettore web, che nasce con lui (solo su Windows).
        SorgentiAperte = [new AudiusSource(Rete, Identita), new InternetArchiveSource(Rete, Identita), new PreviewSource(Catalogo)];
    }

    /// <summary>
    /// La cartella dei dati: %LOCALAPPDATA%\&lt;nome&gt; su Windows, ~/Library/Application Support/&lt;nome&gt; sulla build
    /// di sviluppo per il Mac. <c>PROVA_CARTELLA</c> ne sceglie un'altra, per non toccare le memorie vere.
    /// </summary>
    public static string Cartella()
    {
        if (Environment.GetEnvironmentVariable("PROVA_CARTELLA") is { Length: > 0 } prova)
        {
            Directory.CreateDirectory(prova);
            return prova;
        }
        var basi = OperatingSystem.IsWindows()
            ? Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData)
            : OperatingSystem.IsMacOS()
                ? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Library", "Application Support")
                : Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        if (string.IsNullOrEmpty(basi)) basi = Path.GetTempPath();
        var cartella = Path.Combine(basi, Marchio.Cartella);
        Directory.CreateDirectory(cartella);
        return cartella;
    }

    /// <summary>
    /// Il testo di un brano come lo disegna la vista: righe con le parole a tempo. Vuoto se non c'è a tempo.
    /// <paramref name="durata"/> è quella dell'audio che suona davvero, quando si sa: il testo va scelto per quella
    /// versione del brano, non per quella del catalogo (un'edizione più corta o più lunga ha i tempi spostati).
    /// </summary>
    public async Task<TestoCaricato> Righe(Track brano, double? durata = null)
    {
        var domanda = new LyricsQuery(brano);
        if (durata is > 0) domanda = domanda with { Duration = durata };
        var risposta = await Testi.LyricsAsync(domanda).ConfigureAwait(false);
        switch (risposta.Result)
        {
            case LyricsResult.Synced { Lyrics: var testo }:
                var righe = testo.Lines.Select((riga, posto) => new RigaATempo(posto, riga.Start, riga.End,
                    riga.Words.Select(p => new ParolaATempo(p.Text, p.Start, p.End)).ToList())).ToList();
                return new TestoCaricato(righe, null, testo.WordTimingIsReal);
            case LyricsResult.Plain { Text: var semplice }:
                return new TestoCaricato([], semplice, false);
            default:
                return new TestoCaricato([], null, false);
        }
    }
}

/// <summary>Il testo come arriva al lettore: le righe a tempo, oppure il testo semplice, e se i tempi delle parole sono veri.</summary>
public sealed record TestoCaricato(IReadOnlyList<RigaATempo> Righe, string? Semplice, bool ParoleVere);
