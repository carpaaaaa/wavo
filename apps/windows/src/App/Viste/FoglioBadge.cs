// Traduzione di apps/mac/Sources/App/Viste/FoglioBadge.swift.
using System.Globalization;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using App.Design;
using App.Stato;
using static App.Design.Pezzi;
using static App.Design.PezziSociali;
using static App.Design.Ui;

namespace App.Viste;

/// <summary>
/// La finestra dei badge, sul modello di quella di Discord: a sinistra i badge che ci sono (e, sul mio profilo, quelli
/// ancora da sbloccare), a destra il badge scelto in grande col suo dettaglio. I badge a livelli (minuti, giorni di
/// fila, curatore, host) mostrano sul mio profilo quanto manca al livello dopo e la fila dei livelli.
/// </summary>
public sealed class FoglioBadge : UserControl
{
    readonly AppModel app;
    readonly string? handle;
    readonly string? voluto;
    readonly Action? personalizza;
    readonly Action chiudi;
    Profilo? profilo;
    string? scelta;
    bool anima;

    /// <param name="handle">Di chi sono i badge; null il mio profilo.</param>
    /// <param name="voluto">Il badge da mostrare per primo: la sua chiave o il suo identificativo.</param>
    /// <param name="personalizza">«Customize your badges», solo sul mio profilo.</param>
    public FoglioBadge(AppModel app, string? handle, string? voluto, Action? personalizza, Action chiudi)
    {
        this.app = app;
        this.handle = handle;
        this.voluto = voluto;
        this.personalizza = personalizza;
        this.chiudi = chiudi;
        Width = 880; Height = 620;
        this.Fondo("Fondo");
        Lavori.Avvia(Carica);
    }

    /// <summary>Il foglio aperto dalla pagina: <c>Foglio("badge", "handle:chiave")</c>, handle vuoto per il mio profilo.</summary>
    public static FoglioBadge DaFoglio(AppModel app, Foglio foglio)
    {
        var parti = (foglio.Id ?? "").Split(':', 2);
        var handle = parti[0].Length == 0 ? null : parti[0];
        Action? personalizza = handle is null ? () =>
        {
            // il foglio del profilo si apre su «Badges», quando questa finestra è chiusa
            FoglioModificaProfilo.ProssimaScheda = FoglioModificaProfilo.Scheda.Badge;
            app.Foglio = Foglio.ModificaProfilo;
        } : null;
        return new FoglioBadge(app, handle, parti.Length > 1 ? parti[1] : null, personalizza, () => app.Foglio = null);
    }

    async Task Carica()
    {
        Profilo? letto = null;
        try { letto = await app.Servizi.Sociale.Profilo(handle); } catch { }
        await Dispatcher.UIThread.InvokeAsync(() =>
        {
            profilo = letto;
            if (profilo is { } p)
            {
                var tutti = Posseduti(p).Concat(DaSbloccare(p)).ToList();
                scelta = tutti.FirstOrDefault(b => b.Chiave == voluto)?.Chiave ?? tutti.FirstOrDefault(b => b.Id == voluto)?.Chiave
                         ?? Posseduti(p).FirstOrDefault()?.Chiave;
            }
            Anima();
            Disegna();
        });
    }

    void Seleziona(Badge badge) { scelta = badge.Chiave; Anima(); Disegna(); }

    /// <summary>Il badge scelto fa il suo movimento una volta, poi sta fermo.</summary>
    void Anima()
    {
        if (!Movimenti.Accesi) return;
        anima = true;
        var questa = scelta;
        DispatcherTimer.RunOnce(() => { if (scelta == questa) { anima = false; Disegna(); } }, TimeSpan.FromSeconds(1.6));
    }

