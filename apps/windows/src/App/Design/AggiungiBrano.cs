// Traduzione di apps/mac/Sources/App/Viste/AggiungiBrano.swift. Mettere un brano da qualche parte: in una playlist
// (col selettore) o in coda. Gli stessi tasti stanno nella barra del lettore, sulle righe dei brani, sulle schede della
// Home e nella coda. La conferma è dove si è premuto: per un attimo la spunta al posto dell'icona, poi l'icona torna.
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Shapes;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using App.Stato;
using App.Viste;
using PlayerModels;
using static App.Design.Ui;

namespace App.Design;

/// <summary>
/// Un tasto d'icona come <see cref="PulsanteIcona"/>, che per un attimo cambia l'icona con la spunta (o col segno
/// d'errore, e il perché nel suggerimento). Sopra una copertina: un tondo scuro e il segno bianco.
/// </summary>
public class TastoConEsito : Button
{
    readonly string nome, etichetta, colore;
    readonly bool suCopertina;
    readonly Icona simbolo;
    readonly Border fondo;
    bool sopra;
    int giro;
    bool visibile = true;

    /// <summary>Vero mentre si vede la spunta o l'errore: il tasto resta in vista anche fuori dalla riga.</summary>
    public bool ConEsito { get; private set; }

    public TastoConEsito(string nome, string etichetta, Action azione, double misura = 14, double lato = 28, string colore = "Inchiostro2", bool suCopertina = false)
    {
        this.nome = nome; this.etichetta = etichetta; this.colore = colore; this.suCopertina = suCopertina;
        simbolo = new Icona { Nome = nome, Misura = misura, Peso = PesoIcona.Medio }.Morbido().ColoreIconaMorbido();
        fondo = new Border { Width = lato, Height = lato, CornerRadius = new CornerRadius(lato / 2), Background = Brushes.Transparent, Child = simbolo }.FondoMorbido();
        Content = fondo;
        // compare e scompare con la riga sotto il puntatore: in dissolvenza, non di colpo
        this.Morbido();
        Click += (_, _) => azione();
        Avalonia.Automation.AutomationProperties.SetName(this, etichetta);
        ToolTip.SetTip(this, etichetta);
        PointerEntered += (_, _) => { sopra = true; Aspetto(); };
        PointerExited += (_, _) => { sopra = false; Aspetto(); };
        Aspetto();
    }

    /// <summary>Falso finché la riga non è sotto il puntatore: il posto resta, il tasto no. La spunta si vede comunque.</summary>
    public bool Visibile
    {
        get => visibile;
        set { visibile = value; Opacity = value || ConEsito ? 1 : 0; }
    }

    /// <summary>La spunta per un attimo; con un perché, il segno d'errore per tre secondi e il perché nel suggerimento.</summary>
    public void Mostra(string? errore = null)
    {
        var questo = ++giro;
        ConEsito = true;
        simbolo.Nome = errore is null ? "checkmark" : "exclamationmark.circle";
        simbolo.Peso = errore is null ? PesoIcona.Semi : PesoIcona.Medio;
        ToolTip.SetTip(this, errore ?? etichetta);
        Aspetto();
        Opacity = 1;
        DispatcherTimer.RunOnce(() =>
        {
            if (giro != questo) return;
            ConEsito = false;
            simbolo.Nome = nome;
            simbolo.Peso = PesoIcona.Medio;
            ToolTip.SetTip(this, etichetta);
            Aspetto();
            Opacity = visibile ? 1 : 0;
        }, TimeSpan.FromSeconds(errore is null ? 1.4 : 3));
    }

    void Aspetto()
    {
        var fatto = ConEsito && simbolo.Nome == "checkmark";
        if (suCopertina)
        {
            simbolo.SetValue(Icona.ColoreProperty, Brushes.White);
            fondo.Background = new SolidColorBrush(Tema.Colore(0x0A0A0C, sopra ? 0.88 : 0.78));
            simbolo.Opacity = 1;
        }
        else
        {
            simbolo.Colore(Icona.ColoreProperty, fatto ? "AccentoTesto" : colore);
            simbolo.Opacity = sopra ? 1 : 0.86;
        }
    }
}

