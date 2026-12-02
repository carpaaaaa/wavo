// Traduzione di apps/mac/Sources/App/Viste/LettoreBarra.swift.
using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using App.Design;
using App.Stato;
using static App.Design.Pezzi;
using static App.Design.Ui;

namespace App.Viste;

/// <summary>
/// La barra del lettore: in basso, larga quanto la finestra, piena (niente vetro: si legge sempre, ed è uguale su ogni
/// sistema). A sinistra il brano, al centro i comandi e l'avanzamento, a destra testo, coda, jam, suono e volume.
/// </summary>
public sealed class LettoreBarra : UserControl
{
    readonly AppModel app;
    readonly ContentControl brano = new(), comandi = new(), extra = new();
    readonly Avanzamento avanzamento;

    public LettoreBarra(AppModel app)
    {
        this.app = app;
        Height = Tema.LettoreAltezza;
        avanzamento = new Avanzamento(app.Lettore);
        var centro = Pila(5, comandi, avanzamento);
        centro.Width = 480;
        centro.VerticalAlignment = VerticalAlignment.Center;
        brano.VerticalAlignment = VerticalAlignment.Center;
        extra.VerticalAlignment = VerticalAlignment.Center;
        extra.HorizontalAlignment = HorizontalAlignment.Right;
        var griglia = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto,*"), ColumnSpacing = 16, Margin = new Thickness(14, 0) };
        griglia.Children.Add(brano);
        Grid.SetColumn(centro, 1);
        griglia.Children.Add(centro);
        Grid.SetColumn(extra, 2);
        griglia.Children.Add(extra);
        var filo = Filo().Allinea(v: VerticalAlignment.Top);
        Content = new Panel { Children = { griglia, filo } }.Fondo("Fondo");
        Disegna();
        // il volume e la posizione no: rifare la barra mentre si trascina farebbe perdere la presa
        this.Osserva(app.Lettore, Disegna, nameof(Lettore.Corrente), nameof(Lettore.Suonando), nameof(Lettore.Casuale), nameof(Lettore.Ripeti),
                     nameof(Lettore.InCaricamento), nameof(Lettore.AvvisoBrano), nameof(Lettore.SoloAnteprima), nameof(Lettore.PuoCercareVersioni),
                     nameof(Lettore.Preferiti), nameof(Lettore.Durata));
        this.Osserva(app.Lettore, () => altoparlante.Nome = app.Lettore.Volume == 0 ? "speaker.slash" : "speaker.wave.2", nameof(Lettore.Volume));
        this.Osserva(app, Disegna, nameof(AppModel.TestoAperto), nameof(AppModel.Pannello), nameof(AppModel.PaginaAperta));
    }