    void Disegna()
    {
        if (profilo is not { } p) { Content = null; return; }
        var griglia = new Grid { ColumnDefinitions = new ColumnDefinitions("320,1,*") };
        griglia.Children.Add(ColonnaBadge(p));
        var filo = Filo(1, double.NaN);
        Grid.SetColumn(filo, 1);
        griglia.Children.Add(filo);
        if (Dettaglio(p) is { } d) { Grid.SetColumn(d, 2); griglia.Children.Add(d); }
        Content = griglia;
    }

    // MARK: Sinistra

    Control ColonnaBadge(Profilo p)
    {
        var mio = p.Amicizia == StatoAmicizia.Io;
        var pila = new StackPanel { Spacing = 22, Margin = new Thickness(24, 26, 24, 20) };
        var titolo = Pila(6, Testo(mio ? "Your badges" : $"{p.Nome}'s badges", 22, Peso.Extra, stretto: -0.02));
        if (mio) titolo.Children.Add(Testo("Browse your badges and discover new ones you can unlock.", 13, Peso.Medio, "Inchiostro2", righe: 3));
        pila.Children.Add(titolo);
        pila.Children.Add(Tessere(Posseduti(p), preso: true));
        if (mio && DaSbloccare(p) is { Count: > 0 } altri)
            pila.Children.Add(Pila(12, Testo("Available to unlock", 14, Peso.Grassetto), Tessere(altri, preso: false)));
        var scorre = new ScrollViewer { Content = pila, VerticalScrollBarVisibility = ScrollBarVisibility.Hidden };
        var colonna = new Grid { RowDefinitions = new RowDefinitions("*,Auto,Auto") };
        colonna.Children.Add(scorre);
        if (personalizza is not null)
        {
            var filo = Filo();
            Grid.SetRow(filo, 1);
            colonna.Children.Add(filo);
            var t = Testo("Customize your badges", 13.5, Peso.Grassetto);
            t.HorizontalAlignment = HorizontalAlignment.Center;
            t.VerticalAlignment = VerticalAlignment.Center;
            var b = Premi(new Border { Height = 42, CornerRadius = new CornerRadius(12), Child = t }.Fondo("Piano"), personalizza);
            b.Margin = new Thickness(16);
            Grid.SetRow(b, 2);
            colonna.Children.Add(b);
        }
        return new Border { Child = colonna }.Fondo("PianoVelato");
    }

    Control Tessere(IEnumerable<Badge> badge, bool preso)
    {
        var flusso = new WrapPanel { ItemSpacing = 9, LineSpacing = 9 };
        foreach (var b in badge) flusso.Children.Add(Tessera(b, preso));
        return flusso;
    }