/// <summary>«Add to queue»: il brano va in coda, dopo quello in corso e dopo quelli messi in coda prima (in una jam, nella coda della stanza).</summary>
public sealed class PulsanteCoda : TastoConEsito
{
    public PulsanteCoda(AppModel app, Track brano, double misura = 13, double lato = 28, bool suCopertina = false)
        : base("text.line.last.and.arrowtriangle.forward", "Add to queue", () => { }, misura, lato, suCopertina: suCopertina)
    {
        Click += (_, _) =>
        {
            app.Lettore.Accoda(brano);
            // in una jam la spunta dice che la richiesta è partita: se accettarla lo decide la stanza
            Mostra();
        };
    }
}

/// <summary>
/// «Add to playlist»: apre sopra (o sotto) di sé il selettore delle playlist. Scelta una, il selettore si chiude e il
/// brano entra; al posto dell'icona, per un attimo, la spunta.
/// </summary>
public sealed class PulsantePlaylist : TastoConEsito
{
    readonly Flyout finestrella;

    /// <summary>Vero mentre il selettore è aperto: la riga resta accesa, il tasto non sparisce sotto il puntatore.</summary>
    public bool Aperto => finestrella.IsOpen;
    public event Action<bool>? ApertoCambiato;

    public PulsantePlaylist(AppModel app, Track brano, double misura = 13, double lato = 28, bool suCopertina = false, bool sopraIlTasto = false)
        : base("text.badge.plus", "Add to playlist", () => { }, misura, lato, suCopertina: suCopertina)
    {
        finestrella = new Flyout { Placement = sopraIlTasto ? PlacementMode.Top : PlacementMode.Bottom };
        finestrella.Opened += (_, _) => { Opacity = 1; ApertoCambiato?.Invoke(true); };
        finestrella.Closed += (_, _) => { Visibile = Visibile; ApertoCambiato?.Invoke(false); };
        Click += (_, _) =>
        {
            if (finestrella.IsOpen) { finestrella.Hide(); return; }
            finestrella.Content = new SceltaPlaylist(app, brano, lista => Aggiungi(app, brano, lista), () =>
            {
                finestrella.Hide();
                app.Foglio = Foglio.NuovaPlaylistCon(brano);
            });
            finestrella.ShowAt(this);
        };
    }

    async void Aggiungi(AppModel app, Track brano, Raccolta lista)
    {
        finestrella.Hide();
        try
        {
            await app.Scaffale.AggiungiAdesso([brano], lista.Id);
            Mostra();
        }
        catch (Exception e) { Mostra(e is Avviso a ? a.Testo : "Couldn't add it. Try again"); }
    }
}

/// <summary>
/// Il selettore: in cima il posto per una playlist nuova con questo brano, poi le playlist in cui posso mettere brani
/// (le mie e quelle a più mani di cui sono collaboratore), con copertina e nome. Dove il brano c'è già, la spunta: quella
/// riga non lo aggiunge una seconda volta.
/// </summary>
public sealed class SceltaPlaylist : UserControl
{
    const double AltoRiga = 44, Spazio = 2;
    /// <summary>Quante righe si vedono prima di scorrere: mezza in più dice che sotto ce ne sono altre.</summary>
    const double RigheInVista = 6.5;
    /// <summary>Da quante playlist in su compare il campo per cercarne una.</summary>
    const int ConRicerca = 8;

    readonly AppModel app;
    readonly Track brano;
    readonly Action<Raccolta> scegli;
    readonly Action nuova;
    readonly StackPanel elenco = new() { Spacing = Spazio };
    readonly ScrollViewer scorre = new() { VerticalScrollBarVisibility = Avalonia.Controls.Primitives.ScrollBarVisibility.Hidden };
    readonly ContentControl ricerca = new();
    string cercato = "";
    bool letta;

    public SceltaPlaylist(AppModel app, Track brano, Action<Raccolta> scegli, Action nuova)
    {
        this.app = app; this.brano = brano; this.scegli = scegli; this.nuova = nuova;
        Width = 300;
        Padding = new Thickness(0);
        scorre.Content = elenco;
        var testa = Pila(1, Testo("Add to playlist", 14, Peso.Grassetto), Testo(brano.Title, 12, Peso.Regolare, "Inchiostro2"));
        testa.Margin = new Thickness(4, 0);
        Content = Pila(10, testa, ricerca, scorre);
        Disegna();
        Lavori.Avvia(async () =>
        {
            await app.Scaffale.Rileggi();
            await Dispatcher.UIThread.InvokeAsync(() => { letta = true; Disegna(); });
        });
    }

