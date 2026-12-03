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
/// <remarks>
/// I pulsanti si fanno una volta e poi si aggiornano sul posto: rifarli a ogni play e pausa toglieva il pulsante da sotto
/// il puntatore (si perdeva il passaggio e la pressione a metà) e faceva lampeggiare la copertina.
/// </remarks>
public sealed class LettoreBarra : UserControl
{
    readonly AppModel app;
    readonly ContentControl righe = new() { VerticalAlignment = VerticalAlignment.Center };
    readonly Avanzamento avanzamento;

    // il brano
    readonly Panel figura = new() { Width = 48, Height = 48 };
    readonly Panel copertina = new() { Width = 48, Height = 48 };
    readonly Button apri;
    readonly PulsanteIcona cuore;
    readonly StackPanel azioniBrano;
    readonly StackPanel fila;
    readonly TextBlock niente = Testo("Nothing playing", 13, Peso.Medio, "Inchiostro3").Allinea(v: VerticalAlignment.Center);
    PulsantePlaylist? tastoPlaylist;
    string? chiavePlaylist;
    string? copertinaFatta;
    bool copertinaNascosta;
    string? righeFatte;

    // i comandi
    readonly PulsanteIcona casuale, indietro, avanti, ripeti;
    readonly Border cerchio;
    readonly Button suona;
    readonly Icona simboloSuona;
    readonly Rotella rotella = new("Fondo");