    /// <summary>
    /// Una tessera della griglia. Quella scelta ha il bordo dell'accento; quelle da sbloccare sono spente. Angoli
    /// concentrici: tessera con raggio 14, bordo largo 2 dentro.
    /// </summary>
    Control Tessera(Badge badge, bool preso)
    {
        var scelto = badge.Chiave == scelta;
        var accento = app.Aspetto.Accento;
        var disegno = new DisegnoBadge(badge.Id, badge.Livello, 34, fermo: true, grigio: !preso)
        { Opacity = preso ? 1 : 0.45, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        var tessera = new Border
        {
            Width = 60, Height = 60, CornerRadius = new CornerRadius(14), Child = disegno,
            BorderThickness = new Thickness(scelto ? 2 : 1),
        };
        if (scelto)
        {
            tessera.Background = new SolidColorBrush(accento, 0.12);
            tessera.BorderBrush = new SolidColorBrush(accento);
        }
        else tessera.Fondo("Fondo").Colore(Border.BorderBrushProperty, "Filo");
        var b = Premi(tessera, () => Seleziona(badge), badge.Aspetto.Nome);
        Avalonia.Automation.AutomationProperties.SetName(b, preso ? badge.Descrizione() : $"{badge.Aspetto.Nome}, locked");
        return b;
    }

    // MARK: Destra

    Control? Dettaglio(Profilo p)
    {
        var mio = p.Amicizia == StatoAmicizia.Io;
        var tutti = Posseduti(p).Concat(mio ? DaSbloccare(p) : []).ToList();
        if ((tutti.FirstOrDefault(b => b.Chiave == scelta) ?? tutti.FirstOrDefault()) is not { } badge) return null;
        var preso = Posseduti(p).Any(b => b.Chiave == badge.Chiave);
        var disegno = new DisegnoBadge(badge.Id, badge.Livello, 116, fermo: !preso, grigio: !preso)
        { Opacity = preso ? 1 : 0.45, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        disegno.Attivo = anima && preso;
        var categoria = Testo(Categoria(badge.Id), 14, Peso.Semi, "Inchiostro2");
        categoria.Margin = new Thickness(0, 10, 0, 0);
        var nome = Testo(badge.Aspetto.Nome.ToUpperInvariant(), 34, Peso.Extra, stretto: -0.01, righe: 2);
        nome.TextAlignment = TextAlignment.Center;
        nome.Margin = new Thickness(30, 2, 30, 0);
        var dati = RigaDati(badge, preso, p);
        dati.Margin = new Thickness(0, 8, 0, 0);
        var tessera = TesseraDettaglio(badge, preso, p);
        tessera.Margin = new Thickness(30, 24, 30, 30);
        var colonna = new StackPanel
        {
            Children = { new Panel { Height = 170, Margin = new Thickness(0, 34, 0, 0), Children = { disegno } }, categoria, nome, dati, tessera },
        };
        foreach (var c in new Control[] { categoria, nome, dati }) c.HorizontalAlignment = HorizontalAlignment.Center;
        var scorre = new ScrollViewer { Content = colonna, VerticalScrollBarVisibility = ScrollBarVisibility.Hidden };
        var chiudiTasto = new PulsanteIcona("xmark", "Close", chiudi, 13, 30)
        { HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(14) };
        return new Panel { Children = { scorre, chiudiTasto } };
    }

    /// <summary>La riga dei dati sotto il nome: quanto ho fatto (sul mio profilo) e quando è arrivato.</summary>
    static TextBlock RigaDati(Badge badge, bool preso, Profilo p)
    {
        var pezzi = new List<string>();
        if (p.Amicizia == StatoAmicizia.Io && FamigliaBadge.Di(badge.Id) is { } famiglia && p.Avanzamento is { } progressi && famiglia.Valore(progressi) is int valore)
            pezzi.Add(famiglia.Fatto(valore));
        if (!preso) pezzi.Add("Locked");
        else if (badge.Stagione is not null && badge.Dettaglio is { } dettaglio) pezzi.Add(dettaglio);
        else if (badge.Ottenuto is { } quando) pezzi.Add("Unlocked " + quando.ToString("MMM d, yyyy", CultureInfo.GetCultureInfo("en-US")));
        return Testo(string.Join("  ·  ", pezzi), 13, Peso.Medio, "Inchiostro2").Cifre();
    }

    /// <summary>
    /// La tessera sotto: per i badge a livelli l'avanzamento (sul mio profilo), come si sale e la fila dei livelli; per
    /// gli altri cosa vuol dire e come si ottiene.
    /// </summary>
    Control TesseraDettaglio(Badge badge, bool preso, Profilo p)
    {
        var mio = p.Amicizia == StatoAmicizia.Io;
        var pila = new StackPanel { Spacing = 18 };
        if (FamigliaBadge.Di(badge.Id) is { } famiglia)
        {
            if (mio && p.Avanzamento is { } progressi && famiglia.Valore(progressi) is int valore)
            {
                pila.Children.Add(Avanzamento(famiglia, valore, p));
                pila.Children.Add(Filo());
            }
            pila.Children.Add(Testo(famiglia.ComeSalire, 14, Peso.Semi, righe: 3));
            var livelli = new Grid { ColumnSpacing = 8 };
            var colonna = 0;
            foreach (var livello in famiglia.Livelli)
            {
                livelli.ColumnDefinitions.Add(new ColumnDefinition(GridLength.Star));
                var suo = Possiede(p, livello.Id);
                var disegno = new DisegnoBadge(livello.Id, null, 36, fermo: true, grigio: !suo)
                { Opacity = suo ? 1 : 0.45, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
                var nome = Testo(new Badge(livello.Id).Aspetto.Nome, 12.5, Peso.Grassetto, righe: 2);
                var riga = Testo(RigaLivello(famiglia, livello, suo, p), 12, Peso.Medio, "Inchiostro2", righe: 2).Cifre();
                nome.TextAlignment = riga.TextAlignment = TextAlignment.Center;
                nome.HorizontalAlignment = riga.HorizontalAlignment = HorizontalAlignment.Center;
                var cella = Pila(6, new Panel { Height = 42, Children = { disegno } }, nome, riga);
                Grid.SetColumn(cella, colonna++);
                livelli.Children.Add(cella);
            }
            pila.Children.Add(livelli);
        }
        else if (preso)
        {
            // preso: cosa vuol dire, in una riga
            pila.Children.Add(Testo(badge.Aspetto.Spiegazione, 15, Peso.Grassetto, righe: 3));
        }
        else
        {
            // da sbloccare: come si fa
            pila.Children.Add(Testo("How to unlock", 15, Peso.Grassetto));
            pila.Children[0].Margin = new Thickness(0);
            pila.Spacing = 18;
            pila.Children.Add(Testo(ComeOttenerlo(badge.Id), 13.5, Peso.Medio, "Inchiostro2", righe: 4));
        }
        return new Border { Padding = new Thickness(22), CornerRadius = new CornerRadius(20), Child = pila }.Fondo("Piano");
    }

    /// <summary>
    /// Sotto ogni livello: preso, quanto manca (il prossimo, sul mio profilo) o la soglia. Quando il nome del livello è già
    /// la soglia («1,000 minutes») non la si ripete.
    /// </summary>
    static string RigaLivello(FamigliaBadge famiglia, FamigliaBadge.Livello livello, bool suo, Profilo p)
    {
        if (suo) return "Unlocked";
        var prossimo = famiglia.Livelli.FirstOrDefault(l => !Possiede(p, l.Id));
        if (p.Amicizia == StatoAmicizia.Io && prossimo?.Id == livello.Id && p.Avanzamento is { } progressi && famiglia.Valore(progressi) is int valore && livello.Soglia > valore)
            return famiglia.Manca(livello.Soglia - valore);
        return famiglia.NomeHaSoglia ? "Locked" : famiglia.SogliaTesto(livello.Soglia);
    }

    /// <summary>
    /// «Your progress»: il livello che ho, quanto manca, la barra e il livello dopo. La barra si ferma ai suoi bordi anche
    /// quando il numero è sceso dopo il badge (una serie interrotta, una playlist che perde follower).
    /// </summary>
    Control Avanzamento(FamigliaBadge famiglia, int valore, Profilo p)
    {
        var attuale = famiglia.Livelli.LastOrDefault(l => Possiede(p, l.Id));
        var prossimo = famiglia.Livelli.FirstOrDefault(l => !Possiede(p, l.Id));
        var basso = attuale?.Soglia ?? 0;
        var parte = prossimo is { } pr ? Math.Min(1, Math.Max(0, (double)(valore - basso) / Math.Max(1, pr.Soglia - basso))) : 1;
        string testo;
        if (prossimo is null) testo = "Top level reached";
        else testo = prossimo.Soglia - valore > 0 ? famiglia.Manca(prossimo.Soglia - valore) : "Unlocks with your next listen";
        var primo = new DisegnoBadge((attuale ?? famiglia.Livelli[0]).Id, null, 30, fermo: true, grigio: attuale is null)
        { Opacity = attuale is null ? 0.45 : 1, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        var barra = new Barra(parte, app.Aspetto.Accento) { Height = 7 };
        var mezzo = Pila(8, Testo(testo, 14, Peso.Grassetto).Cifre(), barra);
        mezzo.VerticalAlignment = VerticalAlignment.Center;
        var fila = FilaLarga(14, new Panel { Width = 36, Height = 36, Children = { primo } }, mezzo.Allarga(),
            prossimo is null ? null : new Panel { Width = 36, Height = 36, Children = { new DisegnoBadge(prossimo.Id, null, 30, fermo: true) { HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center } } });
        return Pila(14, Testo("Your progress", 15, Peso.Grassetto), fila);
    }

    /// <summary>La barra dell'avanzamento: la pista d'inchiostro al 10%, la parte fatta nell'accento.</summary>
    sealed class Barra(double parte, Color accento) : Control
    {
        public override void Render(DrawingContext context)
        {
            var h = Bounds.Height;
            context.DrawRectangle(this.Pennello("Velo10"), null, new RoundedRect(new Rect(Bounds.Size), h / 2));
            context.DrawRectangle(new SolidColorBrush(accento), null, new RoundedRect(new Rect(0, 0, Math.Max(8, Bounds.Width * parte), h), h / 2));
        }
    }

    // MARK: Dati

    /// <summary>Tutti i badge della persona; se il server non manda l'elenco intero, quelli in vista.</summary>
    public static IReadOnlyList<Badge> Posseduti(Profilo p) => p.BadgeOttenuti.Count == 0 ? p.Badge : p.BadgeOttenuti;

    /// <summary>
    /// Vero se la persona ha il badge; nelle famiglie a livelli anche se ne ha uno più alto (chi ha 10k minuti ha passato
    /// anche i 1k, pure se l'elenco non lo dice).
    /// </summary>
    public static bool Possiede(Profilo p, string id)
    {
        var presi = Posseduti(p);
        if (presi.Any(b => b.Id == id)) return true;
        if (FamigliaBadge.Di(id) is not { } famiglia) return false;
        var posto = famiglia.Livelli.ToList().FindIndex(l => l.Id == id);
        return posto >= 0 && famiglia.Livelli.Skip(posto + 1).Any(l => presi.Any(b => b.Id == l.Id));
    }

    /// <summary>
    /// I badge che si possono ancora guadagnare, nell'ordine del catalogo. Quelli dati a mano (fondatore, amici del
    /// fondatore, chi contribuisce) e i primi cento non si sbloccano.
    /// </summary>
    public static IReadOnlyList<Badge> DaSbloccare(Profilo p)
    {
        string[] sbloccabili = ["supporter", "member", "season_champion", "season_podium", "season_top10", "minutes_1k", "minutes_10k",
                                "minutes_100k", "streak_7", "streak_30", "streak_100", "curator", "curator_100", "curator_1k", "host", "mover"];
        return sbloccabili.Where(id => !Possiede(p, id)).Select(id => new Badge(id, Livello: id == "member" ? 1 : null)).ToList();
    }

    public static string Categoria(string id) => id switch
    {
        "founder" or "founder_friend" or "early_supporter" => "Early days",
        "supporter" or "member" or "contributor" => "Support",
        "season_champion" or "season_podium" or "season_top10" => "Seasons",
        "minutes_1k" or "minutes_10k" or "minutes_100k" => "Listening time",
        "streak_7" or "streak_30" or "streak_100" => "Streaks",
        "curator" or "curator_100" or "curator_1k" => "Playlists",
        _ => "Community",
    };

    public static string ComeOttenerlo(string id) => id switch
    {
        "founder" => "Given to the person who started the app.",
        "founder_friend" => "Given by the founder to a few friends. It unlocks every profile perk and public rooms.",
        "early_supporter" => "For the first 100 people who joined.",
        "supporter" => "Buy the project a coffee to support it.",
        "member" => "Support the project every month. Higher tiers give more.",
        "contributor" => "Help build the app: code, design or translations.",
        "season_champion" => "Finish a month first on the leaderboard.",
        "season_podium" => "Finish a month in the top three of the leaderboard.",
        "season_top10" => "Finish a month in the top ten of the leaderboard.",
        "mover" => "Bring your library from another app.",
        _ => "",
    };
}

/// <summary>Una famiglia di badge a livelli: i livelli in ordine con la soglia, il numero che li fa salire e le parole per dirlo.</summary>
public sealed class FamigliaBadge
{
    public sealed record Livello(string Id, int Soglia);

    public required IReadOnlyList<Livello> Livelli { get; init; }
    /// <summary>Vero quando i nomi dei livelli sono già le soglie («7 days in a row»).</summary>
    public bool NomeHaSoglia { get; init; }
    public required string ComeSalire { get; init; }
    /// <summary>Il numero che conta, se il server lo manda.</summary>
    public required Func<Profilo.Progressi, int?> Valore { get; init; }
    /// <summary>«14,820 minutes listened»</summary>
    public required Func<int, string> Fatto { get; init; }
    /// <summary>«5,180 more minutes»</summary>
    public required Func<int, string> Manca { get; init; }
    /// <summary>La soglia sotto un livello non ancora preso: «100,000 minutes»</summary>
    public required Func<int, string> SogliaTesto { get; init; }

    static string N(int n) => n.Migliaia();

    public static FamigliaBadge? Di(string id) =>
        id.StartsWith("minutes_") ? Minuti : id.StartsWith("streak_") ? Serie : id.StartsWith("curator") ? Curatore : id == "host" ? Host : null;

    public static readonly FamigliaBadge Minuti = new()
    {
        Livelli = [new("minutes_1k", 1_000), new("minutes_10k", 10_000), new("minutes_100k", 100_000)], NomeHaSoglia = true,
        ComeSalire = "Every minute you listen counts toward the next level.",
        Valore = p => p.Minuti,
        Fatto = n => $"{N(n)} {(n == 1 ? "minute" : "minutes")} listened",
        Manca = n => $"{N(n)} more {(n == 1 ? "minute" : "minutes")}",
        SogliaTesto = n => $"{N(n)} minutes",
    };

    public static readonly FamigliaBadge Serie = new()
    {
        Livelli = [new("streak_7", 7), new("streak_30", 30), new("streak_100", 100)], NomeHaSoglia = true,
        ComeSalire = "Listen at least 10 minutes a day to keep your streak going. Missing a day starts it over.",
        Valore = p => p.Serie,
        Fatto = n => $"{N(n)} {(n == 1 ? "day" : "days")} in a row",
        Manca = n => $"{N(n)} more {(n == 1 ? "day" : "days")}",
        SogliaTesto = n => $"{N(n)} days",
    };

    public static readonly FamigliaBadge Curatore = new()
    {
        Livelli = [new("curator", 10), new("curator_100", 100), new("curator_1k", 1_000)],
        ComeSalire = "Make a public playlist people want to follow. Your most followed one counts.",
        Valore = p => p.Follower,
        Fatto = n => $"{N(n)} {(n == 1 ? "follower" : "followers")} on your top playlist",
        Manca = n => $"{N(n)} more {(n == 1 ? "follower" : "followers")}",
        SogliaTesto = n => $"{N(n)} followers",
    };

    public static readonly FamigliaBadge Host = new()
    {
        Livelli = [new("host", 10)],
        ComeSalire = "Host jams where at least 3 people join.",
        Valore = p => p.Stanze,
        Fatto = n => $"{N(n)} {(n == 1 ? "jam" : "jams")} hosted",
        Manca = n => $"{N(n)} more {(n == 1 ? "jam" : "jams")}",
        SogliaTesto = n => $"{N(n)} jams",
    };
}
