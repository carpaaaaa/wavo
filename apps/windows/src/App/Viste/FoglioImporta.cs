// Traduzione di apps/mac/Sources/App/Viste/FoglioImporta.swift. Su Windows Apple Music non ha MusicKit: la sua riga
// non ha Connect e dice di usare il file della libreria, che la strada dei file legge già.
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Platform.Storage;
using Avalonia.Threading;
using App.Design;
using App.Stato;
using Track = PlayerModels.Track;
using static App.Design.Pezzi;
using static App.Design.PezziSociali;
using static App.Design.Ui;

namespace App.Viste;

/// <summary>
/// Portare qui la musica da un altro servizio: si entra con l'account (Spotify, YouTube Music), si guarda cosa c'è e
/// si sceglie cosa portare, si aspetta, si legge com'è andata. File esportati e link restano come altra strada,
/// chiusi sotto.
/// </summary>
public sealed class FoglioImporta : UserControl
{
    enum Passo { Scelta, Lettura, Anteprima, Corsa, Esito }

    /// <summary>
    /// Solo per le prove, come <c>PROVA_IMPORTA</c> del Mac: <c>account</c> (Spotify collegato, YouTube Music che
    /// aspetta l'accesso), <c>altri</c> (la strada dei file aperta), <c>scelta</c> (l'elenco), <c>avanzamento</c> (a
    /// metà strada), <c>esito</c> (com'è andata, coi brani da rivedere aperti). Vale per il prossimo foglio.
    /// </summary>
    public static string? ProssimaProva { get; set; }

    readonly AppModel app;
    Passo passo = Passo.Scelta;
    readonly List<Uri> file = [];
    string link = "";
    bool sopraZona;
    double avanzamento;
    string voceInCorso = "";
    EsitoImportazione? esito;
    bool rivedi;
    string? avviso;
    CancellationTokenSource? lavoro;
    AnteprimaImportazione? anteprima;
    HashSet<string> scelte = [];
    // gli account: quelli collegati, quello che si sta collegando, la strada dei file aperta o chiusa
    readonly HashSet<ServizioMusica> collegati = [];
    ServizioMusica? inCorso;
    string? avvisoAccount;
    CancellationTokenSource? collegamento;
    bool altriModi;

    // i pezzi che cambiano senza ridisegnare tutto: la scelta delle righe e l'avanzamento
    readonly Dictionary<string, Decorator> caselle = [];
    TextBlock? contoScelte;
    Button? tutte, nessuna;
    Panel? tastiElenco;
    BarraAvanzamento? barra;
    TextBlock? etichettaCorsa;
    Pillola? continua;

    /// <summary>Cosa si può portare da ogni servizio.</summary>
    static readonly (string Nome, string Cosa)[] Accettati =
    [
        ("Spotify", "Your data export, a CSV file, or a public playlist link"),
        ("Apple Music", "The library XML file, from File, Library, Export Library"),
        ("YouTube Music", "The Takeout archive"),
        ("Deezer", "A public playlist or profile link"),
        ("Others", "A CSV or text file, one song per line"),
    ];

    IServizioImpostazioni Servizio => app.Servizi.Impostazioni;

    public FoglioImporta(AppModel app)
    {
        this.app = app;
        Width = 620;
        this.Fondo("Fondo");
        foreach (var servizio in Enum.GetValues<ServizioMusica>())
            if (Collegabile(servizio) && Servizio.Collegato(servizio)) collegati.Add(servizio);
        // chi chiude il foglio a metà ferma l'importazione
        DetachedFromVisualTree += (_, _) => { lavoro?.Cancel(); collegamento?.Cancel(); };
        var prova = ProssimaProva;
        ProssimaProva = null;
        Disegna();
        if (prova is not null) Prova(prova);
    }

    /// <summary>Su Windows non c'è MusicKit: Apple Music arriva solo dal file della libreria.</summary>
    static bool Collegabile(ServizioMusica servizio) => servizio != ServizioMusica.Apple;

    void Prova(string prova)
    {
        if (prova == "account") { collegati.Add(ServizioMusica.Spotify); inCorso = ServizioMusica.Youtube; Disegna(); return; }
        if (prova == "altri") { altriModi = true; Disegna(); return; }
        link = Importazione.LinkDiProva;
        if (prova == "esito") rivedi = true;
        Leggi(prova == "scelta" ? null : voci =>
        {
            scelte = voci.Select(v => v.Id).ToHashSet();
            Avvia(prova == "avanzamento" ? 0.6 : null);
        });
    }

