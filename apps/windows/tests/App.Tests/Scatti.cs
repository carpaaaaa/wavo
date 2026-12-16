using Avalonia;
using Avalonia.Headless;
using Avalonia.Headless.XUnit;
using Avalonia.Media.Imaging;
using Avalonia.Threading;
using Avalonia.Controls;
using App.Design;
using App.Stato;
using App.Viste;
using Genre = PlayerCore.Genre;

namespace App.Tests;

/// <summary>
/// Gli scatti delle pagine, come <c>SCATTO</c> dell'app Mac: la finestra a 1280x800 col mondo di prova, disegnata a
/// doppia densità (2560x1600, come gli scatti del Mac) e salvata fuori dal progetto. Il tempo è fermo: il brano in
/// corso è il primo delle classifiche, a 4,6 secondi, e il saluto è quello della sera.
/// </summary>
public class Scatti
{
    public static string Cartella => Environment.GetEnvironmentVariable("SCATTI_CARTELLA") ?? Path.Combine(Registrazioni.Cache(), "scatti", "win");

    static readonly DateTimeOffset Fermo = new(2026, 11, 27, 21, 0, 0, TimeSpan.FromHours(1));

    /// <summary>Prepara una finestra come la prepara <c>Scatto.esegui</c> del Mac, e la porta alla vista chiesta.</summary>
    public static (Finestra Finestra, AppModel App) Prepara(string vista, bool scuro, Func<AppModel, Task>? variante = null)
    {
        Barre.Orologio = () => 1.3;
        // i movimenti dei profili fermi, nella posa di riposo: come il Mac a fine movimento
        Movimenti.Accesi = false;
        VistaHome.Ora = () => Fermo.DateTime;
        var app = new AppModel(new Rete(new HttpClient(new Registrazioni())));
        app.Lettore.Adesso = () => Fermo;
        app.Aspetto.ModoTema = scuro ? Aspetto.Modo.Scuro : Aspetto.Modo.Chiaro;
        app.Aspetto.Applica();
        var finestra = new Finestra(app) { Width = 1280, Height = 800 };
        finestra.Show();
        Aspetta(() => Dimostrazione.Carica(app));
        if (app.PerTe.Count > 0) app.Lettore.Suona(app.PerTe[0], app.PerTe);
        app.Lettore.Cerca(4.6);
        if (variante is not null) Aspetta(() => variante(app));
        var parti = vista.Split(':', 2);
        var argomento = parti.Length > 1 ? parti[1] : "";
        switch (parti[0])
        {
            case "testo": app.TestoAperto = true; break;
            case "suono":
                app.Vai(Pagina.Suono);
                if (app.Suono.Curve.FirstOrDefault(c => c.Id == "electronic") is { } curva) app.Suono.Applica(curva);
                break;
            case "cerca": app.Ricerca = argomento; app.Vai(Pagina.Cerca); break;
            case "libreria": app.Vai(Pagina.Libreria); break;
            case "profilo": app.Vai(Pagina.Profilo); break;
            case "amici": app.Vai(Pagina.Amici); break;
            case "stazioni": app.Vai(Pagina.Stazioni); break;
            case "impostazioni": app.Vai(Pagina.Impostazioni); break;
            case "sceltaHandle":
                // la pagina del primo @nome, come la vede chi è appena entrato con Google o Discord
                if (app.Servizi.Account is ProvaAccount prova && prova.Account is { } conto)
                    prova.Account = conto with { ScegliHandle = true, Handle = "user_k3m9x2qp7a4b" };
                break;
            case "classifica": app.Vai(Pagina.Classifica); break;
            case "persona": app.Vai(Pagina.Persona(argomento)); break;
            case "playlist": app.Vai(Pagina.Playlist(argomento)); break;
            case "album": app.Vai(Pagina.Album(argomento)); break;
            case "artista": app.Vai(Pagina.Artista(argomento)); break;
            case "genere":
                var pezzi = argomento.Split(':', 2);
                app.Vai(Pagina.DelGenere(new Genre(int.Parse(pezzi[0]), pezzi.Length > 1 ? pezzi[1] : "Genre")));
                break;
            case "radio":
                // la radio del brano in corso, coi brani di prova al posto del catalogo
                app.TrovaRadio ??= (seme, quanti) => Task.FromResult<IReadOnlyList<PlayerModels.Track>>(app.PerTe.Where(b => b.Key != seme.Key).Take(quanti).ToList());
                if (app.Lettore.Corrente is { } corrente) app.Vai(Pagina.Radio(corrente));
                break;
            case "pannello":
                app.Pannello = argomento switch { "jam" => Pannello.Jam, "versioni" => Pannello.Versioni, _ => Pannello.Coda };
                if (argomento == "versioni") app.Lettore.ProvaAnteprima();
                break;
        }
        Aspetta();
        return (finestra, app);
    }