    readonly Icona altoparlante = new Icona { Misura = 13, Width = 26, Margin = new Thickness(4, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center }
        .Colore(Icona.ColoreProperty, "Inchiostro2");
    Regolo? regolo;
    PulsantePlaylist? tastoPlaylist;
    string? chiavePlaylist;

    void Disegna()
    {
        var lettore = app.Lettore;
        brano.Content = Brano(lettore);
        comandi.Content = Comandi(lettore);
        extra.Content = Extra(lettore);
        avanzamento.InvalidateVisual();
    }

    Control Brano(Lettore lettore)
    {
        var figura = new Panel { Width = 48, Height = 48 };
        if (!app.TestoAperto) figura.Children.Add(new Copertina(app.Rete, lettore.Corrente?.Artwork, 8, pixel: 160));
        var apri = Premi(figura, () => { if (lettore.HaBrano) app.TestoAperto = !app.TestoAperto; }, "Open the current song");
        apri.RenderTransform = null;
        var fila = new List<Control?> { apri };
        if (lettore.Corrente is { } b)
        {
            Control righe;
            if (lettore.PuoCercareVersioni && (lettore.AvvisoBrano is null || lettore.AvvisoBrano == "Preview only" || lettore.AvvisoBrano == Lettore.NonTrovato))
            {
                // suona solo l'anteprima, o non si trova: accanto all'avviso, il modo di cercare un'altra versione
                var trova = Premi(Testo(lettore.SoloAnteprima ? "Find full version" : "Find a version", 12, Peso.Semi, "AccentoTesto"),
                                  () => app.Pannello = app.Pannello == Pannello.Versioni ? null : Pannello.Versioni, "Find the full version of this song");
                trova.RenderTransform = null;
                righe = Pila(1, Testo(b.Title, 13, Peso.Semi), Fila(6, Testo(lettore.SoloAnteprima ? "Preview only" : "Not found", 12, Peso.Medio, "Inchiostro2"), trova));
            }
            else
            {
                // se il brano non parte, al posto dell'artista c'è il perché
                righe = DueRighe(b.Title, lettore.AvvisoBrano ?? b.ArtistLine);
            }
            // `.frame(maxWidth: 260, alignment: .leading)`: prende i 260 punti quando ci sono
            righe.Width = 260;
            righe.VerticalAlignment = VerticalAlignment.Center;
            fila.Add(righe);
            var piace = lettore.CorrentePreferito;
            var cuore = new PulsanteIcona(piace ? "heart.fill" : "heart", piace ? "Unlike" : "Like",
                                          () => { if (lettore.Corrente is { } c) app.Scaffale.AlternaPreferito(c); }, colore: piace ? "AccentoTesto" : "Inchiostro2");
            cuore.VerticalAlignment = VerticalAlignment.Center;
            // accanto al cuore, il brano che suona in una playlist. Resta lo stesso finché il brano è quello: rifare la
            // barra (play, pausa) non deve chiudere il selettore aperto
            if (tastoPlaylist is null || chiavePlaylist != b.Key)
            {
                tastoPlaylist = new PulsantePlaylist(app, b, misura: 14, sopraIlTasto: true) { VerticalAlignment = VerticalAlignment.Center };
                chiavePlaylist = b.Key;
            }
            (tastoPlaylist.Parent as Panel)?.Children.Remove(tastoPlaylist);
            fila.Add(Fila(0, cuore, tastoPlaylist).Allinea(v: VerticalAlignment.Center));
        }
        else fila.Add(Testo("Nothing playing", 13, Peso.Medio, "Inchiostro3").Allinea(v: VerticalAlignment.Center));
        return Fila(12, fila.ToArray());
    }

    Control Comandi(Lettore lettore)
    {
        var tasto = lettore.InCaricamento
            ? (Control)new Rotella("Fondo")
            : new Icona
            {
                Nome = lettore.Suonando ? "pause.fill" : "play.fill", Misura = 13, Peso = PesoIcona.Semi,
                // il triangolo pesa a sinistra: un filo a destra e sembra al centro
                RenderTransform = new TranslateTransform(lettore.Suonando ? 0 : 1, 0),
            }.Colore(Icona.ColoreProperty, "Fondo");
        var cerchio = new Border { Width = 32, Height = 32, CornerRadius = new CornerRadius(16), Child = tasto }.Fondo("Inchiostro");
        var suona = Premi(cerchio, lettore.Alterna, lettore.InCaricamento ? "Loading" : lettore.Suonando ? "Pause" : "Play");
        var fila = Fila(16,
            new PulsanteIcona("shuffle", "Shuffle", () => lettore.Casuale = !lettore.Casuale, 13, colore: lettore.Casuale ? "AccentoTesto" : "Inchiostro2"),
            new PulsanteIcona("backward.end.fill", "Previous", lettore.Indietro, 13, colore: "Inchiostro"),
            suona,
            new PulsanteIcona("forward.end.fill", "Next", lettore.Avanti, 13, colore: "Inchiostro"),
            new PulsanteIcona(lettore.Ripeti == Ripeti.Uno ? "repeat.1" : "repeat", "Repeat",
                              () => lettore.Ripeti = lettore.Ripeti switch { Ripeti.No => Ripeti.Tutto, Ripeti.Tutto => Ripeti.Uno, _ => Ripeti.No }, 13,
                              colore: lettore.Ripeti == Ripeti.No ? "Inchiostro2" : "AccentoTesto"));
        fila.Height = 32;
        fila.HorizontalAlignment = HorizontalAlignment.Center;
        foreach (var c in fila.Children) c.VerticalAlignment = VerticalAlignment.Center;
        return fila;
    }

    Control Extra(Lettore lettore)
    {
        string Acceso(bool si) => si ? "AccentoTesto" : "Inchiostro2";
        // altoparlante e regolo restano gli stessi da un disegno all'altro: si staccano dalla fila di prima
        altoparlante.Nome = lettore.Volume == 0 ? "speaker.slash" : "speaker.wave.2";
        regolo ??= new Regolo(lettore.Volume, "Volume") { Width = 84, VerticalAlignment = VerticalAlignment.Center, Cambiato = v => lettore.Volume = v };
        (altoparlante.Parent as Panel)?.Children.Remove(altoparlante);
        (regolo.Parent as Panel)?.Children.Remove(regolo);
        var volume = altoparlante;
        var fila = Fila(4,
            new PulsanteIcona("quote.bubble", "Lyrics", () => { if (lettore.HaBrano) app.TestoAperto = !app.TestoAperto; }, colore: Acceso(app.TestoAperto)),
            new PulsanteIcona("list.bullet", "Queue", () => app.Pannello = app.Pannello == Pannello.Coda ? null : Pannello.Coda, colore: Acceso(app.Pannello == Pannello.Coda)),
            new PulsanteIcona("dot.radiowaves.left.and.right", "Jam", () => app.Pannello = app.Pannello == Pannello.Jam ? null : Pannello.Jam, colore: Acceso(app.Pannello == Pannello.Jam)),
            new PulsanteIcona("slider.horizontal.3", "Sound", () => app.Vai(Pagina.Suono), colore: Acceso(app.PaginaAperta == Pagina.Suono && !app.TestoAperto)),
            volume, regolo);
        foreach (var c in fila.Children) c.VerticalAlignment = VerticalAlignment.Center;
        return fila;
    }
}

/// <summary>La riga dell'avanzamento: tempo, barra che si può trascinare, durata.</summary>
public sealed class Avanzamento : UserControl
{
    readonly Lettore lettore;
    readonly TextBlock tempo, durata;
    readonly Barra barra;
    double? trascinata;