    void Disegna()
    {
        caselle.Clear();
        contoScelte = null; tutte = nessuna = null; tastiElenco = null; barra = null; etichettaCorsa = null; continua = null;
        var contenuto = passo switch
        {
            Passo.Lettura => Lettura(),
            Passo.Anteprima when anteprima is not null => Elenco(anteprima),
            Passo.Corsa => Corsa(),
            Passo.Esito when esito is not null => Resoconto(esito),
            _ => Scelta(),
        };
        contenuto.Margin = new Thickness(24);
        Content = contenuto;
    }

    static StackPanel Titolo(string testo, string sotto) =>
        Pila(4, Testo(testo, 21, Peso.Grassetto, stretto: -0.02), Testo(sotto, 13, Peso.Medio, "Inchiostro2", righe: 3));

    static Control Tasti(params Control?[] tasti)
    {
        var fila = Fila(8, tasti);
        fila.HorizontalAlignment = HorizontalAlignment.Right;
        return fila;
    }

    static Border Piano(Control figlio, Thickness margine) =>
        new Border { CornerRadius = new CornerRadius(Tema.Raggio), Padding = margine, Child = figlio }.Fondo("Piano");

    /// <summary>Una capsula sul fondo, come «Choose files»: sul piano la pillola quieta sparirebbe.</summary>
    static Button Capsula(string titolo, Action azione, string etichetta, double altezza = 32, double misura = 12.5, double margine = 16)
    {
        var t = Testo(titolo, misura, Peso.Grassetto);
        t.VerticalAlignment = VerticalAlignment.Center;
        var b = Premi(new Border { Height = altezza, Padding = new Thickness(margine, 0), CornerRadius = new CornerRadius(altezza / 2), Child = t }.Fondo("Fondo"),
                      azione, etichetta);
        ToolTip.SetTip(b, null);
        b.VerticalAlignment = VerticalAlignment.Center;
        return b;
    }

    static void Spento(Control c, bool spento, double opacita = 0.45)
    {
        c.IsEnabled = !spento;
        c.Opacity = spento ? opacita : 1;
    }

    // MARK: 1. Scelta

    Control Scelta()
    {
        continua = new Pillola("Continue", () => Leggi());
        Spento(continua, !PuoLeggere);
        return Pila(18,
            Titolo("Import", "Sign in where your music is, then pick what to bring. Each song is looked up in the catalog, one by one."),
            Account(),
            avvisoAccount is null ? null : RigaAvviso(avvisoAccount),
            Altri(),
            avviso is null ? null : RigaAvviso(avviso),
            Tasti(new Pillola("Cancel", () => app.Foglio = null, quieta: true), continua));
    }

    /// <summary>
    /// Gli account: una riga per servizio. Si entra nella pagina vera del servizio, l'app legge solo playlist e
    /// preferiti.
    /// </summary>
    Control Account()
    {
        var pila = new StackPanel();
        var servizi = Enum.GetValues<ServizioMusica>();
        for (var posto = 0; posto < servizi.Length; posto++)
        {
            if (posto > 0) pila.Children.Add(Filo().Margine(0, 14, 0, 14));
            pila.Children.Add(RigaAccount(servizi[posto]));
        }
        return Piano(pila, new Thickness(16));
    }

    Control RigaAccount(ServizioMusica servizio)
    {
        var collegato = collegati.Contains(servizio);
        var aspetta = inCorso == servizio;
        var sotto = !Collegabile(servizio) ? "Use the library file instead, from File, Library, Export Library in iTunes."
            : collegato ? "Connected. Your library will be in the list." : aspetta ? Attesa(servizio) : servizio.Cosa();
        var testi = Pila(2, Testo(servizio.Nome(), 13, Peso.Semi), Testo(sotto, 12, Peso.Medio, "Inchiostro2", righe: 3));
        testi.VerticalAlignment = VerticalAlignment.Center;
        Control? destra = null;
        if (collegato)
        {
            var spunta = new Icona { Nome = "checkmark", Misura = 12, VerticalAlignment = VerticalAlignment.Center }.Colore(Icona.ColoreProperty, "AccentoTesto");
            Avalonia.Automation.AutomationProperties.SetName(spunta, "Connected");
            destra = Fila(12, PulsanteParole("Disconnect", () => Scollega(servizio)).Allinea(v: VerticalAlignment.Center), spunta);
        }
        else if (aspetta)
        {
            var rotella = new Rotella("Inchiostro3") { VerticalAlignment = VerticalAlignment.Center };
            Avalonia.Automation.AutomationProperties.SetName(rotella, "Waiting for sign-in");
            destra = Fila(12, PulsanteParole("Cancel", FermaCollegamento).Allinea(v: VerticalAlignment.Center), rotella);
        }
        else if (Collegabile(servizio))
        {
            var connetti = Capsula("Connect", () => Collega(servizio), $"Connect {servizio.Nome()}");
            Spento(connetti, inCorso is not null);
            destra = connetti;
        }
        // la riga senza tasto ha la stessa altezza delle altre
        var riga = FilaLarga(12, testi.Allarga(), destra);
        riga.MinHeight = 32;
        return riga;
    }