    void Disegna()
    {
        var tutte = app.Scaffale.Modificabili(app.Servizi.Account.Account?.Id);
        if (tutte.Count >= ConRicerca && ricerca.Content is null)
            ricerca.Content = new Campo("Find a playlist", cercato, t => { cercato = t; Disegna(); }, icona: "magnifyingglass", altezza: 32);
        var testo = cercato.Trim();
        var liste = testo.Length == 0 ? tutte : tutte.Where(l => l.Titolo.Contains(testo, StringComparison.CurrentCultureIgnoreCase)).ToList();
        elenco.Children.Clear();
        if (testo.Length == 0) elenco.Children.Add(RigaNuova());
        if (tutte.Count == 0 && !letta)
            elenco.Children.Add(new Panel { Height = AltoRiga, Children = { new Rotella("Inchiostro3") { HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center } } });
        else if (liste.Count == 0 && testo.Length > 0)
        {
            var t = Testo($"No playlist called “{testo}”", 12, Peso.Regolare, "Inchiostro2");
            t.Margin = new Thickness(4, 0);
            elenco.Children.Add(new Panel { Height = AltoRiga, Children = { t.Allinea(v: VerticalAlignment.Center) } });
        }
        else foreach (var lista in liste) elenco.Children.Add(Riga(lista, Scaffale.Contiene(brano, lista)));
        var righe = elenco.Children.Count;
        scorre.MaxHeight = RigheInVista * (AltoRiga + Spazio);
        scorre.Height = Math.Min(righe * (AltoRiga + Spazio) - Spazio, scorre.MaxHeight);
    }

    /// <summary>Una playlist nel selettore. La copertina ha raggio 6: sta a 4 dal bordo di una riga di raggio 10.</summary>
    Control Riga(Raccolta lista, bool presente)
    {
        var figura = new Panel { Width = 36, Height = 36, VerticalAlignment = VerticalAlignment.Center };
        figura.Children.Add(new Copertina(app.Rete, lista.Figura?.Ridotta(250), 6, pixel: 120));
        if (lista.Figura is null)
            figura.Children.Add(new Icona { Nome = "music.note", Misura = 13, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center }
                .Colore(Icona.ColoreProperty, "Inchiostro3"));
        var titoli = Pila(1, Testo(lista.Titolo, 13, Peso.Semi));
        // quelle a più mani degli altri: di chi sono
        var chi = lista.Proprietario?.Nome ?? lista.Sottotitolo;
        if (!lista.Mia && chi.Length > 0) titoli.Children.Add(Testo($"By {chi}", 12, Peso.Regolare, "Inchiostro2"));
        titoli.VerticalAlignment = VerticalAlignment.Center;
        Control? spunta = presente
            ? new Icona { Nome = "checkmark", Misura = 12, Peso = PesoIcona.Semi, Margin = new Thickness(0, 0, 6, 0), VerticalAlignment = VerticalAlignment.Center }
                .Colore(Icona.ColoreProperty, "AccentoTesto")
            : null;
        var fila = FilaLarga(10, figura, titoli.Allarga(), spunta);
        return RigaPremibile(fila, presente ? null : () => scegli(lista), presente ? "Already in this playlist" : $"Add to {lista.Titolo}", lista.Titolo);
    }

    /// <summary>La prima riga: un posto tratteggiato, come la tessera «New playlist» della Libreria.</summary>
    Control RigaNuova()
    {
        var tratteggio = new Rectangle { Width = 36, Height = 36, RadiusX = 6, RadiusY = 6, StrokeThickness = 1, StrokeDashArray = [4, 3], Opacity = 0.7 }
            .Colore(Shape.StrokeProperty, "Inchiostro3");
        var piu = new Icona { Nome = "plus", Misura = 13, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center }
            .Colore(Icona.ColoreProperty, "Inchiostro2");
        var figura = new Panel { Width = 36, Height = 36, VerticalAlignment = VerticalAlignment.Center, Children = { tratteggio, piu } };
        var t = Testo("New playlist", 13, Peso.Semi);
        t.VerticalAlignment = VerticalAlignment.Center;
        return RigaPremibile(FilaLarga(10, figura, t.Allarga()), nuova, "New playlist with this song", "New playlist with this song");
    }

