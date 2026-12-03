// Traduzione di apps/mac/Sources/App/Viste/FoglioModificaProfilo.swift.
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Controls.Shapes;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Platform.Storage;
using Avalonia.Styling;
using Avalonia.Threading;
using App.Design;
using App.Stato;
using PlayerModels;
using Track = PlayerModels.Track;
using static App.Design.Pezzi;
using static App.Design.PezziSociali;
using static App.Design.Ui;

namespace App.Viste;

/// <summary>Modificare il profilo: a sinistra la scheda com'è mentre la si cambia, a destra i comandi, divisi per argomento.</summary>
public sealed class FoglioModificaProfilo : UserControl
{
    public enum Scheda { Identita, Aspetto, Musica, Badge, Legami, Riservatezza }

    static string Nome(Scheda s) => s switch
    {
        Scheda.Identita => "Identity", Scheda.Aspetto => "Look", Scheda.Musica => "Music", Scheda.Badge => "Badges",
        Scheda.Legami => "Links", _ => "Privacy",
    };

    /// <summary>Un legame mentre lo si scrive: l'indirizzo è ancora testo.</summary>
    sealed class LegameBozza { public string Tipo = "sito"; public string Testo = ""; }

    /// <summary>La scheda con cui aprirsi la prossima volta (la finestra dei badge apre direttamente «Badges»; le prove la scelgono).</summary>
    public static Scheda? ProssimaScheda { get; set; }

    readonly AppModel app;
    readonly Action chiudi;
    Scheda scheda = Scheda.Identita;
    bool pronto;
    Profilo? originale;
    Profilo bozza = new() { Nome = "", Handle = "", Sfumatura = Coppia.Tutte[0].Tinte };
    Riservatezza riservatezza = new();
    /// <summary>Le scelte come le ha date il server; null se la lettura non è riuscita (allora valgono quelle di serie).</summary>
    Riservatezza? riservatezzaLetta;
    List<LegameBozza> legami = [];
    string discord = "";
    EsitoHandle? esitoHandle;
    string? avviso;
    bool attesa;
    string cercaBrano = "", cercaDisco = "";
    IReadOnlyList<Track> brani = [];
    IReadOnlyList<Album> dischi = [];
    CancellationTokenSource? cercaAnnulla, handleAnnulla;

    readonly Decorator anteprima = new();
    readonly Decorator destra = new();
    readonly Decorator statoHandle = new();
    readonly Decorator risultatiBrani = new();
    readonly Decorator risultatiDischi = new();
    TextBlock? contoBio;

    public FoglioModificaProfilo(AppModel app, Action? chiudi = null)
    {
        this.app = app;
        this.chiudi = chiudi ?? (() => app.Foglio = null);
        Width = 880; Height = 620;
        this.Fondo("Fondo");
        if (ProssimaScheda is { } voluta) { scheda = voluta; ProssimaScheda = null; }
        if (app.Profilo is { } subito) Prepara(subito);
        var griglia = new Grid { ColumnDefinitions = new ColumnDefinitions("336,1,*") };
        griglia.Children.Add(anteprima);
        var filo = Filo(1, double.NaN);
        Grid.SetColumn(filo, 1);
        griglia.Children.Add(filo);
        destra.Margin = new Thickness(20);
        Grid.SetColumn(destra, 2);
        griglia.Children.Add(destra);
        Content = griglia;
        Disegna();
        Lavori.Avvia(Carica);
    }

    // MARK: Disegno

