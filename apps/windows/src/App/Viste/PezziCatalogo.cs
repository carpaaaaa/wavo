// I pezzi che le pagine di catalogo e libreria hanno in comune: apps/mac/Sources/App/Viste/PezziCatalogo.swift e i
// pezzi della Home in VistaHome.swift (schede, carosello, tessere dei generi).
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Track = PlayerModels.Track;
using Avalonia.Layout;
using Avalonia.Media;
using App.Design;
using App.Stato;
using PlayerModels;
using static App.Design.Pezzi;
using static App.Design.Ui;

namespace App.Viste;

/// <summary>
/// Una pagina che scorre: il contenuto si ricostruisce quando cambia lo stato che la pagina ascolta o quando cambia la
/// larghezza tanto da cambiare le colonne. Come una vista SwiftUI che legge <c>largo</c> con <c>misuraLarghezza</c>.
/// </summary>
public abstract class PaginaCheScorre : UserControl
{
    protected readonly AppModel App;
    protected readonly ScrollViewer Scorre = new()
    {
        VerticalScrollBarVisibility = ScrollBarVisibility.Hidden,
        HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
    };
    /// <summary>La larghezza utile del contenuto, senza i margini.</summary>
    protected double Largo { get; private set; } = 1156;
    double ultimaLarghezza = -1;

    protected PaginaCheScorre(AppModel app)
    {
        App = app;
        Content = Scorre;
    }

    /// <summary>I margini del contenuto: di base quelli delle pagine (26 ai lati, 8 sopra, lo spazio della barra sotto).</summary>
    protected virtual Thickness Margini => new(Tema.Margine, 8, Tema.Margine, Tema.SottoLettore);

    /// <summary>Il contenuto, costruito per la larghezza di adesso.</summary>
    protected abstract Control Costruisci();

    public void Ricostruisci()
    {
        var contenuto = Costruisci();
        contenuto.Margin = Margini;
        // la pagina si rifà ma resta dove si era arrivati scorrendo (un brano che parte, un cuore, «Show all»)
        var dove = Scorre.Offset;
        Scorre.Content = contenuto;
        if (dove.Y <= 0) return;
        if (IsAttachedToVisualTree()) Scorre.UpdateLayout();
        Scorre.Offset = dove;
    }

    bool IsAttachedToVisualTree() => TopLevel.GetTopLevel(this) is not null;

    protected override void OnSizeChanged(SizeChangedEventArgs e)
    {
        base.OnSizeChanged(e);
        var largo = e.NewSize.Width - Margini.Left - Margini.Right;
        if (Math.Abs(largo - ultimaLarghezza) < 0.5) return;
        var prima = ultimaLarghezza;
        ultimaLarghezza = largo;
        Largo = largo;
        if (prima < 0 || CambiaColonne(prima, largo)) Ricostruisci();
    }

    /// <summary>Vero se a questa larghezza le colonne sono altre: la pagina si rifà.</summary>
    protected virtual bool CambiaColonne(double prima, double adesso) =>
        Griglia.Colonne(prima, Griglia.Schede, Griglia.SpazioSchede) != Griglia.Colonne(adesso, Griglia.Schede, Griglia.SpazioSchede)
        || Griglia.Colonne(prima, Griglia.Tondi, Griglia.SpazioTondi) != Griglia.Colonne(adesso, Griglia.Tondi, Griglia.SpazioTondi)
        || Math.Min(6, Griglia.Colonne(prima, 160, 16)) != Math.Min(6, Griglia.Colonne(adesso, 160, 16));
}

/// <summary>Il tasto tondo per ascoltare subito, nell'angolo di una figura: compare passando sopra.</summary>
static class TastoSopra
{
    public static Control Nuovo(Action suona, string etichetta, out Control tasto)
    {
        var simbolo = new Icona { Nome = "play.fill", Misura = 13, Peso = PesoIcona.Grassetto, RenderTransform = new TranslateTransform(1, 0) }
            .Colore(Icona.ColoreProperty, "Fondo");
        var cerchio = new Border { Width = 36, Height = 36, CornerRadius = new CornerRadius(18), Child = simbolo }.Fondo("Inchiostro");
        var b = Premi(cerchio, suona, etichetta);
        b.HorizontalAlignment = HorizontalAlignment.Right;
        b.VerticalAlignment = VerticalAlignment.Bottom;
        b.Margin = new Thickness(8);
        b.Opacity = 0;
        b.RenderTransform = Movimento.Scala(1, 4);
        // sale appena e compare, con la curva breve
        b.Morbido().TrasformaBreve();
        tasto = b;
        return b;
    }