    /// <summary>
    /// Un foglio disegnato da solo al centro, come <c>SCATTO_VISTA=foglio:…</c> del Mac: fondo dell'app, la scheda con
    /// angoli di 16 e un filo. <c>argomento</c> come sul Mac: <c>modificaProfilo</c>, <c>nuovaPlaylist</c>,
    /// <c>playlist:&lt;id&gt;</c>, <c>badge</c>, <c>badge:&lt;handle&gt;</c>.
    /// </summary>
    public static (Window Finestra, AppModel App) PreparaFoglio(string argomento, bool scuro, Func<AppModel, Task>? variante = null, string? badgeScelto = null)
    {
        var (sotto, app) = Prepara("home", scuro, variante);
        sotto.Close();
        var parti = argomento.Split(':', 2);
        var foglio = parti[0] switch
        {
            "modificaProfilo" => Foglio.ModificaProfilo,
            "nuovaPlaylist" => Foglio.NuovaPlaylist,
            "playlist" => Foglio.ModificaPlaylist(parti[1]),
            "badge" => new Foglio("badge", $"{(parti.Length > 1 ? parti[1] : "")}:{badgeScelto}"),
            _ => Foglio.Importa,
        };
        var contenuto = new Avalonia.Controls.Border
        {
            Child = new Avalonia.Controls.Border { CornerRadius = new Avalonia.CornerRadius(15), ClipToBounds = true, Child = Fogli.Per(app, foglio) },
            CornerRadius = new Avalonia.CornerRadius(16), BorderThickness = new Avalonia.Thickness(1),
            HorizontalAlignment = Avalonia.Layout.HorizontalAlignment.Center, VerticalAlignment = Avalonia.Layout.VerticalAlignment.Center,
        }.Fondo("Fondo").Colore(Avalonia.Controls.Border.BorderBrushProperty, "Filo");
        var finestra = new Window { Width = 1280, Height = 800, Content = contenuto, RequestedThemeVariant = app.Aspetto.Variante, FontFamily = Tema.Jakarta };
        finestra.Colore(Window.BackgroundProperty, "Fondo");
        finestra.Show();
        Aspetta();
        return (finestra, app);
    }

    /// <summary>Fa girare l'interfaccia finché non c'è più niente in arrivo (letture, immagini, ridisegni).</summary>
    public static void Aspetta(Func<Task>? prima = null)
    {
        if (prima is not null) Lavori.Avvia(prima);
        var fermi = 0;
        var limite = DateTime.UtcNow.AddSeconds(30);
        while (fermi < 8 && DateTime.UtcNow < limite)
        {
            Dispatcher.UIThread.RunJobs();
            AvaloniaHeadlessPlatform.ForceRenderTimerTick();
            fermi = Lavori.InCorso == 0 ? fermi + 1 : 0;
            Thread.Sleep(15);
        }
        Dispatcher.UIThread.RunJobs();
        AvaloniaHeadlessPlatform.ForceRenderTimerTick();
    }

    /// <summary>La finestra disegnata a doppia densità, come gli scatti Retina del Mac.</summary>
    public static string Salva(Window finestra, string nome)
    {
        Directory.CreateDirectory(Cartella);
        var percorso = Path.Combine(Cartella, nome + ".png");
        using var immagine = new RenderTargetBitmap(new PixelSize(2560, 1600), new Vector(192, 192));
        immagine.Render(finestra);
        immagine.Save(percorso);
        // `SCATTI_1X=1`: anche il fotogramma vero del compositore, a densità semplice (per confrontare ombre ed effetti)
        if (Environment.GetEnvironmentVariable("SCATTI_1X") == "1")
            finestra.CaptureRenderedFrame()?.Save(Path.Combine(Cartella, nome + "-1x.png"));
        return percorso;
    }

    [AvaloniaTheory]
    [InlineData("home", "home")]
    [InlineData("cerca", "cerca:tame impala")]
    [InlineData("libreria", "libreria")]
    [InlineData("playlist", "playlist:buonumore")]
    [InlineData("album", "album:10709540")]
    [InlineData("artista", "artista:134790")]
    [InlineData("genere", "genere:132:Pop")]
    [InlineData("radio", "radio")]
    [InlineData("stazioni", "stazioni")]
    [InlineData("testo", "testo")]
    [InlineData("suono", "suono")]
    [InlineData("coda", "pannello:coda")]
    [InlineData("versioni", "pannello:versioni")]
    public void Disegna(string nome, string vista)
    {
        // `SCATTI_SOLO=home,testo` rifà solo quelle pagine
        if (Environment.GetEnvironmentVariable("SCATTI_SOLO") is { Length: > 0 } solo && !solo.Split(',').Contains(nome)) return;
        foreach (var scuro in new[] { false, true })
        {
            var (finestra, _) = Prepara(vista, scuro);
            var percorso = Salva(finestra, $"{nome}-{(scuro ? "scuro" : "chiaro")}");
            finestra.Close();
            Assert.True(new FileInfo(percorso).Length > 10_000);
        }
    }
}