    void Disegna()
    {
        // i pezzi tenuti fra un disegno e l'altro vanno staccati da quello di prima: prima ogni ridisegno con la scheda
        // Identity aperta (Save, la fine del caricamento) si fermava con un errore, e il foglio restava quello di prima
        foreach (var tenuto in new Control[] { statoHandle, risultatiBrani, risultatiDischi })
        {
            if (tenuto.Parent is Panel pannello) pannello.Children.Remove(tenuto);
            else if (tenuto.Parent is Decorator cornice) cornice.Child = null;
            else if (tenuto.Parent is ContentControl contenitore) contenitore.Content = null;
        }
        Anteprima();
        var titolo = Testo("Edit profile", 21, Peso.Grassetto, stretto: -0.02);
        titolo.Margin = new Thickness(0, 0, 0, 14);
        var schede = new SegmentiPiano<Scheda>(Enum.GetValues<Scheda>().Select(s => (s, Nome(s))).ToList(), scheda, s => { scheda = s; Disegna(); });
        var corpo = scheda switch
        {
            Scheda.Identita => Identita(),
            Scheda.Aspetto => AspettoScheda(),
            Scheda.Musica => Musica(),
            Scheda.Badge => BadgeScheda(),
            Scheda.Legami => LegamiScheda(),
            _ => RiservatezzaScheda(),
        };
        corpo.Margin = new Thickness(0, 18);
        var scorre = new ScrollViewer { Content = corpo, VerticalScrollBarVisibility = ScrollBarVisibility.Hidden, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
        var salva = new Pillola(attesa ? "One moment" : "Save", Salva) { IsEnabled = !attesa && pronto };
        var tasti = FilaLarga(8, avviso is null ? new Panel().Allarga() : RigaAvviso(avviso).Allarga(), new Pillola("Cancel", chiudi, quieta: true), salva);
        tasti.Margin = new Thickness(0, 12, 0, 0);
        var colonna = new Grid { RowDefinitions = new RowDefinitions("Auto,Auto,*,Auto") };
        colonna.Children.Add(titolo);
        Grid.SetRow(schede, 1); colonna.Children.Add(schede);
        Grid.SetRow(scorre, 2); colonna.Children.Add(scorre);
        Grid.SetRow(tasti, 3); colonna.Children.Add(tasti);
        destra.Child = colonna;
    }

    /// <summary>La scheda dal vivo: quello che si cambia a destra si vede subito qui.</summary>
    void Anteprima()
    {
        var scheda = new SchedaProfilo(app, bozza, 300, anteprima: true) { Margin = new Thickness(18), VerticalAlignment = VerticalAlignment.Top };
        anteprima.Child = new ScrollViewer { Content = scheda, VerticalScrollBarVisibility = ScrollBarVisibility.Hidden, ClipToBounds = true };
    }

    void Cambia(Func<Profilo, Profilo> modifica, bool tutto = true)
    {
        bozza = modifica(bozza);
        if (tutto) Disegna(); else Anteprima();
    }

    // MARK: Identità

    Control Identita()
    {
        var foto = new SceltaImmagine(app.Rete, "Photo", bozza.Foto, u => Cambia(p => p with { Foto = u }), tonda: true) { Width = 96, HorizontalAlignment = HorizontalAlignment.Left };
        var banner = new SceltaImmagine(app.Rete, "Banner", bozza.Banner, u => Cambia(p => p with { Banner = u }));
        var immagini = FilaLarga(14, foto, banner.Allarga());
        var nome = new Campo("The name others see", bozza.Nome, t => Cambia(p => p with { Nome = t }, false));
        var handle = new Campo("name", bozza.Handle, t =>
        {
            var pulito = new string(t.ToLowerInvariant().Where(c => !char.IsWhiteSpace(c)).ToArray());
            Cambia(p => p with { Handle = pulito }, false);
            ControllaHandle();
        }, prefisso: "@");
        statoHandle.Margin = new Thickness(14, 0);
        StatoHandle();
        var pronomi = new Campo("How you'd like to be referred to", bozza.Pronomi, t => Cambia(p => p with { Pronomi = t }, false));
        var luogo = new Campo("Where you are", bozza.Luogo, t => Cambia(p => p with { Luogo = t }, false));
        contoBio = Testo($"{bozza.Bio.Length} of 190", 11, Peso.Medio, bozza.Bio.Length >= 190 ? "Inchiostro" : "Inchiostro3").Cifre();
        var bio = new Campo("A couple of lines about you and what you listen to", bozza.Bio, t =>
        {
            var corta = t.Length > 190 ? t[..190] : t;
            Cambia(p => p with { Bio = corta }, false);
            if (contoBio is not null) { contoBio.Text = $"{corta.Length} of 190"; contoBio.Colore(TextBlock.ForegroundProperty, corta.Length >= 190 ? "Inchiostro" : "Inchiostro3"); }
        }, righe: 4, raggio: 16, altezza: 84);
        bio.Casella.MaxLength = 190;
        contoBio.HorizontalAlignment = HorizontalAlignment.Right;
        contoBio.VerticalAlignment = VerticalAlignment.Bottom;
        contoBio.Margin = new Thickness(0, 0, 14, 8);
        bio.Children.Add(contoBio);
        return Pila(14, immagini,
            Voce("Name", nome),
            Voce("@name", Pila(6, handle, statoHandle), alto: true),
            Voce("Pronouns", pronomi),
            Voce("Location", luogo),
            Voce("Bio", bio, alto: true));
    }

    /// <summary>Sotto il nome con la chiocciola: le regole, oppure se quello nuovo è libero.</summary>
    void StatoHandle()
    {
        if (bozza.Handle == originale?.Handle || bozza.Handle.Length == 0)
        {
            statoHandle.Child = Testo(RegoleHandle.InBreve, 12, Peso.Medio, "Inchiostro2", righe: 3);
            return;
        }
        statoHandle.Child = esitoHandle?.Tipo switch
        {
            null => Testo("Checking", 12, Peso.Medio, "Inchiostro3"),
            EsitoHandleTipo.Libero => Fila(6, new Icona { Nome = "checkmark", Misura = 10.5, Peso = PesoIcona.Grassetto, VerticalAlignment = VerticalAlignment.Center }.Colore(Icona.ColoreProperty, "AccentoTesto"),
                                          Testo($"@{bozza.Handle} is available. Two changes every 14 days.", 12, Peso.Semi)),
            EsitoHandleTipo.Occupato => RigaAvviso($"@{bozza.Handle} is already taken"),
            EsitoHandleTipo.Riservato => RigaAvviso("This name can't be used"),
            _ => RigaAvviso(esitoHandle.Difetto ?? ""),
        };
    }

    void ControllaHandle()
    {
        esitoHandle = null;
        StatoHandle();
        handleAnnulla?.Cancel();
        if (bozza.Handle.Length == 0 || bozza.Handle == originale?.Handle) return;
        var annulla = handleAnnulla = new CancellationTokenSource();
        var cercato = bozza.Handle;
        Lavori.Avvia(async () =>
        {
            await Task.Delay(280, annulla.Token);
            var esito = await app.Servizi.Account.HandleLibero(cercato);
            if (annulla.IsCancellationRequested) return;
            await Dispatcher.UIThread.InvokeAsync(() => { esitoHandle = esito; StatoHandle(); });
        });
    }

    // MARK: Aspetto

    bool AppScura => ActualThemeVariant == ThemeVariant.Dark;

    /// <summary>Colore della scheda, nome e anello. Il colore si sceglie solo come tinta: la luce la mette l'app, per tema.</summary>
    Control AspettoScheda()
    {
        var coppie = new GrigliaSchede { Colonne = 8, Spazio = 4, SpazioRighe = 8 };
        foreach (var coppia in Coppia.Tutte)
        {
            var c = coppia;
            coppie.Children.Add(TesseraCoppia(c, bozza.Sfumatura.SequenceEqual(c.Tinte), () => Cambia(p => p with { Sfumatura = c.Tinte })));
        }
        var versi = Fila(8);
        foreach (var gradi in new[] { 90.0, 135, 180, 225 })
        {
            var g = gradi;
            var scelto = (int)Math.Round(bozza.Verso) == (int)g;
            // la freccia di base punta in basso a destra: 135 gradi
            var freccia = new Icona { Nome = "arrow.down.right", Misura = 12, Peso = PesoIcona.Semi, RenderTransform = new RotateTransform(g - 135) }
                .Colore(Icona.ColoreProperty, scelto ? "Fondo" : "Inchiostro2");
            var b = Premi(new Border { Width = 32, Height = 32, CornerRadius = new CornerRadius(10), Child = freccia }.Fondo(scelto ? "Inchiostro" : "Piano"),
                          () => Cambia(p => p with { Verso = g }), $"Direction {(int)g} degrees");
            ToolTip.SetTip(b, null);
            versi.Children.Add(b);
        }
        var direzione = FilaLarga(8, Testo("Direction", 12.5, Peso.Medio, "Inchiostro2").Allinea(v: VerticalAlignment.Center).Allarga(), versi);
        var colore = Pila(10, Titoletto("Color"), coppie, direzione, RigaColore("From", 0), RigaColore("To", 1));

        var caratteri = new SegmentiPiano<Profilo.CarattereNome>(Enum.GetValues<Profilo.CarattereNome>().Select(c => (c, c.Nome())).ToList(), bozza.Carattere,
                                                                  c => Cambia(p => p with { Carattere = c }));
        var effetti = new GrigliaSchede { Colonne = 7, Spazio = 6, SpazioRighe = 6 };
        var tinta = new TintaProfilo(bozza, AppScura, seguiNeutri: false);
        foreach (var effetto in Enum.GetValues<Profilo.EffettoNome>())
        {
            var e = effetto;
            effetti.Children.Add(TesseraEffetto(e, bozza.Carattere, tinta, bozza.Effetto == e, () => Cambia(p => p with { Effetto = e })));
        }
        var nome = Pila(10, Titoletto("Name"), caratteri, effetti);

        // lo stile e, accanto, il colore: su una riga sola, così la scheda Look sta tutta nel foglio
        var modo = bozza.AnelloFoto is { } a ? (a.Doppio ? 2 : 1) : 0;
        var stile = new SegmentiPiano<int>([(0, "None"), (1, "Line"), (2, "Double")], modo, m =>
            Cambia(p => p with { AnelloFoto = m == 0 ? null : new Profilo.Anello(p.AnelloFoto?.Colore ?? ColoreAnelloProfilo, m == 2) })) { Width = 186 };
        var anello = Fila(10, stile);
        if (bozza.AnelloFoto is { } attuale)
            anello.Children.Add(SceltaAnello(attuale.Colore, ColoreAnelloProfilo, c => Cambia(p => p with { AnelloFoto = p.AnelloFoto! with { Colore = c } })));
        return Pila(20, colore, nome, Pila(10, Titoletto("Photo ring"), anello));
    }

    /// <summary>Il colore dell'anello che viene dalle tinte, come lo disegnava la scheda prima della scelta: il primo campione.</summary>
    uint ColoreAnelloProfilo => Tema.Esadecimale(new TintaProfilo(bozza, AppScura).Anello);

    static TextBlock Titoletto(string testo) => Testo(testo, 13, Peso.Semi);

    /// <summary>Una riga del colore: il cursore della tinta e, accanto, il bianco e il nero, che non sono tinte.</summary>
    Control RigaColore(string titolo, int posto)
    {
        Oklch? attuale = posto < bozza.Sfumatura.Count ? Oklch.DaHex(bozza.Sfumatura[posto]) : null;
        var neutro = attuale is { } at && TintaProfilo.Neutro(at);
        var cursore = new CursoreTinta(titolo, attuale?.H ?? 0, neutro, h =>
        {
            var colori = Due();
            colori[posto] = Oklch.Campione(h).Hex;
            Cambia(p => p with { Sfumatura = colori }, false);
        }, () => Disegna());
        var bianco = CampioneNeutro(true, neutro && (attuale?.L ?? 0) >= 0.5, () => Imposta(0xFFFFFF, posto));
        var nero = CampioneNeutro(false, neutro && (attuale?.L ?? 1) < 0.5, () => Imposta(0x000000, posto));
        return FilaLarga(8, cursore.Allarga(), bianco, nero);
    }

    List<uint> Due()
    {
        var colori = bozza.Sfumatura.ToList();
        while (colori.Count < 2) colori.Add(colori.Count > 0 ? colori[^1] : Coppia.Tutte[0].Tinte[0]);
        return colori.Take(2).ToList();
    }

    void Imposta(uint colore, int posto)
    {
        var colori = Due();
        colori[posto] = colore;
        Cambia(p => p with { Sfumatura = colori });
    }

    /// <summary>
    /// Una coppia pronta: la sfumatura com'è a luce di campione, il nome sotto. Scelta, ha un filo d'inchiostro attorno a
    /// 3 punti (raggio 8 dentro, 11 fuori).
    /// </summary>
    static Control TesseraCoppia(Coppia coppia, bool scelta, Action azione)
    {
        var da = Oklch.DaHex(coppia.Tinte[0]).Dentro(0.7, 0.13);
        var a = Oklch.DaHex(coppia.Tinte[1]).Dentro(0.62, 0.13);
        var pennello = new LinearGradientBrush { StartPoint = new RelativePoint(0, 0.5, RelativeUnit.Relative), EndPoint = new RelativePoint(1, 0.5, RelativeUnit.Relative) };
        for (var passo = 0; passo <= 4; passo++)
        {
            var punto = da.Verso(a, passo / 4.0);
            pennello.GradientStops.Add(new GradientStop(punto.Dentro(punto.L, punto.C).Colore, passo / 4.0));
        }
        var striscia = new Border { Height = 26, CornerRadius = new CornerRadius(8), Background = pennello, Margin = new Thickness(3) };
        var cornice = new Panel { Children = { striscia } };
        if (scelta) cornice.Children.Add(new Border { CornerRadius = new CornerRadius(11), BorderThickness = new Thickness(1.5) }.Colore(Border.BorderBrushProperty, "Inchiostro"));
        var nome = Testo(coppia.Nome, 10, Peso.Semi, scelta ? "Inchiostro" : "Inchiostro2");
        nome.HorizontalAlignment = HorizontalAlignment.Center;
        var b = Premi(Pila(6, cornice, nome), azione, coppia.Nome);
        ToolTip.SetTip(b, null);
        return b;
    }

    /// <summary>Una tessera per l'effetto del nome: «Aa» con l'effetto vero, il nome sotto. Passandoci sopra l'effetto riparte.</summary>
    static Control TesseraEffetto(Profilo.EffettoNome effetto, Profilo.CarattereNome carattere, TintaProfilo tinta, bool scelto, Action azione)
    {
        var aa = new NomeProfilo("Aa", effetto, carattere, tinta, 16) { Height = 24, HorizontalAlignment = HorizontalAlignment.Center };
        var nome = Testo(effetto.Nome(), 10, Peso.Semi, scelto ? "Inchiostro" : "Inchiostro2");
        nome.HorizontalAlignment = HorizontalAlignment.Center;
        var pila = Pila(5, aa, nome);
        pila.VerticalAlignment = VerticalAlignment.Center;
        var tessera = new Panel { Height = 58, Children = { new Border { CornerRadius = new CornerRadius(12) }.Fondo("Piano"), pila } };
        if (scelto) tessera.Children.Add(new Border { CornerRadius = new CornerRadius(12), BorderThickness = new Thickness(1.5) }.Colore(Border.BorderBrushProperty, "Inchiostro"));
        var b = Premi(tessera, azione, $"Name effect: {effetto.Nome()}");
        ToolTip.SetTip(b, null);
        return b;
    }

    /// <summary>Il bianco o il nero accanto al cursore della tinta. Scelto, ha un filo d'inchiostro attorno a 3 punti.</summary>
    static Control CampioneNeutro(bool bianco, bool scelto, Action azione)
    {
        var tondo = new Panel { Width = 26, Height = 26, Background = Brushes.Transparent };
        tondo.Children.Add(new Ellipse { Width = 20, Height = 20, Fill = new SolidColorBrush(bianco ? Colors.White : Color.FromRgb(0x11, 0x11, 0x11)), StrokeThickness = 1 }.Colore(Shape.StrokeProperty, "Filo"));
        if (scelto) tondo.Children.Add(new Ellipse { StrokeThickness = 1.5, Margin = new Thickness(0.75) }.Colore(Shape.StrokeProperty, "Inchiostro"));
        var b = Premi(tondo, azione, bianco ? "White" : "Black");
        b.VerticalAlignment = VerticalAlignment.Center;
        return b;
    }

    /// <summary>
    /// Il colore dell'anello della foto: quello delle tinte, bianco, nero, qualche colore pronto e uno a piacere. I tondi
    /// hanno un filo attorno, così il bianco si vede anche sul chiaro; quello scelto ha l'anello d'inchiostro.
    /// </summary>
    static Control SceltaAnello(uint hex, uint diProfilo, Action<uint> scegli)
    {
        (uint, string)[] campioni = [(diProfilo, "Profile color"), (0xFFFFFF, "White"), (0x000000, "Black"), (0xF2C14E, "Gold"), (0xC9D1DF, "Silver"),
                                     (0xF71735, "Strawberry"), (0x6FA3E0, "Sky"), (0x8D5BC4, "Plum")];
        var fila = Fila(6);
        foreach (var (colore, nome) in campioni)
        {
            var c = colore;
            var b = Premi(new Campione(Tema.Colore(c), c == hex, filo: true), () => scegli(c), $"Ring color: {nome}");
            ToolTip.SetTip(b, nome);
            fila.Children.Add(b);
        }
        fila.Children.Add(new PozzettoColore(hex, "Ring color: custom", scegli, !campioni.Any(x => x.Item1 == hex), mostraSempre: false));
        fila.VerticalAlignment = VerticalAlignment.Center;
        return fila;
    }

    // MARK: Musica

    Control Musica()
    {
        var canzoni = Pila(10, Titoletto("Profile songs"));
        if (bozza.Inni.Count > 0)
        {
            // le canzoni scelte, nell'ordine in cui compaiono sulla scheda
            var lista = new StackPanel();
            for (var posto = 0; posto < bozza.Inni.Count; posto++)
            {
                var p = posto;
                var inno = bozza.Inni[posto];
                if (posto > 0) lista.Children.Add(Filo().Margine(52, 0, 0, 0));
                var riga = FilaLarga(6, RigaBranoBreve(app.Rete, inno).Allarga(),
                    Freccina("chevron.up", $"Move {inno.Title} up", p == 0, () => SpostaInno(p, -1)),
                    Freccina("chevron.down", $"Move {inno.Title} down", p == bozza.Inni.Count - 1, () => SpostaInno(p, 1)),
                    new PulsanteIcona("xmark", $"Remove {inno.Title}", () => Cambia(x => x with { Inni = x.Inni.Where(i => i.Key != inno.Key).ToList() }), 10, 24));
                riga.Margin = new Thickness(6, 6, 8, 6);
                lista.Children.Add(riga);
            }
            canzoni.Children.Add(new Border { CornerRadius = new CornerRadius(14), Child = lista }.Fondo("Piano"));
        }
        if (bozza.Inni.Count < 3)
        {
            canzoni.Children.Add(new Campo(bozza.Inni.Count == 0 ? "Search for a song" : "Search for another song", cercaBrano, t => { cercaBrano = t; Cerca(t, true); }, icona: "magnifyingglass"));
            RisultatiBrani();
            canzoni.Children.Add(risultatiBrani);
        }
        else canzoni.Children.Add(Testo("Three songs is the limit. Remove one to add another.", 12.5, Peso.Medio, "Inchiostro2"));

        var vetrina = Pila(10, Titoletto("Showcase"));
        if (bozza.Vetrina.Count > 0)
        {
            var dischiScelti = Fila(10);
            dischiScelti.Margin = new Thickness(0, 4, 0, 0);
            foreach (var album in bozza.Vetrina.Take(6))
            {
                var a = album;
                dischiScelti.Children.Add(DiscoInVetrina(a, () => Cambia(x => x with { Vetrina = x.Vetrina.Where(v => v.Id != a.Id).ToList() })));
            }
            vetrina.Children.Add(dischiScelti);
        }
        if (bozza.Vetrina.Count < 6)
        {
            vetrina.Children.Add(new Campo("Search for an album to showcase", cercaDisco, t => { cercaDisco = t; Cerca(t, false); }, icona: "magnifyingglass"));
            RisultatiDischi();
            vetrina.Children.Add(risultatiDischi);
        }
        else vetrina.Children.Add(Testo("The showcase is full: six albums. Remove one to add another.", 12.5, Peso.Medio, "Inchiostro2"));
        return Pila(22, canzoni, vetrina);
    }

    static Control Freccina(string icona, string etichetta, bool spenta, Action azione)
    {
        var b = new PulsanteIcona(icona, etichetta, azione, 11, 24, spenta ? "Inchiostro3" : "Inchiostro2") { IsEnabled = !spenta };
        if (spenta) b.Simbolo.Opacity = 0.5;
        return b;
    }

    void RisultatiBrani()
    {
        var pila = Pila(10);
        foreach (var brano in brani.Where(b => bozza.Inni.All(i => i.Key != b.Key)).Take(4))
        {
            var b = brano;
            var riga = FilaLarga(10, RigaBranoBreve(app.Rete, b).Allarga(), Pillolina("Add", () => { cercaBrano = ""; brani = []; Cambia(x => x with { Inni = x.Inni.Append(b).ToList() }); }));
            riga.Margin = new Thickness(6, 0);
            pila.Children.Add(riga);
        }
        risultatiBrani.Child = pila.Children.Count > 0 ? pila : null;
    }

    void RisultatiDischi()
    {
        var pila = Pila(10);
        foreach (var disco in dischi.Where(d => bozza.Vetrina.All(v => v.Id != d.Id)).Take(4))
        {
            var d = disco;
            var copertina = new Copertina(app.Rete, d.Artwork?.Ridotta(120), 8, pixel: 108) { Width = 36, Height = 36 };
            var righe = DueRighe(d.Title, d.ArtistLine);
            righe.VerticalAlignment = VerticalAlignment.Center;
            var riga = FilaLarga(10, copertina, righe.Allarga(), Pillolina("Add", () => Cambia(x => x with { Vetrina = x.Vetrina.Append(d).ToList() })));
            riga.Margin = new Thickness(6, 0);
            pila.Children.Add(riga);
        }
        risultatiDischi.Child = pila.Children.Count > 0 ? pila : null;
    }

    /// <summary>Cerca nel catalogo quando la scrittura si ferma.</summary>
    void Cerca(string testo, bool diBrani)
    {
        cercaAnnulla?.Cancel();
        var annulla = cercaAnnulla = new CancellationTokenSource();
        var pulito = testo.Trim();
        Lavori.Avvia(async () =>
        {
            RisultatiRicerca trovati = new();
            if (pulito.Length >= 2)
            {
                await Task.Delay(300, annulla.Token);
                try { trovati = await app.Servizi.Catalogo.Cerca(pulito, annulla.Token); } catch (Exception) when (!annulla.IsCancellationRequested) { }
            }
            if (annulla.IsCancellationRequested) return;
            await Dispatcher.UIThread.InvokeAsync(() =>
            {
                if (diBrani) { brani = trovati.Brani; RisultatiBrani(); } else { dischi = trovati.Album; RisultatiDischi(); }
            });
        });
    }

    static Button Pillolina(string titolo, Action azione)
    {
        var t = Testo(titolo, 12, Peso.Grassetto);
        t.VerticalAlignment = VerticalAlignment.Center;
        var b = Premi(new Border { Height = 28, Padding = new Thickness(12, 0), CornerRadius = new CornerRadius(14), Child = t }.Fondo("Piano"), azione);
        b.VerticalAlignment = VerticalAlignment.Center;
        return b;
    }

    /// <summary>Un disco della vetrina nel foglio: passandoci sopra compare la croce per toglierlo.</summary>
    Control DiscoInVetrina(Album album, Action togli)
    {
        var copertina = new Copertina(app.Rete, album.Artwork?.Ridotta(200), 10, pixel: 192) { Width = 64, Height = 64 };
        var croce = Premi(new Border
        {
            CornerRadius = new CornerRadius(10),
            Child = new Icona { Nome = "xmark", Misura = 13, Peso = PesoIcona.Semi }.Colore(Icona.ColoreProperty, "Inchiostro"),
        }.Fondo("FondoVelato"), togli, $"Remove {album.Title} from the showcase");
        croce.Opacity = 0;
        croce.Morbido();
        ToolTip.SetTip(croce, album.Title);
        var disco = new Panel { Width = 64, Height = 64, Children = { copertina, croce } };
        disco.PointerEntered += (_, _) => croce.Opacity = 1;
        disco.PointerExited += (_, _) => croce.Opacity = 0;
        return disco;
    }

    void SpostaInno(int posto, int passo)
    {
        var arrivo = posto + passo;
        if (posto < 0 || arrivo < 0 || posto >= bozza.Inni.Count || arrivo >= bozza.Inni.Count) return;
        var inni = bozza.Inni.ToList();
        (inni[posto], inni[arrivo]) = (inni[arrivo], inni[posto]);
        Cambia(p => p with { Inni = inni });
    }

    // MARK: Badge

    Control BadgeScheda()
    {
        var tutti = bozza.BadgeOttenuti.Count == 0 ? bozza.Badge : bozza.BadgeOttenuti;
        var altri = tutti.Where(uno => bozza.Badge.All(b => b.Chiave != uno.Chiave)).ToList();
        var pila = Pila(10, Titoletto("Shown on your profile"));
        if (bozza.Badge.Count == 0) pila.Children.Add(Testo("None. Choose below which ones to show, up to six.", 12.5, Peso.Medio, "Inchiostro2"));
        for (var posto = 0; posto < bozza.Badge.Count; posto++)
        {
            var p = posto;
            var uno = bozza.Badge[posto];
            pila.Children.Add(RigaBadge(uno,
                Freccina("chevron.up", $"Move {uno.Aspetto.Nome} up", p == 0, () => SpostaBadge(p, -1)),
                Freccina("chevron.down", $"Move {uno.Aspetto.Nome} down", p == bozza.Badge.Count - 1, () => SpostaBadge(p, 1)),
                new PulsanteIcona("xmark", $"Hide {uno.Aspetto.Nome}", () => Cambia(x => x with { Badge = x.Badge.Where(b => b.Chiave != uno.Chiave).ToList() }), 10, 24)));
        }
        if (altri.Count > 0)
        {
            pila.Children.Add(Titoletto("Your other badges").Margine(0, 10, 0, 0));
            foreach (var uno in altri)
            {
                var u = uno;
                var mostra = Pillolina("Show", () => Cambia(x => x with { Badge = x.Badge.Append(u).ToList() }));
                mostra.IsEnabled = bozza.Badge.Count < 6;
                mostra.Opacity = bozza.Badge.Count >= 6 ? 0.4 : 1;
                Avalonia.Automation.AutomationProperties.SetName(mostra, $"Show {u.Aspetto.Nome}");
                pila.Children.Add(RigaBadge(u, mostra));
            }
        }
        return pila;
    }

    static Control RigaBadge(Badge uno, params Control[] azioni)
    {
        var disegno = new Panel { Width = 28, Height = 28, Children = { new DisegnoBadge(uno.Id, uno.Livello, 24) { HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center } } };
        var righe = DueRighe(uno.Aspetto.Nome + (uno.Stagione is { } s ? ", " + Badge.Mese(s) : ""), uno.Aspetto.Spiegazione);
        righe.VerticalAlignment = VerticalAlignment.Center;
        var tutto = new List<Control?> { disegno, righe.Allarga() };
        tutto.AddRange(azioni);
        var riga = FilaLarga(10, tutto.ToArray());
        riga.Height = 38;
        foreach (var a in azioni) a.VerticalAlignment = VerticalAlignment.Center;
        return riga;
    }

    void SpostaBadge(int posto, int passo)
    {
        var arrivo = posto + passo;
        if (posto < 0 || arrivo < 0 || posto >= bozza.Badge.Count || arrivo >= bozza.Badge.Count) return;
        var lista = bozza.Badge.ToList();
        (lista[posto], lista[arrivo]) = (lista[arrivo], lista[posto]);
        Cambia(p => p with { Badge = lista });
    }

    // MARK: Legami

    Control LegamiScheda()
    {
        var pila = Pila(10);
        foreach (var legame in legami)
        {
            var l = legame;
            var tipo = ProfiloEstensioni.TipiLegame.FirstOrDefault(t => t.Id == l.Tipo);
            var menu = MenuPillola(tipo.Nome ?? "Other", ProfiloEstensioni.TipiLegame.Select(t => new VoceMenu(t.Nome, () => { l.Tipo = t.Id; Disegna(); })).ToList(), largo: 112);
            var campo = new Campo("https://", l.Testo, t => l.Testo = t, icona: tipo.Icona ?? "link");
            var togli = new PulsanteIcona("xmark", "Remove this link", () => { legami.Remove(l); Disegna(); }, 10, 24) { VerticalAlignment = VerticalAlignment.Center };
            pila.Children.Add(FilaLarga(8, menu, campo.Allarga(), togli));
        }
        if (legami.Count < 6) pila.Children.Add(new Pillola("Add a link", () => { legami.Add(new LegameBozza()); Disegna(); }, quieta: true) { HorizontalAlignment = HorizontalAlignment.Left });
        pila.Children.Add(Testo("Up to six, only addresses that start with https.", 12.5, Peso.Medio, "Inchiostro2"));
        pila.Children.Add(Voce("Discord", new Campo("Your name on Discord", discord, t => { discord = t; Cambia(p => p with { Discord = t.Trim().Length == 0 ? null : t.Trim() }, false); }, icona: "bubble.left")).Margine(0, 12, 0, 0));
        return pila;
    }

    // MARK: Riservatezza

    Control RiservatezzaScheda()
    {
        var r = riservatezza;
        return Pila(16,
            new RigaInterruttore("Share what I listen to", "Friends see the current song", r.CondividiAscolto, v => { riservatezza = riservatezza with { CondividiAscolto = v }; Disegna(); }),
            new RigaInterruttore("Private session", "For a while nothing shows or counts toward the leaderboard", r.SessionePrivata, v => riservatezza = riservatezza with { SessionePrivata = v }),
            new RigaInterruttore("Appear on the leaderboard", "Without it you still listen, but your name isn't there", r.InClassifica, v => riservatezza = riservatezza with { InClassifica = v }),
            new RigaInterruttore("Show profile views", "Everyone sees the number next to the eye", r.MostraVisite, v => riservatezza = riservatezza with { MostraVisite = v }),
            new RigaInterruttore("Appear in search", "Without it, only people who know your @name can add you", r.Trovabile, v => riservatezza = riservatezza with { Trovabile = v }),
            Pila(8, Testo("Who can send you friend requests", 13, Peso.Semi),
                new SegmentiPiano<Richieste>([(Richieste.Tutti, "Everyone"), (Richieste.AmiciDiAmici, "Friends of friends"), (Richieste.Nessuno, "No one")], r.Richieste,
                    v => { riservatezza = riservatezza with { Richieste = v }; Disegna(); }) { Width = 390, HorizontalAlignment = HorizontalAlignment.Left }),
            // chi può seguire la mia sessione: senza condividere quello che ascolto non c'è niente da seguire
            Pila(8, Testo("Who can listen along", 13, Peso.Semi),
                Spento(new SegmentiPiano<ChiAscolta>(
                    [(ChiAscolta.Tutti, ChiAscolta.Tutti.Nome()), (ChiAscolta.AmiciEFollower, ChiAscolta.AmiciEFollower.Nome()),
                     (ChiAscolta.Amici, ChiAscolta.Amici.Nome()), (ChiAscolta.Nessuno, ChiAscolta.Nessuno.Nome())], r.AscoltoInsieme,
                    v => { riservatezza = riservatezza with { AscoltoInsieme = v }; Disegna(); }) { Width = 470, HorizontalAlignment = HorizontalAlignment.Left },
                    r.CondividiAscolto)),
            // a chi si mostrano i gusti: la sintesi la condivide il Mac (Share my taste); qui si sceglie solo a chi
            Pila(8, Testo("Who sees my taste", 13, Peso.Semi),
                Spento(new SegmentiPiano<bool>([(false, "Friends"), (true, "Everyone")], r.GustiATutti,
                    v => { riservatezza = riservatezza with { GustiATutti = v }; Disegna(); }) { Width = 260, HorizontalAlignment = HorizontalAlignment.Left },
                    r.CondividiGusti)));
    }

    /// <summary>Un comando che vale solo se un altro è acceso: spento si vede più chiaro e non si tocca.</summary>
    static Control Spento(Control comando, bool acceso)
    {
        comando.IsEnabled = acceso;
        comando.Opacity = acceso ? 1 : 0.45;
        return comando;
    }

    // MARK: Pezzi

    /// <summary>Una riga del modulo: il nome a sinistra, sempre nella stessa colonna, il comando a destra.</summary>
    static Control Voce(string titolo, Control comando, bool alto = false)
    {
        var t = Testo(titolo, 13, Peso.Semi);
        // il nome sta su una riga anche quando è un filo più largo della colonna: sporge nello spazio accanto
        t.TextTrimming = TextTrimming.None;
        t.VerticalAlignment = alto ? VerticalAlignment.Top : VerticalAlignment.Center;
        t.Margin = new Thickness(0, alto ? 10 : 0, 0, 0);
        var g = new Grid { ColumnDefinitions = new ColumnDefinitions("76,*"), ColumnSpacing = 12 };
        g.Children.Add(t);
        Grid.SetColumn(comando, 1);
        g.Children.Add(comando);
        return g;
    }

    // MARK: Azioni

    async Task Carica()
    {
        Profilo? profilo = null;
        try { profilo = await app.Servizi.Sociale.Profilo(null); } catch { }
        Riservatezza? scelte = null;
        try { scelte = await app.Servizi.Sociale.Riservatezza(); } catch { }
        await Dispatcher.UIThread.InvokeAsync(() =>
        {
            if (profilo is not null) Prepara(profilo);
            if (scelte is not null) { riservatezza = scelte; riservatezzaLetta = scelte; }
            pronto = true;
            Disegna();
        });
    }

    void Prepara(Profilo profilo)
    {
        originale = profilo;
        // le schede salvate prima potevano avere nessun colore, uno o tre: qui si lavora sempre con le due che si vedono
        bozza = profilo with { Sfumatura = profilo.TinteScheda() };
        legami = profilo.Legami.Select(l => new LegameBozza { Tipo = l.Tipo, Testo = l.Url.OriginalString }).ToList();
        discord = profilo.Discord ?? "";
    }

    void Salva()
    {
        if (originale is not { } prima || attesa) return;
        var pronti = new List<Profilo.Legame>();
        foreach (var legame in legami)
        {
            var testo = legame.Testo.Trim();
            if (testo.Length == 0) continue;
            if (!Uri.TryCreate(testo, UriKind.Absolute, out var url) || url.Scheme != "https" || url.Host.Length == 0)
            {
                scheda = Scheda.Legami;
                avviso = "Links must start with https://";
                Disegna();
                return;
            }
            pronti.Add(new Profilo.Legame(legame.Tipo, url));
        }
        // il colore che rappresenta la persona negli elenchi è la prima tinta della scheda; l'accento dell'app non si tocca
        var modifica = new ModificaProfilo
        {
            Nome = bozza.Nome, Handle = bozza.Handle, Bio = bozza.Bio, Accento = bozza.Tinta(), Sfumatura = bozza.Sfumatura, Verso = bozza.Verso,
            BadgeInVista = bozza.Badge, Pronomi = bozza.Pronomi.Trim(), Luogo = bozza.Luogo.Trim(),
            // un'immagine nuova è un file del disco; se prima c'era e ora non c'è più, va tolta
            NuovaFoto = bozza.Foto != prima.Foto ? bozza.Foto : null, TogliFoto = bozza.Foto != prima.Foto && bozza.Foto is null,
            NuovoBanner = bozza.Banner != prima.Banner ? bozza.Banner : null, TogliBanner = bozza.Banner != prima.Banner && bozza.Banner is null,
            // lo sfondo della pagina non si cambia più da qui: resta com'è sul server
            SchedaOpacita = bozza.SchedaOpacita, SchedaSfocatura = bozza.SchedaSfocatura,
            Effetto = bozza.Effetto, Carattere = bozza.Carattere, Anello = bozza.AnelloFoto, Inni = bozza.Inni.Take(3).ToList(),
            Vetrina = bozza.Vetrina, Legami = pronti, Discord = discord,
        };
        var toccate = riservatezza;
        var letta = riservatezzaLetta;
        attesa = true;
        avviso = null;
        Disegna();
        Lavori.Avvia(async () =>
        {
            try
            {
                // prima la riservatezza: il profilo che torna dal salvataggio la segue già (le visite nascoste, per esempio)
                // mai lette: si riprova adesso, e vale solo quello che la persona ha toccato; se ancora non si leggono,
                // la riservatezza resta com'è sul server invece di tornare ai valori di serie
                var vere = letta;
                if (vere is null) { try { vere = await app.Servizi.Sociale.Riservatezza(); } catch { } }
                if (vere is not null)
                {
                    var scelte = letta is null ? Riservatezza.Unite(vere, toccate) : toccate;
                    await app.Servizi.Sociale.SalvaRiservatezza(scelte);
                    riservatezzaLetta = scelte;
                }
                var salvato = await app.Servizi.Sociale.Salva(modifica);
                await Dispatcher.UIThread.InvokeAsync(() => { app.Profilo = salvato; chiudi(); });
            }
            catch (Exception e) { avviso = e.Message; }
            attesa = false;
            await Dispatcher.UIThread.InvokeAsync(Disegna);
        });
    }
}

/// <summary>Una coppia di tinte pronta. Conta solo la tinta dei due colori: la luce la mette l'app.</summary>
public sealed record Coppia(string Nome, IReadOnlyList<uint> Tinte)
{
    public static readonly IReadOnlyList<Coppia> Tutte =
    [
        new("Dusk", [0x6E7FD8, 0xD07AA8]), new("Tide", [0x3E9BA8, 0x6E7FD8]), new("Moss", [0x6FA06A, 0x2F7C74]), new("Clay", [0xD0784E, 0xB85A6E]),
        new("Honey", [0xE0A63C, 0xD0784E]), new("Plum", [0x8D5BC4, 0xC45B8A]), new("Tea", [0x8CCB98, 0xC2D86A]), new("Ash", [0x8A8F98, 0x5D6B7A]),
    ];
}

/// <summary>Un cursore per la tinta: la guida mostra tutto il giro dei colori alla stessa luce, il pallino bianco è la tinta scelta.</summary>
public sealed class CursoreTinta : Grid
{
    readonly Guida guida;