    /// <summary>Cosa succede mentre si aspetta, detto per servizio.</summary>
    static string Attesa(ServizioMusica servizio) => servizio switch
    {
        ServizioMusica.Spotify => "Sign in to Spotify in the window that opened.",
        _ => "Sign in to YouTube Music in the window that opened.",
    };

    void Collega(ServizioMusica servizio)
    {
        if (inCorso is not null) return;
        avvisoAccount = null;
        inCorso = servizio;
        Disegna();
        // se il servizio mostra un errore nella sua pagina non torna mai: «Cancel» o chiudere il foglio fermano l'attesa
        var mio = collegamento = new CancellationTokenSource();
        Lavori.Avvia(async () =>
        {
            try
            {
                await Servizio.Collega(servizio, mio.Token);
                await Sul(() => collegati.Add(servizio));
            }
            catch (OperationCanceledException) { }
            catch (Exception e) { await Sul(() => avvisoAccount = Spiega(e)); }
            await Sul(() =>
            {
                if (collegamento == mio) { inCorso = null; collegamento = null; }
                if (passo == Passo.Scelta) Disegna();
            });
        });
    }

    void FermaCollegamento()
    {
        collegamento?.Cancel();
        collegamento = null;
        inCorso = null;
        Disegna();
    }

    void Scollega(ServizioMusica servizio)
    {
        collegati.Remove(servizio);
        Disegna();
        Lavori.Avvia(() => Servizio.Scollega(servizio));
    }

    /// <summary>Le altre strade, chiuse di serie: file esportati e link pubblici.</summary>
    Control Altri()
    {
        var freccia = new Icona { Nome = "chevron.down", Misura = 9, VerticalAlignment = VerticalAlignment.Center }.Colore(Icona.ColoreProperty, "Inchiostro3");
        if (!altriModi) freccia.RenderTransform = new RotateTransform(-90);
        var apri = Premi(Fila(6, Testo("Use a file or a link instead", 12.5, Peso.Semi, "Inchiostro2"), freccia),
                         () => { altriModi = !altriModi; Disegna(); }, altriModi ? "Hide files and links" : "Use a file or a link instead");
        ToolTip.SetTip(apri, null);
        apri.HorizontalAlignment = HorizontalAlignment.Left;
        if (!altriModi) return apri;
        var campo = new Campo("Or paste a public playlist link", link, t => { link = t; AggiornaContinua(); }, icona: "link", altezza: 40, invio: () => Leggi());
        var elenco = new StackPanel { Spacing = 8, Margin = new Thickness(4, 0) };
        foreach (var (nome, cosa) in Accettati)
        {
            var riga = new Grid { ColumnDefinitions = new ColumnDefinitions("104,*"), ColumnSpacing = 12 };
            riga.Children.Add(Testo(nome, 12.5, Peso.Semi));
            var spiega = Testo(cosa, 12.5, Peso.Medio, "Inchiostro2", righe: 3);
            Grid.SetColumn(spiega, 1);
            riga.Children.Add(spiega);
            elenco.Children.Add(riga);
        }
        return Pila(14, apri, Pila(14, Zona(), campo, elenco));
    }