    public Avanzamento(Lettore lettore)
    {
        this.lettore = lettore;
        tempo = Testo("0:00", 10.5, Peso.Medio, "Inchiostro3").Cifre();
        tempo.Width = 34; tempo.TextAlignment = TextAlignment.Right;
        durata = Testo("0:00", 10.5, Peso.Medio, "Inchiostro3").Cifre();
        durata.Width = 34;
        barra = new Barra(this) { Height = 12, VerticalAlignment = VerticalAlignment.Center };
        var fila = FilaLarga(9, tempo, barra.Allarga(), durata);
        foreach (var c in fila.Children) c.VerticalAlignment = VerticalAlignment.Center;
        Content = fila;
        Aggiorna();
        // la barra si muove da sola mentre suona, quattro volte al secondo. Non in sottofondo: quello gira solo quando
        // il filo dell'interfaccia non ha altro (niente mouse che si muove, niente animazioni), e la barra restava ferma
        var orologio = new DispatcherTimer(TimeSpan.FromMilliseconds(250), DispatcherPriority.Normal, (_, _) => Aggiorna());
        AttachedToVisualTree += (_, _) => orologio.Start();
        DetachedFromVisualTree += (_, _) => orologio.Stop();
        Avalonia.Automation.AutomationProperties.SetName(this, "Progress");
    }

    double Posizione => trascinata ?? lettore.Posizione;

    void Aggiorna()
    {
        tempo.Text = Posizione.ComeTempo();
        durata.Text = lettore.Durata.ComeTempo();
        barra.InvalidateVisual();
    }

    public new void InvalidateVisual() => Aggiorna();

    sealed class Barra : Control
    {
        readonly Avanzamento padre;
        bool sopra;

        public Barra(Avanzamento padre)
        {
            this.padre = padre;
            Cursor = new Cursor(StandardCursorType.Hand);
            PointerEntered += (_, _) => { sopra = true; InvalidateVisual(); };
            PointerExited += (_, _) => { sopra = false; InvalidateVisual(); };
            PointerPressed += (_, e) => { e.Pointer.Capture(this); Trascina(e.GetPosition(this).X); };
            PointerMoved += (_, e) => { if (e.Pointer.Captured == this) Trascina(e.GetPosition(this).X); };
            PointerReleased += (_, e) =>
            {
                e.Pointer.Capture(null);
                if (padre.trascinata is { } t) padre.lettore.Cerca(t);
                padre.trascinata = null;
                padre.Aggiorna();
            };
        }

        void Trascina(double x)
        {
            if (padre.lettore.Durata <= 0) return;
            padre.trascinata = Math.Clamp(x / Math.Max(1, Bounds.Width), 0, 1) * padre.lettore.Durata;
            padre.Aggiorna();
        }

        public override void Render(DrawingContext context)
        {
            var durata = padre.lettore.Durata;
            var quota = durata > 0 ? Math.Min(1, padre.Posizione / durata) : 0;
            var alto = sopra || padre.trascinata is not null ? 5 : 3;
            var y = (Bounds.Height - alto) / 2;
            context.DrawRectangle(this.Pennello("Filo"), null, new RoundedRect(new Rect(0, y, Bounds.Width, alto), alto / 2.0));
            context.DrawRectangle(this.Pennello("Inchiostro"), null, new RoundedRect(new Rect(0, y, Math.Max(0, Bounds.Width * quota), alto), alto / 2.0));
        }
    }
}