    // il resto
    readonly PulsanteIcona testo, coda, jam, suono;
    readonly Icona altoparlante = new Icona { Misura = 13, Width = 26, Margin = new Thickness(4, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center }
        .Colore(Icona.ColoreProperty, "Inchiostro2");
    readonly Regolo regolo;

    public LettoreBarra(AppModel app)
    {
        this.app = app;
        var lettore = app.Lettore;
        Height = Tema.LettoreAltezza;

        // a sinistra: copertina (apre il testo), titolo, cuore e playlist
        figura.Children.Add(copertina);
        apri = Premi(figura, () => { if (lettore.HaBrano) app.TestoAperto = !app.TestoAperto; }, "Open the current song");
        apri.RenderTransform = null;
        // da qui parte la copertina grande del testo, e qui torna
        VistaTesto.PostoNellaBarra = new WeakReference<Control>(figura);
        // `.frame(maxWidth: 260, alignment: .leading)`: prende i 260 punti quando ci sono
        righe.Width = 260;
        cuore = new PulsanteIcona("heart", "Like", () => { if (lettore.Corrente is { } c) app.Scaffale.AlternaPreferito(c); }) { VerticalAlignment = VerticalAlignment.Center };
        azioniBrano = Fila(0, cuore).Allinea(v: VerticalAlignment.Center);
        fila = Fila(12, apri, righe, azioniBrano);
        fila.VerticalAlignment = VerticalAlignment.Center;

        // al centro: i comandi e l'avanzamento
        casuale = new PulsanteIcona("shuffle", "Shuffle", () => lettore.Casuale = !lettore.Casuale, 13);
        indietro = new PulsanteIcona("backward.end.fill", "Previous", lettore.Indietro, 13, colore: "Inchiostro");
        avanti = new PulsanteIcona("forward.end.fill", "Next", lettore.Avanti, 13, colore: "Inchiostro");
        ripeti = new PulsanteIcona("repeat", "Repeat",
                                   () => lettore.Ripeti = lettore.Ripeti switch { Ripeti.No => Ripeti.Tutto, Ripeti.Tutto => Ripeti.Uno, _ => Ripeti.No }, 13);
        simboloSuona = new Icona { Nome = "play.fill", Misura = 13, Peso = PesoIcona.Semi }.Colore(Icona.ColoreProperty, "Fondo");
        cerchio = new Border { Width = 32, Height = 32, CornerRadius = new CornerRadius(16), Child = simboloSuona }.Fondo("Inchiostro");
        suona = Premi(cerchio, lettore.Alterna, "Play");
        var comandi = Fila(16, casuale, indietro, suona, avanti, ripeti);
        comandi.Height = 32;
        comandi.HorizontalAlignment = HorizontalAlignment.Center;
        foreach (var c in comandi.Children) c.VerticalAlignment = VerticalAlignment.Center;
        avanzamento = new Avanzamento(lettore);
        var centro = Pila(5, comandi, avanzamento);
        centro.Width = 480;
        centro.VerticalAlignment = VerticalAlignment.Center;

        // a destra: testo, coda, jam, suono, volume
        testo = new PulsanteIcona("quote.bubble", "Lyrics", () => { if (lettore.HaBrano) app.TestoAperto = !app.TestoAperto; });
        coda = new PulsanteIcona("list.bullet", "Queue", () => app.Pannello = app.Pannello == Pannello.Coda ? null : Pannello.Coda);
        jam = new PulsanteIcona("dot.radiowaves.left.and.right", "Jam", () => app.Pannello = app.Pannello == Pannello.Jam ? null : Pannello.Jam);
        suono = new PulsanteIcona("slider.horizontal.3", "Sound", () => app.Vai(Pagina.Suono));
        regolo = new Regolo(lettore.Volume, "Volume") { Width = 84, VerticalAlignment = VerticalAlignment.Center, Cambiato = v => lettore.Volume = v };
        // con chi sto ascoltando, o chi ascolta me
        var insieme = new RigaAscoltoInsieme(app) { Margin = new Thickness(0, 0, 6, 0) };
        var extra = Fila(4, insieme, testo, coda, jam, suono, altoparlante, regolo);
        foreach (var c in extra.Children) c.VerticalAlignment = VerticalAlignment.Center;
        extra.VerticalAlignment = VerticalAlignment.Center;
        extra.HorizontalAlignment = HorizontalAlignment.Right;

        var griglia = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto,*"), ColumnSpacing = 16, Margin = new Thickness(14, 0) };
        griglia.Children.Add(fila);
        Grid.SetColumn(centro, 1);
        griglia.Children.Add(centro);
        Grid.SetColumn(extra, 2);
        griglia.Children.Add(extra);
        var filo = Filo().Allinea(v: VerticalAlignment.Top);
        Content = new Panel { Children = { griglia, filo } }.Fondo("Fondo");

        Aggiorna();
        // il volume e la posizione no: rifare la barra mentre si trascina farebbe perdere la presa
        this.Osserva(lettore, Aggiorna, nameof(Lettore.Corrente), nameof(Lettore.Suonando), nameof(Lettore.Casuale), nameof(Lettore.Ripeti),
                     nameof(Lettore.InCaricamento), nameof(Lettore.AvvisoBrano), nameof(Lettore.SoloAnteprima), nameof(Lettore.PuoCercareVersioni),
                     nameof(Lettore.VersioneAlternativa), nameof(Lettore.Preferiti), nameof(Lettore.Durata));
        this.Osserva(lettore, () => altoparlante.Nome = lettore.Volume == 0 ? "speaker.slash" : "speaker.wave.2", nameof(Lettore.Volume));
        this.Osserva(app, Aggiorna, nameof(AppModel.TestoAperto), nameof(AppModel.TestoInVista), nameof(AppModel.Pannello), nameof(AppModel.PaginaAperta));
        // in una jam, per qualche secondo, il perché di un comando che la stanza non prende (al posto dell'artista)
        if (app.Servizi.Jam is System.ComponentModel.INotifyPropertyChanged servizioJam) this.Osserva(servizioJam, Aggiorna, nameof(IServizioJam.Rifiuto));
    }

    static string Acceso(bool si) => si ? "AccentoTesto" : "Inchiostro2";

    void Aggiorna()
    {
        var lettore = app.Lettore;
        AggiornaBrano(lettore);

        // i comandi: stessi pulsanti, icone e colori nuovi
        casuale.ColoreSimbolo(Acceso(lettore.Casuale));
        ripeti.Simbolo.Nome = lettore.Ripeti == Ripeti.Uno ? "repeat.1" : "repeat";
        ripeti.ColoreSimbolo(lettore.Ripeti == Ripeti.No ? "Inchiostro2" : "AccentoTesto");
        if (lettore.InCaricamento)
        {
            if (cerchio.Child != rotella) cerchio.Child = rotella;
        }
        else
        {
            if (cerchio.Child != simboloSuona) cerchio.Child = simboloSuona;
            simboloSuona.Nome = lettore.Suonando ? "pause.fill" : "play.fill";
            // il triangolo pesa a sinistra: un filo a destra e sembra al centro
            simboloSuona.RenderTransform = new TranslateTransform(lettore.Suonando ? 0 : 1, 0);
        }
        var nome = lettore.InCaricamento ? "Loading" : lettore.Suonando ? "Pause" : "Play";
        Avalonia.Automation.AutomationProperties.SetName(suona, nome);
        ToolTip.SetTip(suona, nome);

        // il resto
        testo.ColoreSimbolo(Acceso(app.TestoAperto));
        coda.ColoreSimbolo(Acceso(app.Pannello == Pannello.Coda));
        jam.ColoreSimbolo(Acceso(app.Pannello == Pannello.Jam));
        suono.ColoreSimbolo(Acceso(app.PaginaAperta == Pagina.Suono && !app.TestoAperto));
        altoparlante.Nome = lettore.Volume == 0 ? "speaker.slash" : "speaker.wave.2";
        avanzamento.InvalidateVisual();
    }

    void AggiornaBrano(Lettore lettore)
    {
        // la copertina: si cambia solo con il brano, con una dissolvenza; mentre il testo è aperto (o la copertina grande
        // sta tornando qui) il posto resta vuoto
        var nascosta = app.TestoAperto || app.TestoInVista;
        var chiave = lettore.Corrente?.Artwork?.ToString() ?? lettore.Corrente?.Key;
        if (chiave != copertinaFatta)
        {
            copertinaFatta = chiave;
            var nuova = new Copertina(app.Rete, lettore.Corrente?.Artwork, 8, pixel: 160);
            if (nascosta) { copertina.Children.Clear(); copertina.Children.Add(nuova); }
            else Movimento.Dissolvi(copertina, nuova);
        }
        if (nascosta != copertinaNascosta)
        {
            copertinaNascosta = nascosta;
            copertina.Opacity = nascosta ? 0 : 1;
        }

        if (lettore.Corrente is not { } b)
        {
            righe.Content = null;
            fila.Children.Remove(niente);
            fila.Children.Insert(1, niente);
            righe.IsVisible = azioniBrano.IsVisible = false;
            return;
        }
        fila.Children.Remove(niente);
        righe.IsVisible = azioniBrano.IsVisible = true;

        // titolo e riga sotto: si rifanno solo quando cambia quello che dicono
        var anteprimaONonTrovato = lettore.PuoCercareVersioni &&
            (lettore.SoloAnteprima || lettore.AvvisoBrano == Lettore.NonTrovato) &&
            (lettore.AvvisoBrano is null || lettore.AvvisoBrano == "Preview only" || lettore.AvvisoBrano == Lettore.NonTrovato);
        var sceltaCambiabile = !anteprimaONonTrovato && lettore.PuoCercareVersioni && lettore.VersioneAlternativa && lettore.AvvisoBrano is null;
        var rifiuto = app.Servizi.Jam.Rifiuto;
        var firma = $"{b.Key}|{b.Title}|{b.ArtistLine}|{lettore.AvvisoBrano}|{anteprimaONonTrovato}|{sceltaCambiabile}|{lettore.SoloAnteprima}|{rifiuto}";
        if (firma != righeFatte)
        {
            righeFatte = firma;
            Control nuove;
            if (anteprimaONonTrovato)
            {
                // suona solo l'anteprima, o non si trova: accanto all'avviso, il modo di cercare un'altra versione
                var trova = Link(lettore.SoloAnteprima ? "Find full version" : "Find a version", "Find the full version of this song");
                nuove = Pila(1, Testo(b.Title, 13, Peso.Semi), Fila(6, Testo(lettore.SoloAnteprima ? "Preview only" : "Not found", 12, Peso.Medio, "Inchiostro2"), trova));
            }
            else if (sceltaCambiabile)
            {
                // suona una versione scelta (a mano o da sola): la si può sempre cambiare
                var artista = Testo(b.ArtistLine, 12, Peso.Medio, "Inchiostro2");
                var cambia = Link("Other versions", "Choose another version of this song");
                var sotto = new DockPanel { LastChildFill = true };
                DockPanel.SetDock(cambia, Dock.Right);
                cambia.Margin = new Thickness(6, 0, 0, 0);
                sotto.Children.Add(cambia);
                sotto.Children.Add(artista);
                nuove = Pila(1, Testo(b.Title, 13, Peso.Semi), sotto);
            }
            else
            {
                // se il brano non parte, al posto dell'artista c'è il perché
                nuove = DueRighe(b.Title, rifiuto ?? lettore.AvvisoBrano ?? b.ArtistLine);
            }
            righe.Content = nuove;
        }

        var piace = lettore.CorrentePreferito;
        cuore.Simbolo.Nome = piace ? "heart.fill" : "heart";
        cuore.ColoreSimbolo(piace ? "AccentoTesto" : "Inchiostro2");
        Avalonia.Automation.AutomationProperties.SetName(cuore, piace ? "Unlike" : "Like");
        ToolTip.SetTip(cuore, piace ? "Unlike" : "Like");
        // accanto al cuore, il brano che suona in una playlist. Resta lo stesso finché il brano è quello: aggiornare la
        // barra (play, pausa) non deve chiudere il selettore aperto
        if (tastoPlaylist is null || chiavePlaylist != b.Key)
        {
            if (tastoPlaylist is not null) azioniBrano.Children.Remove(tastoPlaylist);
            tastoPlaylist = new PulsantePlaylist(app, b, misura: 14, sopraIlTasto: true) { VerticalAlignment = VerticalAlignment.Center };
            chiavePlaylist = b.Key;
            azioniBrano.Children.Add(tastoPlaylist);
        }
    }

    /// <summary>Una scritta d'accento che apre il pannello delle versioni (e lo richiude).</summary>
    Button Link(string titolo, string etichetta)
    {
        var t = Testo(titolo, 12, Peso.Semi, "AccentoTesto").Morbido();
        var b = Premi(t, () => app.Pannello = app.Pannello == Pannello.Versioni ? null : Pannello.Versioni, etichetta);
        b.RenderTransform = null;
        b.PointerEntered += (_, _) => t.Opacity = 0.75;
        b.PointerExited += (_, _) => t.Opacity = 1;
        return b;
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
        // la barra scorre a ogni fotogramma dello schermo mentre suona (prima a scatti di un quarto di secondo); i numeri
        // cambiano quando cambia il secondo. Ferma, non si ridisegna niente
        AttachedToVisualTree += (_, _) => { attaccata = true; TopLevel.GetTopLevel(this)?.RequestAnimationFrame(Fotogramma); };
        DetachedFromVisualTree += (_, _) => attaccata = false;
        // anche da ferma, ogni tanto: un salto, un brano nuovo, la durata che arriva
        var orologio = new DispatcherTimer(TimeSpan.FromMilliseconds(250), DispatcherPriority.Normal, (_, _) => { if (!lettore.Suonando) Aggiorna(); });
        AttachedToVisualTree += (_, _) => orologio.Start();
        DetachedFromVisualTree += (_, _) => orologio.Stop();
        Avalonia.Automation.AutomationProperties.SetName(this, "Progress");
    }

    bool attaccata;

    void Fotogramma(TimeSpan _)
    {
        if (!attaccata) return;
        if (lettore.Suonando && !lettore.InCaricamento) Aggiorna();
        TopLevel.GetTopLevel(this)?.RequestAnimationFrame(Fotogramma);
    }

    /// <summary>Dove disegnare: quella trascinata, o quella di adesso (che corre fra un aggiornamento e l'altro del motore).</summary>
    double Posizione => trascinata ?? (lettore.Suonando && !lettore.InCaricamento ? lettore.PosizioneOra() : lettore.Posizione);

    string? tempoFatto, durataFatta;

    void Aggiorna()
    {
        var t = Posizione.ComeTempo();
        var d = lettore.Durata.ComeTempo();
        if (t != tempoFatto) tempo.Text = tempoFatto = t;
        if (d != durataFatta) durata.Text = durataFatta = d;
        barra.InvalidateVisual();
    }

    public new void InvalidateVisual() => Aggiorna();

    sealed class Barra : Control
    {
        readonly Avanzamento padre;
        /// <summary>Quanto è ingrossata dal puntatore (o dal trascinamento), con la curva breve.</summary>
        readonly ValoreMorbido sopra;
        bool dentro;

        public Barra(Avanzamento padre)
        {
            this.padre = padre;
            sopra = new ValoreMorbido(this, 0);
            Cursor = new Cursor(StandardCursorType.Hand);
            PointerEntered += (_, _) => { dentro = true; sopra.Verso = 1; };
            PointerExited += (_, _) => { dentro = false; if (padre.trascinata is null) sopra.Verso = 0; };
            PointerPressed += (_, e) => { e.Pointer.Capture(this); Trascina(e.GetPosition(this).X); };
            PointerMoved += (_, e) => { if (e.Pointer.Captured == this) Trascina(e.GetPosition(this).X); };
            PointerReleased += (_, e) =>
            {
                e.Pointer.Capture(null);
                if (padre.trascinata is { } t) padre.lettore.Cerca(t);
                padre.trascinata = null;
                if (!dentro) sopra.Verso = 0;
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
            var alto = 3 + 2 * sopra.Ora;
            var y = (Bounds.Height - alto) / 2;
            context.DrawRectangle(this.Pennello("Filo"), null, new RoundedRect(new Rect(0, y, Bounds.Width, alto), alto / 2.0));
            context.DrawRectangle(this.Pennello("Inchiostro"), null, new RoundedRect(new Rect(0, y, Math.Max(0, Bounds.Width * quota), alto), alto / 2.0));
        }
    }
}