    /// <summary>Dove si lasciano cadere i file. Con dei file dentro li elenca.</summary>
    Control Zona()
    {
        var pila = new StackPanel { Spacing = 10, HorizontalAlignment = HorizontalAlignment.Center };
        if (file.Count == 0)
        {
            // alta come la riga del simbolo sul Mac
            pila.Children.Add(new Icona { Nome = "square.and.arrow.down", Misura = 15, Height = 18, HorizontalAlignment = HorizontalAlignment.Center }.Colore(Icona.ColoreProperty, "Inchiostro2"));
            pila.Children.Add(Testo("Drag your exported files here", 13, Peso.Semi).Allinea(HorizontalAlignment.Center));
        }
        else
        {
            var elenco = new StackPanel { Spacing = 4, HorizontalAlignment = HorizontalAlignment.Center };
            foreach (var url in file)
            {
                var nome = NomeFile(url);
                var togli = new PulsanteIcona("xmark", $"Remove {nome}", () => { file.Remove(url); Disegna(); }, misura: 10, lato: 22);
                var t = Testo(nome, 13, Peso.Semi);
                t.MaxWidth = 460;
                t.VerticalAlignment = VerticalAlignment.Center;
                elenco.Children.Add(Fila(8, new Icona { Nome = "doc", Misura = 12, VerticalAlignment = VerticalAlignment.Center }.Colore(Icona.ColoreProperty, "Inchiostro2"), t, togli)
                    .Allinea(HorizontalAlignment.Center));
            }
            pila.Children.Add(elenco);
        }
        var scegli = Capsula(file.Count == 0 ? "Choose files" : "Add more files", () => Lavori.Avvia(Scegli), file.Count == 0 ? "Choose files" : "Add more files");
        scegli.HorizontalAlignment = HorizontalAlignment.Center;
        pila.Children.Add(scegli);
        var fondo = new Border { CornerRadius = new CornerRadius(Tema.Raggio), Padding = new Thickness(0, 22), Child = pila }.Fondo("Piano");
        var anello = new Border { CornerRadius = new CornerRadius(Tema.Raggio), BorderThickness = new Thickness(1.5), IsHitTestVisible = false, Opacity = sopraZona ? 1 : 0 }
            .Colore(Border.BorderBrushProperty, "AccentoTesto");
        var zona = new Panel { Children = { fondo, anello } };
        DragDrop.SetAllowDrop(zona, true);
        zona.AddHandler(DragDrop.DragEnterEvent, (_, e) => { e.DragEffects = DragDropEffects.Copy; anello.Opacity = 1; });
        zona.AddHandler(DragDrop.DragOverEvent, (_, e) => e.DragEffects = DragDropEffects.Copy);
        zona.AddHandler(DragDrop.DragLeaveEvent, (_, _) => anello.Opacity = 0);
        zona.AddHandler(DragDrop.DropEvent, (_, e) =>
        {
            anello.Opacity = 0;
            foreach (var arrivo in e.DataTransfer.TryGetFiles() ?? [])
                if (!file.Contains(arrivo.Path)) file.Add(arrivo.Path);
            Disegna();
        });
        return zona;
    }

    static string NomeFile(Uri url)
    {
        var percorso = url.IsFile ? url.LocalPath : url.OriginalString;
        var nome = Path.GetFileName(percorso.TrimEnd('/', '\\'));
        return nome.Length > 0 ? nome : percorso;
    }

    async Task Scegli()
    {
        if (TopLevel.GetTopLevel(this)?.StorageProvider is not { } archivio) return;
        var scelti = await archivio.OpenFilePickerAsync(new FilePickerOpenOptions
        {
            Title = "Choose your exported files", AllowMultiple = true,
            FileTypeFilter = [new FilePickerFileType("Exported files") { Patterns = ["*.zip", "*.json", "*.csv", "*.tsv", "*.xml", "*.txt", "*.m3u", "*.m3u8"] }],
        });
        if (scelti.Count == 0) return;
        await Sul(() =>
        {
            foreach (var f in scelti) if (!file.Contains(f.Path)) file.Add(f.Path);
            Disegna();
        });
    }

    bool PuoLeggere => file.Count > 0 || link.Trim().Length > 0 || collegati.Count > 0;

    void AggiornaContinua()
    {
        if (continua is not null) Spento(continua, !PuoLeggere);
    }

    // MARK: 2. Lettura e scelta

    Control Lettura()
    {
        var rotella = new Rotella("Inchiostro3") { VerticalAlignment = VerticalAlignment.Center };
        var voce = Testo(voceInCorso.Length == 0 ? "Reading" : voceInCorso, 13, Peso.Medio, "Inchiostro2");
        voce.VerticalAlignment = VerticalAlignment.Center;
        return Pila(18,
            Titolo("Reading", "Looking for your playlists, liked songs, albums and artists."),
            Piano(FilaLarga(10, rotella, voce.Allarga()), new Thickness(18)),
            Tasti(new Pillola("Cancel", () => { lavoro?.Cancel(); passo = Passo.Scelta; Disegna(); }, quieta: true)));
    }