    /// <param name="spento">Vero quando il colore è bianco o nero: il pallino si sbiadisce, toccando la guida si torna a una tinta.</param>
    /// <param name="lasciato">Quando si lascia il pallino: il foglio si ridisegna (i campioni bianco e nero si spengono).</param>
    public CursoreTinta(string titolo, double tinta, bool spento, Action<double> cambia, Action lasciato)
    {
        ColumnDefinitions = new ColumnDefinitions("40,*");
        ColumnSpacing = 12;
        var t = Testo(titolo, 12.5, Peso.Medio, "Inchiostro2");
        t.VerticalAlignment = VerticalAlignment.Center;
        Children.Add(t);
        guida = new Guida(tinta, spento) { Height = 22 };
        guida.Cambia = cambia;
        guida.Lasciato = lasciato;
        SetColumn(guida, 1);
        Children.Add(guida);
        Avalonia.Automation.AutomationProperties.SetName(guida, $"{titolo} color");
    }

    sealed class Guida : Control
    {
        double tinta;
        bool spento;
        public Action<double>? Cambia;
        public Action? Lasciato;
        static readonly LinearGradientBrush Giro = Fai();

        public Guida(double tinta, bool spento)
        {
            this.tinta = tinta;
            this.spento = spento;
            Cursor = new Cursor(StandardCursorType.Hand);
            PointerPressed += (_, e) => { e.Pointer.Capture(this); Sposta(e.GetPosition(this).X); };
            PointerMoved += (_, e) => { if (e.Pointer.Captured == this) Sposta(e.GetPosition(this).X); };
            PointerReleased += (_, e) => { e.Pointer.Capture(null); Lasciato?.Invoke(); };
        }