    public static void Mostra(Control tasto, bool sopra)
    {
        tasto.Opacity = sopra ? 1 : 0;
        tasto.RenderTransform = Movimento.Scala(1, sopra ? 0 : 4);
    }
}

/// <summary>
/// Una scheda: copertina grande, titolo e artista. Si preme per ascoltare; passando sopra, in alto a destra sulla
/// copertina, i tasti per metterla in coda o in una playlist.
/// </summary>
public sealed class SchedaBrano : Panel
{
    public SchedaBrano(AppModel app, Track brano, Action azione)
    {
        var figura = new Panel { Children = { new Copertina(app.Rete, brano.Artwork?.Ridotta(500)) } };
        var simbolo = new Icona { Nome = "play.fill", Misura = 13, Peso = PesoIcona.Grassetto }.Colore(Icona.ColoreProperty, "Fondo");
        var tasto = new Border
        {
            Width = 36, Height = 36, CornerRadius = new CornerRadius(18), Child = simbolo, Margin = new Thickness(8),
            HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Bottom, Opacity = 0,
        }.Fondo("Inchiostro").Morbido();
        figura.Children.Add(tasto);
        var scheda = new Button { Content = Pila(8, new Quadrato(figura), DueRighe(brano.Title, brano.ArtistLine)), HorizontalContentAlignment = HorizontalAlignment.Stretch };
        scheda.Click += (_, _) => azione();
        Avalonia.Automation.AutomationProperties.SetName(scheda, $"{brano.Title}, {brano.ArtistLine}");
        Children.Add(scheda);
        // fuori dal tasto della scheda, sopra: un tasto dentro un altro non si preme. L'angolo in alto a destra della
        // scheda è quello della copertina
        var coda = new PulsanteCoda(app, brano, misura: 12, suCopertina: true) { Visibile = false };
        var playlist = new PulsantePlaylist(app, brano, misura: 12, suCopertina: true) { Visibile = false };
        var tasti = Fila(6, coda, playlist);
        tasti.HorizontalAlignment = HorizontalAlignment.Right;
        tasti.VerticalAlignment = VerticalAlignment.Top;
        tasti.Margin = new Thickness(8);
        Children.Add(new Quadrato(new Panel { Children = { tasti } }) { VerticalAlignment = VerticalAlignment.Top });
        VerticalAlignment = VerticalAlignment.Top;
        var sopra = false;
        void Accendi()
        {
            var acceso = sopra || playlist.Aperto;
            tasto.Opacity = sopra ? 1 : 0;
            coda.Visibile = acceso;
            playlist.Visibile = acceso;
        }
        PointerEntered += (_, _) => { sopra = true; Accendi(); };
        PointerExited += (_, _) => { sopra = false; Accendi(); };
        playlist.ApertoCambiato += _ => Accendi();
        // le stesse azioni dal tasto destro
        ContextMenu = MenuBrano.Nuovo(app, brano, azione);
    }
}