    /// <summary>Tutto quello che è stato trovato, scelto di serie: si toglie quello che non si vuole.</summary>
    Control Elenco(AnteprimaImportazione letta)
    {
        var sceglibili = letta.Sceglibili;
        var bloccate = letta.Voci.Where(v => v.Bloccata is not null).ToList();
        contoScelte = Testo("", 12, Peso.Semi, "Inchiostro3").Cifre();
        contoScelte.VerticalAlignment = VerticalAlignment.Center;
        tutte = PulsanteParole("Select all", () => { scelte = sceglibili.Select(v => v.Id).ToHashSet(); AggiornaScelte(); });
        nessuna = PulsanteParole("Select none", () => { scelte = []; AggiornaScelte(); });
        tutte.VerticalAlignment = nessuna.VerticalAlignment = VerticalAlignment.Center;
        var testa = FilaLarga(12, contoScelte.Allarga(), tutte, nessuna);
        testa.Height = 40;
        testa.Margin = new Thickness(18, 0);
        var righe = new StackPanel { Margin = new Thickness(0, 6) };
        foreach (var voce in letta.Voci) righe.Children.Add(RigaScelta(voce));
        var scorre = new ScrollViewer { Content = righe, MaxHeight = 336, VerticalScrollBarVisibility = ScrollBarVisibility.Hidden };
        var piano = new Border { CornerRadius = new CornerRadius(Tema.Raggio), Child = Pila(0, testa, Filo(), scorre) }.Fondo("Piano");

        var pila = Pila(18, Titolo("Choose what to import", "Everything is selected. Uncheck what you'd rather leave behind."), piano);
        if (bloccate.Count > 0)
            pila.Children.Add(RigaAvviso(bloccate.Count == 1
                ? $"{bloccate[0].Nome} can't come from your account: Spotify only shares playlists you made. Add your Spotify data export to bring it."
                : $"{bloccate.Count} playlists can't come from your account: Spotify only shares playlists you made. Add your Spotify data export to bring them."));
        foreach (var a in letta.Avvisi ?? []) pila.Children.Add(RigaAvviso(a));
        if (avviso is not null) pila.Children.Add(RigaAvviso(avviso));
        tastiElenco = new Panel();
        pila.Children.Add(tastiElenco);
        AggiornaScelte();
        return pila;
    }

    /// <summary>Il conto, i tasti e le caselle dopo una scelta, senza ridisegnare l'elenco (resta dov'era scorso).</summary>
    void AggiornaScelte()
    {
        if (anteprima is null || contoScelte is null) return;
        var sceglibili = anteprima.Sceglibili;
        var quante = sceglibili.Count(v => scelte.Contains(v.Id));
        var tutteScelte = sceglibili.Count > 0 && quante == sceglibili.Count;
        contoScelte.Text = quante == sceglibili.Count ? (quante == 1 ? "1 selected" : $"All {quante} selected") : $"{quante} of {sceglibili.Count} selected";
        Spento(tutte!, tutteScelte, 0.4);
        Spento(nessuna!, quante == 0, 0.4);
        foreach (var voce in anteprima.Voci)
            if (caselle.TryGetValue(voce.Id, out var posto)) posto.Child = new CaselloScelta(scelte.Contains(voce.Id) && voce.Bloccata is null, voce.Bloccata is null);
        var importa = new Pillola(quante == 0 ? "Import" : quante == 1 ? "Import 1 list" : $"Import {quante} lists", () => Avvia());
        Spento(importa, quante == 0);
        tastiElenco!.Children.Clear();
        tastiElenco.Children.Add(Tasti(new Pillola("Back", () => { avviso = null; passo = Passo.Scelta; Disegna(); }, quieta: true), importa));
    }