    static Control RigaPremibile(Control contenuto, Action? azione, string suggerimento, string nome)
    {
        var fondo = new Border { Height = AltoRiga, Padding = new Thickness(4), CornerRadius = new CornerRadius(10), Background = Brushes.Transparent, Child = contenuto }.FondoMorbido();
        var b = Premi(fondo, () => azione?.Invoke(), nome);
        b.RenderTransform = null;
        b.HorizontalAlignment = HorizontalAlignment.Stretch;
        ToolTip.SetTip(b, suggerimento);
        if (azione is not null)
        {
            b.PointerEntered += (_, _) => fondo.Fondo("Velo8");
            b.PointerExited += (_, _) => fondo.Background = Brushes.Transparent;
        }
        return b;
    }
}

/// <summary>
/// Le voci del menu di un brano, uguali sulle righe e sulle schede: ascoltare, metterlo in coda o in una playlist, il
/// cuore, una radio che parte da lì, andare al disco o all'artista. Le playlist si leggono quando il menu si apre: così
/// la spunta è aggiornata. Se la riga è fra più brani scelti, il menu vale per tutti (<see cref="MenuBrani"/>).
/// </summary>
public static class MenuBrano
{
    public static ContextMenu Nuovo(AppModel app, Track brano, Action suona, Action? togli = null, SelezioneBrani? selezione = null, string? chi = null)
    {
        var menu = new ContextMenu();
        void Prepara()
        {
            if (selezione is not null && selezione.Vale(chi ?? brano.Key)) MenuBrani.Riempi(menu, app, selezione);
            else Riempi(menu, app, brano, suona, togli);
        }
        menu.Opening += (_, _) => Prepara();
        Prepara();
        return menu;
    }

    static void Riempi(ContextMenu menu, AppModel app, Track brano, Action suona, Action? togli)
    {
        MenuItem Voce(string testo, Action azione, bool attiva = true)
        {
            var v = new MenuItem { Header = testo, IsEnabled = attiva };
            v.Click += (_, _) => azione();
            return v;
        }
        var aggiungi = new MenuItem { Header = "Add to playlist" };
        var liste = app.Scaffale.Modificabili(app.Servizi.Account.Account?.Id);
        foreach (var lista in liste)
        {
            // c'è già: segnata, e non si aggiunge una seconda volta
            if (Scaffale.Contiene(brano, lista)) aggiungi.Items.Add(new MenuItem { Header = $"{lista.Titolo}  ✓", IsEnabled = false });
            else aggiungi.Items.Add(Voce(lista.Titolo, () => app.Scaffale.Aggiungi([brano], lista.Id)));
        }
        if (liste.Count > 0) aggiungi.Items.Add(new Separator());
        // la stessa playlist nuova del selettore: nasce con dentro questo brano
        aggiungi.Items.Add(Voce("New playlist…", () => app.Foglio = Foglio.NuovaPlaylistCon(brano)));
        var piace = app.Lettore.Preferiti.Contains(brano.Key);
        menu.Items.Clear();
        menu.Items.Add(Voce("Play", suona));
        menu.Items.Add(Voce("Play next", () => app.Lettore.RiproduciDopo(brano)));
        menu.Items.Add(Voce("Add to queue", () => app.Lettore.Accoda(brano)));
        menu.Items.Add(aggiungi);
        menu.Items.Add(new Separator());
        menu.Items.Add(Voce(piace ? "Unlike" : "Like", () => app.Scaffale.AlternaPreferito(brano)));
        menu.Items.Add(new Separator());
        // in una jam la coda è della stanza: la radio no
        if (app.Servizi.Jam.Stato is null) menu.Items.Add(Voce("Play radio", () => app.SuonaRadio(brano)));
        menu.Items.Add(Voce("Go to album", () => { if (brano.Album?.Id is { } id) app.Vai(Pagina.Album(id)); }, brano.Album?.Id is not null));
        menu.Items.Add(Voce("Go to artist", () => { if (brano.Artists.FirstOrDefault()?.Id is { } id) app.Vai(Pagina.Artista(id)); }, brano.Artists.FirstOrDefault()?.Id is not null));
        if (togli is not null)
        {
            menu.Items.Add(new Separator());
            menu.Items.Add(Voce("Remove from playlist", togli));
        }
    }
}