/// <summary>
/// Una scheda: figura quadrata, titolo e una riga sotto. Si preme per aprirla; passando sopra compare il tasto per
/// ascoltarla subito. Tonda, col nome al centro, per gli artisti.
/// </summary>
public sealed class SchedaRaccolta : Panel
{
    /// <param name="fissa">Per le mie playlist: fissa o toglie la puntina (in cima alla libreria, al massimo tre).</param>
    /// <param name="fissata">Vero se è già fissata: la puntina resta sempre in vista, in un angolo della figura.</param>
    /// <param name="puoFissare">Falso quando le tre puntine sono già usate: quella di una non fissata non si offre.</param>
    public SchedaRaccolta(AppModel app, Uri? figura, string sopra, Action apri, string sotto = "", bool tonda = false, Action? suona = null,
                          Action? fissa = null, bool fissata = false, bool puoFissare = true)
    {
        var immagine = tonda ? new Copertina(app.Rete, figura?.Ridotta(500), 0, tonda: true) : new Copertina(app.Rete, figura?.Ridotta(500), nota: true);
        var quadrato = new Quadrato(immagine);
        Control testo;
        if (tonda || sotto.Length == 0)
        {
            var t = Testo(sopra, 13, Peso.Semi);
            if (tonda) t.HorizontalAlignment = HorizontalAlignment.Center;
            testo = t;
        }
        else testo = DueRighe(sopra, sotto);
        var colonna = Pila(tonda ? 10 : 8, quadrato, testo);
        var b = Premi(colonna, apri, sotto.Length == 0 ? sopra : $"{sopra}, {sotto}");
        b.HorizontalContentAlignment = HorizontalAlignment.Stretch;
        Children.Add(b);
        VerticalAlignment = VerticalAlignment.Top;
        if (suona is not null)
        {
            // un quadrato largo quanto la figura, per mettere il tasto nel suo angolo
            var angolo = new Quadrato(new Panel { Children = { TastoSopra.Nuovo(suona, $"Play {sopra}", out var tasto) } }) { VerticalAlignment = VerticalAlignment.Top };
            Children.Add(angolo);
            PointerEntered += (_, _) => TastoSopra.Mostra(tasto, true);
            PointerExited += (_, _) => TastoSopra.Mostra(tasto, false);
        }
        if (fissa is not null && (fissata || puoFissare))
        {
            // la puntina nell'angolo in alto a destra: sempre in vista se è fissata, passandoci sopra se no
            var simbolo = new Icona { Nome = "pin", Misura = 14, Peso = PesoIcona.Semi }.Colore(Icona.ColoreProperty, fissata ? "Fondo" : "Inchiostro");
            var cerchio = new Border { Width = 30, Height = 30, CornerRadius = new CornerRadius(15), Child = simbolo }.Fondo(fissata ? "Inchiostro" : "Piano");
            var puntina = Premi(cerchio, fissa, fissata ? $"Unpin {sopra}" : $"Pin {sopra} to the top");
            puntina.HorizontalAlignment = HorizontalAlignment.Right;
            puntina.VerticalAlignment = VerticalAlignment.Top;
            puntina.Margin = new Thickness(8);
            puntina.Opacity = fissata ? 1 : 0;
            puntina.Morbido();
            Children.Add(new Quadrato(new Panel { Children = { puntina } }) { VerticalAlignment = VerticalAlignment.Top });
            PointerEntered += (_, _) => puntina.Opacity = 1;
            PointerExited += (_, _) => puntina.Opacity = fissata ? 1 : 0;
        }
        if (fissa is not null)
        {
            // la stessa scelta dal tasto destro; con le tre puntine già usate la voce c'è ma è spenta e lo dice
            var voce = new MenuItem { Header = fissata ? "Unpin from the top" : puoFissare ? "Pin to the top" : "Pin to the top (3 already pinned)", IsEnabled = fissata || puoFissare };
            voce.Click += (_, _) => fissa();
            var menu = new ContextMenu();
            menu.Items.Add(voce);
            ContextMenu = menu;
        }
    }
}

/// <summary>Un genere: un riquadro pieno col nome al centro. Si preme per aprire la sua pagina.</summary>
public static class TesseraGenere
{
    public static Button Nuova(AppModel app, Genre genere)
    {
        var t = Testo(genere.Name, 15, Peso.Grassetto, stretto: -0.01, righe: 2);
        t.Foreground = Brushes.White;
        t.TextAlignment = TextAlignment.Center;
        t.HorizontalAlignment = HorizontalAlignment.Center;
        t.VerticalAlignment = VerticalAlignment.Center;
        var riquadro = new Border
        {
            MinHeight = 84, Padding = new Thickness(12, 0), CornerRadius = new CornerRadius(16), Child = t,
            Background = new SolidColorBrush(Tema.Colore(ColoreGenere.Colore(genere))),
        };
        var b = Premi(riquadro, () => app.Vai(Pagina.DelGenere(genere)), genere.Name);
        b.HorizontalContentAlignment = HorizontalAlignment.Stretch;
        return b;
    }
}