    Control RigaScelta(AnteprimaImportazione.Voce voce)
    {
        var libera = voce.Bloccata is null;
        var casella = new Decorator { VerticalAlignment = VerticalAlignment.Center };
        caselle[voce.Id] = casella;
        var nome = Testo(voce.Nome, 13, Peso.Semi);
        nome.VerticalAlignment = VerticalAlignment.Center;
        var conto = Testo(Conteggio(voce), 12.5, Peso.Medio, "Inchiostro2").Cifre();
        conto.VerticalAlignment = VerticalAlignment.Center;
        var fila = FilaLarga(12, casella, Figura(voce), nome.Allarga(), conto);
        fila.Margin = new Thickness(18, 0);
        var riga = new Panel { Height = 52, Background = Brushes.Transparent, Opacity = libera ? 1 : 0.45, Children = { fila } };
        var b = Premi(riga, () =>
        {
            if (!libera) return;
            if (!scelte.Remove(voce.Id)) scelte.Add(voce.Id);
            AggiornaScelte();
        }, $"{voce.Nome}, {Conteggio(voce)}");
        ToolTip.SetTip(b, null);
        b.RenderTransform = null;
        b.HorizontalAlignment = HorizontalAlignment.Stretch;
        b.HorizontalContentAlignment = HorizontalAlignment.Stretch;
        return b;
    }

    /// <summary>La copertina, se c'è; se no un segno piatto per il tipo.</summary>
    Control Figura(AnteprimaImportazione.Voce voce)
    {
        if (voce.Copertina is { } copertina)
            return new Copertina(app.Rete, copertina.Ridotta(120), 7, pixel: 108) { Width = 36, Height = 36, VerticalAlignment = VerticalAlignment.Center };
        var segno = voce.Tipo switch
        {
            AnteprimaImportazione.Tipo.Preferiti => "heart",
            AnteprimaImportazione.Tipo.Album => "square.stack",
            AnteprimaImportazione.Tipo.Artisti => "music.mic",
            _ => "music.note.list",
        };
        var icona = new Icona { Nome = segno, Misura = 13, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center }
            .Colore(Icona.ColoreProperty, "Inchiostro2");
        return new Border { Width = 36, Height = 36, CornerRadius = new CornerRadius(7), Child = icona, VerticalAlignment = VerticalAlignment.Center }.Fondo("Fondo");
    }

    public static string Conteggio(AnteprimaImportazione.Voce voce)
    {
        // le playlist degli altri, lette dall'account, a volte non dicono quanti brani hanno
        if (voce.Quanti <= 0) return "";
        var numero = voce.Quanti.Migliaia();
        return voce.Tipo switch
        {
            AnteprimaImportazione.Tipo.Album => voce.Quanti == 1 ? "1 album" : $"{numero} albums",
            AnteprimaImportazione.Tipo.Artisti => voce.Quanti == 1 ? "1 artist" : $"{numero} artists",
            _ => voce.Quanti == 1 ? "1 song" : $"{numero} songs",
        };
    }

    // MARK: 3. Corsa

    Control Corsa()
    {
        barra = new BarraAvanzamento { Valore = avanzamento, Height = 4 };
        Avalonia.Automation.AutomationProperties.SetName(barra, "Progress");
        etichettaCorsa = Testo(voceInCorso.Length == 0 ? " " : voceInCorso, 13, Peso.Medio, "Inchiostro2");
        return Pila(18,
            Titolo("Importing", "You can keep listening. At the end you'll see how it went, list by list."),
            Piano(Pila(10, barra, etichettaCorsa), new Thickness(18)),
            Tasti(new Pillola("Cancel", () =>
            {
                lavoro?.Cancel();
                passo = anteprima is null ? Passo.Scelta : Passo.Anteprima;
                Disegna();
            }, quieta: true)));
    }

    // MARK: 4. Esito