        static LinearGradientBrush Fai()
        {
            var p = new LinearGradientBrush { StartPoint = new RelativePoint(0, 0.5, RelativeUnit.Relative), EndPoint = new RelativePoint(1, 0.5, RelativeUnit.Relative) };
            for (var g = 0; g <= 360; g += 30) p.GradientStops.Add(new GradientStop(Oklch.Campione(g).Colore, g / 360.0));
            return p;
        }

        void Sposta(double x)
        {
            var largo = Math.Max(1, Bounds.Width - 18);
            tinta = Math.Min(359, Math.Max(0, (x - 9) / largo * 360));
            spento = false;
            Cambia?.Invoke(tinta);
            InvalidateVisual();
        }

        public override void Render(DrawingContext context)
        {
            var y = Bounds.Height / 2;
            context.DrawRectangle(Giro, null, new RoundedRect(new Rect(0, y - 7, Bounds.Width, 14), 7));
            var largo = Math.Max(1, Bounds.Width - 18);
            var centro = new Point(9 + largo * tinta / 360, y);
            using (context.PushOpacity(spento ? 0.35 : 1))
            {
                context.DrawRectangle(Brushes.White, null, new RoundedRect(new Rect(centro.X - 9, y - 9, 18, 18), 9), BoxShadows.Parse("0 1 3 0 #33000000"));
                context.DrawEllipse(null, new Pen(new SolidColorBrush(Color.FromArgb(46, 0, 0, 0)), 1), centro, 8.5, 8.5);
            }
        }
    }
}

/// <summary>La scelta di un'immagine: si preme e si sceglie un file. Vanno bene anche quelle animate (GIF).</summary>
public sealed class SceltaImmagine : StackPanel
{
    public SceltaImmagine(Rete rete, string titolo, Uri? url, Action<Uri?> cambia, bool tonda = false, double altezza = 64)
    {
        Spacing = 6;
        var raggio = tonda ? altezza / 2 : 14;
        var riquadro = new Panel { Height = altezza, ClipToBounds = true };
        if (tonda) riquadro.Width = altezza;
        var fondo = new Border { CornerRadius = new CornerRadius(raggio), ClipToBounds = true }.Fondo("Piano");
        if (url is not null) fondo.Child = new Immagine(rete, url, raggio, Movimenti.Accesi, 500);
        else fondo.Child = new Icona { Nome = "photo", Misura = 14 }.Colore(Icona.ColoreProperty, "Inchiostro3");
        var sopra = new Border
        {
            CornerRadius = new CornerRadius(raggio), Opacity = 0, IsHitTestVisible = false,
            Child = new Icona { Nome = "pencil", Misura = 13 }.Colore(Icona.ColoreProperty, "Inchiostro"),
        }.Fondo("FondoVelato").Morbido();
        riquadro.Children.Add(fondo);
        riquadro.Children.Add(sopra);
        var b = Premi(riquadro, () => _ = Scegli(rete, cambia), url is null ? $"Choose: {titolo}" : $"Change: {titolo}");
        ToolTip.SetTip(b, null);
        b.HorizontalAlignment = tonda ? HorizontalAlignment.Left : HorizontalAlignment.Stretch;
        if (url is not null)
        {
            b.PointerEntered += (_, _) => sopra.Opacity = 1;
            b.PointerExited += (_, _) => sopra.Opacity = 0;
        }
        Children.Add(b);
        var sotto = Fila(8, Testo(titolo, 12, Peso.Semi, "Inchiostro2"));
        if (url is not null)
        {
            var togli = PulsanteParole("Remove", () => cambia(null), "Inchiostro");
            Avalonia.Automation.AutomationProperties.SetName(togli, $"Remove: {titolo}");
            sotto.Children.Add(togli);
        }
        Children.Add(sotto);
    }

    async Task Scegli(Rete rete, Action<Uri?> cambia)
    {
        if (TopLevel.GetTopLevel(this)?.StorageProvider is not { } archivio) return;
        var scelti = await archivio.OpenFilePickerAsync(new FilePickerOpenOptions
        {
            Title = "Choose", AllowMultiple = false,
            FileTypeFilter = [new FilePickerFileType("Images") { Patterns = ["*.png", "*.jpg", "*.jpeg", "*.gif", "*.webp", "*.bmp"] }],
        });
        if (scelti.Count > 0) cambia(rete.FileScelto(scelti[0].Path));
    }
}