/// <summary>Una fila di schede che scorre di lato: le frecce accanto al titolo vanno avanti e indietro di una pagina.</summary>
public sealed class Carosello : UserControl
{
    readonly int quante, colonne;
    readonly FilaSchede fila;
    readonly Button prima, dopo;

    public Carosello(string titolo, int quante, int colonne, Func<int, Control> scheda, (string Testo, Action Fai)? azione = null)
    {
        this.quante = quante;
        this.colonne = colonne;
        var testa = new List<Control?> { TitoloSezione(titolo).Allarga() };
        if (azione is { } a) testa.Add(AzioneScritta(a.Testo, a.Fai));
        prima = Freccia("chevron.left", "Previous", false, () => Vai(-colonne));
        dopo = Freccia("chevron.right", "Next", quante > colonne, () => Vai(colonne));
        if (quante > colonne) testa.Add(Fila(6, prima, dopo));
        var intestazione = FilaLarga(10, testa.ToArray());
        intestazione.VerticalAlignment = VerticalAlignment.Center;
        foreach (var c in intestazione.Children) c.VerticalAlignment = VerticalAlignment.Center;
        fila = new FilaSchede(colonne, 16);
        for (var i = 0; i < quante; i++) fila.Children.Add(scheda(i));
        Content = Pila(12, intestazione, new Border { ClipToBounds = true, Child = fila });
    }

    int UltimaPagina => Math.Max(0, quante - colonne);

    void Vai(int passo)
    {
        fila.Primo = Math.Clamp(fila.Primo + passo, 0, UltimaPagina);
        prima.IsEnabled = fila.Primo > 0; prima.Opacity = prima.IsEnabled ? 1 : 0.4;
        dopo.IsEnabled = fila.Primo < UltimaPagina; dopo.Opacity = dopo.IsEnabled ? 1 : 0.4;
    }

    /// <summary>Le schede in fila, ognuna larga una colonna; <see cref="Primo"/> è la prima che si vede.</summary>
    sealed class FilaSchede(int colonne, double spazio) : Panel
    {
        int primo;
        public int Primo { get => primo; set { primo = value; InvalidateArrange(); } }

        double Cella(double largo) => (largo - spazio * (colonne - 1)) / colonne;

        protected override Size MeasureOverride(Size disponibile)
        {
            var largo = double.IsFinite(disponibile.Width) ? disponibile.Width : 800;
            var cella = Cella(largo);
            double alto = 0;
            foreach (var figlio in Children) { figlio.Measure(new Size(cella, double.PositiveInfinity)); alto = Math.Max(alto, figlio.DesiredSize.Height); }
            return new Size(largo, alto);
        }

        protected override Size ArrangeOverride(Size finale)
        {
            var cella = Cella(finale.Width);
            for (var i = 0; i < Children.Count; i++)
                Children[i].Arrange(new Rect((i - primo) * (cella + spazio), 0, cella, Children[i].DesiredSize.Height));
            return finale;
        }
    }
}

/// <summary>Il posto di una riga che deve ancora arrivare: le stesse forme, ferme, sul piano.</summary>
public static class RigaInArrivo
{
    public static Control Nuova()
    {
        var quadro = new Border { Width = 40, Height = 40, CornerRadius = new CornerRadius(8) }.Fondo("Piano");
        var a = new Border { Width = 180, Height = 9, CornerRadius = new CornerRadius(4.5), HorizontalAlignment = HorizontalAlignment.Left }.Fondo("Piano");
        var b = new Border { Width = 110, Height = 8, CornerRadius = new CornerRadius(4), HorizontalAlignment = HorizontalAlignment.Left }.Fondo("Piano");
        var fila = Fila(12, quadro, Pila(7, a, b).Allinea(v: VerticalAlignment.Center));
        fila.Margin = new Thickness(RigaBrano.Sporgenza, 0);
        fila.Height = 52;
        return fila;
    }
}