    Control Resoconto(EsitoImportazione fatto)
    {
        // il titolo parla di brani: album salvati e artisti seguiti stanno solo nelle righe sotto
        var brani = fatto.Liste.Where(l => l.DiBrani).ToList();
        int trovati = brani.Sum(l => l.Trovati), mancanti = brani.Sum(l => l.Mancanti), incerti = fatto.Incerti.Count;
        var frase = trovati == 1 ? "One song found" : $"{trovati} songs found";
        if (incerti > 0) frase += $", {incerti} to review";
        if (mancanti > 0) frase += mancanti == 1 ? ", one not in the catalog" : $", {mancanti} not in the catalog";

        var tabella = new StackPanel();
        var testa = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 0, 0, 8) };
        foreach (var t in new[] { "Found", "Unsure", "Missing" })
        {
            var cella = Testo(t, 12, Peso.Semi, "Inchiostro3");
            cella.Width = 78;
            cella.TextAlignment = TextAlignment.Right;
            testa.Children.Add(cella);
        }
        tabella.Children.Add(testa);
        for (var posto = 0; posto < fatto.Liste.Count; posto++)
        {
            var lista = fatto.Liste[posto];
            if (posto > 0) tabella.Children.Add(Filo());
            var nome = Testo(lista.Nome, 13, Peso.Semi);
            nome.VerticalAlignment = VerticalAlignment.Center;
            var riga = FilaLarga(0, nome.Allarga(), Numero(lista.Trovati, forte: true), Numero(lista.Incerti), Numero(lista.Mancanti));
            riga.Height = 40;
            Avalonia.Automation.AutomationProperties.SetName(riga, $"{lista.Nome}: {lista.Trovati} found, {lista.Incerti} unsure, {lista.Mancanti} missing");
            tabella.Children.Add(riga);
        }
        var pila = Pila(18, Titolo("Done", frase + "."), Piano(tabella, new Thickness(18, 14, 18, 6)));
        foreach (var a in fatto.Avvisi) pila.Children.Add(RigaAvviso(a));
        if (rivedi && fatto.Incerti.Count > 0) pila.Children.Add(DaRivedere(fatto.Incerti));
        pila.Children.Add(Tasti(
            fatto.Incerti.Count > 0 && !rivedi ? new Pillola("Review unsure songs", () => { rivedi = true; Disegna(); }, quieta: true) : null,
            new Pillola("Close", () => app.Foglio = null)));
        return pila;
    }

    static TextBlock Numero(int valore, bool forte = false)
    {
        var t = Testo(valore.ToString(System.Globalization.CultureInfo.InvariantCulture), 13, forte ? Peso.Semi : Peso.Medio,
                      valore == 0 ? "Inchiostro3" : forte ? "Inchiostro" : "Inchiostro2").Cifre();
        t.Width = 78;
        t.TextAlignment = TextAlignment.Right;
        t.VerticalAlignment = VerticalAlignment.Center;
        return t;
    }

    /// <summary>I brani trovati senza certezza: per ognuno si sceglie quello giusto, o si salta.</summary>
    Control DaRivedere(IReadOnlyList<EsitoImportazione.Incerto> incerti)
    {
        var pila = new StackPanel { Spacing = 16, Margin = new Thickness(18) };
        foreach (var incerto in incerti)
        {
            var cercato = Testo(incerto.Cercato, 13, Peso.Semi);
            var lista = Testo(incerto.Lista, 12, Peso.Medio, "Inchiostro3");
            lista.VerticalAlignment = VerticalAlignment.Bottom;
            var salta = PulsanteParole("Skip", () => Risolvi(incerto, null));
            Avalonia.Automation.AutomationProperties.SetName(salta, $"Skip {incerto.Cercato}");
            var voce = Pila(6, FilaLarga(8, Fila(8, cercato, lista).Allarga(), salta));
            foreach (var brano in incerto.Candidati)
            {
                var questo = Capsula("This one", () => Risolvi(incerto, brano), $"This one: {brano.Title}, {brano.ArtistLine}", altezza: 28, misura: 12, margine: 12);
                voce.Children.Add(FilaLarga(10, RigaBranoBreve(app.Rete, brano, 34, 7).Allarga(), questo));
            }
            pila.Children.Add(voce);
        }
        // alta 250 come sul Mac, anche con un brano solo
        var scorre = new ScrollViewer { Content = pila, Height = 250, VerticalScrollBarVisibility = ScrollBarVisibility.Hidden };
        return new Border { CornerRadius = new CornerRadius(Tema.Raggio), Child = scorre }.Fondo("Piano");
    }

    // MARK: Azioni

    /// <summary>Legge le sorgenti e mostra l'elenco, tutto scelto. <c>poi</c> (solo per le prove) parte subito dopo con le righe.</summary>
    void Leggi(Action<IReadOnlyList<AnteprimaImportazione.Voce>>? poi = null)
    {
        if (!PuoLeggere) return;
        avviso = null;
        voceInCorso = "";
        var scelti = file.ToList();
        var indirizzo = link.Trim();
        passo = Passo.Lettura;
        Disegna();
        lavoro?.Cancel();
        var mio = lavoro = new CancellationTokenSource();
        Lavori.Avvia(async () =>
        {
            try
            {
                var letta = await Servizio.AnteprimaImportazione(scelti, indirizzo.Length == 0 ? null : indirizzo, mio.Token);
                if (mio.IsCancellationRequested) return;
                await Sul(() =>
                {
                    anteprima = letta;
                    scelte = letta.Sceglibili.Select(v => v.Id).ToHashSet();
                    passo = Passo.Anteprima;
                    Disegna();
                    poi?.Invoke(letta.Sceglibili);
                });
            }
            catch (OperationCanceledException) when (mio.IsCancellationRequested) { }
            catch (Exception e)
            {
                if (mio.IsCancellationRequested) return;
                await Sul(() => { avviso = Spiega(e); passo = Passo.Scelta; Disegna(); });
            }
        });
    }

    /// <summary>Parte l'importazione delle righe scelte. <c>fermaA</c> serve solo a provare il foglio a metà strada.</summary>
    void Avvia(double? fermaA = null)
    {
        if (scelte.Count == 0) return;
        avviso = null;
        avanzamento = 0;
        voceInCorso = "";
        var scelti = scelte.ToHashSet();
        passo = Passo.Corsa;
        Disegna();
        lavoro?.Cancel();
        var mio = lavoro = new CancellationTokenSource();
        void Avanza(double quota, string voce)
        {
            if (fermaA is { } limite && quota > limite) return;
            void Di()
            {
                if (mio.IsCancellationRequested) return;
                avanzamento = quota;
                voceInCorso = voce;
                if (barra is not null) barra.Valore = quota;
                if (etichettaCorsa is not null) etichettaCorsa.Text = voce.Length == 0 ? " " : voce;
            }
            if (Dispatcher.UIThread.CheckAccess()) Di(); else Dispatcher.UIThread.Post(Di);
        }
        Lavori.Avvia(async () =>
        {
            try
            {
                var fatto = await Servizio.Importa(scelti, Avanza, mio.Token);
                if (mio.IsCancellationRequested || fermaA is not null) return;
                await Sul(() => { esito = fatto; passo = Passo.Esito; Disegna(); });
            }
            catch (OperationCanceledException) when (mio.IsCancellationRequested) { }
            catch (Exception e)
            {
                if (mio.IsCancellationRequested) return;
                await Sul(() => { avviso = Spiega(e); passo = anteprima is null ? Passo.Scelta : Passo.Anteprima; Disegna(); });
            }
        });
    }

    void Risolvi(EsitoImportazione.Incerto incerto, Track? brano)
    {
        Lavori.Avvia(async () =>
        {
            await Servizio.Risolvi(incerto.Id, brano);
            await Sul(() =>
            {
                if (esito is null) return;
                // chi sceglie il brano giusto lo porta fra i trovati
                var liste = esito.Liste.ToList();
                var posto = liste.FindIndex(l => l.Nome == incerto.Lista);
                if (posto >= 0)
                {
                    var l = liste[posto];
                    liste[posto] = l with
                    {
                        Incerti = Math.Max(0, l.Incerti - 1),
                        Trovati = brano is not null ? l.Trovati + 1 : l.Trovati,
                        Mancanti = brano is null ? l.Mancanti + 1 : l.Mancanti,
                    };
                }
                esito = esito with { Liste = liste, Incerti = esito.Incerti.Where(i => i.Id != incerto.Id).ToList() };
                Disegna();
            });
        });
    }

    /// <summary>
    /// Un errore in parole semplici. Una fermata che non viene da qui è un tempo scaduto della rete (su .NET anche lui
    /// arriva come fermata).
    /// </summary>
    static string Spiega(Exception e) => e switch
    {
        Avviso a => a.Testo,
        OperationCanceledException or TimeoutException or HttpRequestException => "The connection timed out. Check it and try again.",
        _ => e.Message,
    };

    /// <summary>Il resto sul filo dell'interfaccia.</summary>
    static Task Sul(Action fai)
    {
        if (Dispatcher.UIThread.CheckAccess()) { fai(); return Task.CompletedTask; }
        return Dispatcher.UIThread.InvokeAsync(fai).GetTask();
    }
}

/// <summary>La barra dell'avanzamento: un filo sottile e, sopra, la parte fatta nell'accento.</summary>
public sealed class BarraAvanzamento : Control
{
    double valore;

    public double Valore
    {
        get => valore;
        set { valore = Math.Clamp(value, 0, 1); InvalidateVisual(); }
    }

    public override void Render(DrawingContext context)
    {
        var alto = Bounds.Height;
        var raggio = alto / 2;
        context.DrawRectangle(this.Pennello("Filo"), null, new RoundedRect(new Rect(0, 0, Bounds.Width, alto), raggio));
        context.DrawRectangle(this.Pennello("AccentoTesto"), null, new RoundedRect(new Rect(0, 0, Math.Max(4, Bounds.Width * valore), alto), raggio));
    }
}
