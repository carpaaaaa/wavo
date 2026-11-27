// Traduzione di apps/mac/Sources/App/Stato/Dimostrazione.swift.
using PlayerModels;

namespace App.Stato;

/// <summary>
/// Dati di prova per vedere l'interfaccia piena finché account e amici veri non sono collegati: le classifiche del
/// catalogo per copertine e titoli, persone inventate per il resto. Da togliere quando ogni pagina legge dai servizi veri.
/// </summary>
public static class Dimostrazione
{
    public static async Task Carica(AppModel app)
    {
        // Copertine e titoli vengono dalle classifiche del catalogo vero.
        var classifiche = await app.Servizi.Scoperta.Charts();
        var tracce = classifiche?.Tracks ?? [];
        var album = classifiche?.Albums ?? [];

        app.PerTe = tracce;
        app.Riprendi = album.Take(6).ToList();
        string[] nomi = ["notti in tangenziale", "buonumore", "da corsa", "rap ita", "chitarre", "piano piano", "compiti", "estate 26"];
        app.Playlist = nomi.Zip(album.Skip(2)).Select(z => new PlaylistBreve(z.First, z.First, z.Second.Artwork)).ToList();
        // Persone, profilo e amici vengono dal mondo di prova, che riusa le stesse classifiche.
        app.Servizi.Mondo?.Usa(tracce, album);
        try { app.Amici = await app.Servizi.Sociale.AmiciInAscolto(); } catch (Exception) { app.Amici = []; }
        try { app.Profilo = await app.Servizi.Sociale.Profilo(null); } catch (Exception) { app.Profilo = null; }
    }

    /// <summary>Versi inventati, con il tempo di ogni parola stimato dalle sillabe: solo per provare il movimento.</summary>
    public static IReadOnlyList<RigaATempo> Versi()
    {
        string[] testo = ["Scendo piano lungo il viale", "le finestre accese a metà", "ogni passo tiene il tempo", "di una radio che non sa",
                          "Resta ancora un altro giro", "finché il disco non si ferma", "c'è una luce sopra il mare", "che somiglia a casa mia",
                          "Scendo piano, non mi volto", "la città respira piano"];
        var orologio = 1.2;
        var righe = new List<RigaATempo>();
        for (var posto = 0; posto < testo.Length; posto++)
        {
            var parole = testo[posto].Split(' ');
            var pesi = parole.Select(p => Math.Max(1.0, p.ToLowerInvariant().Count(c => "aeiouàèéìòù".Contains(c)))).ToArray();
            var totale = pesi.Sum();
            var durata = Math.Min(3.4, totale * 0.27 + 0.3);
            var t = orologio;
            var a = new List<ParolaATempo>();
            for (var i = 0; i < parole.Length; i++)
            {
                var d = durata * pesi[i] / totale;
                a.Add(new ParolaATempo(parole[i], t, t + d));
                t += d;
            }
            righe.Add(new RigaATempo(posto, orologio, t, a));
            orologio = t + (posto % 4 == 3 ? 1.5 : 0.5);
        }
        return righe;
    }

    /// <summary>Le versioni di prova del pannello «Other versions» (sul Mac con <c>PROVA_VERSIONI=1</c>).</summary>
    public static readonly IReadOnlyList<VersioneWeb> Versioni =
    [
        new("AAAAAAAAAAA", "Gxldchainnn", "Radical", 132_000),
        new("BBBBBBBBBBB", "YOUNG RADICAL - GXLDCHAINNN [INSTRUMENTAL]", "prometazina"),
        new("CCCCCCCCCCC", "Radical - Gxldchainnn {slowed + reverb}", "Frank"),
    ];
}
