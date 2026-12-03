// Traduzione di apps/mac/Sources/App/Design/SchedaVivo.swift, la parte di cosa sta ascoltando una persona: la scheda
// sul profilo e il tasto per ascoltare insieme. Tutto piatto e quieto, dentro la scheda: l'inchiostro segue il tema della
// scheda (TintaProfilo, attraverso il ThemeVariantScope di SchedaProfilo), mai l'accento dell'app.
// Non portati per ora: il tasto per reagire al brano (PulsanteReazione, le reazioni su Windows non ci sono ancora) e la
// nota sopra la foto (NotaSullaFoto, NotaRapida).
using Avalonia;
using Avalonia.Animation;
using Avalonia.Animation.Easings;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using App.Stato;
using App.Viste;
using PlayerModels;
using static App.Design.PezziSociali;
using static App.Design.Ui;

namespace App.Design;

/// <summary>
/// La scheda dell'ascolto sul profilo: copertina grande, titolo, artista, la barra che avanza da sola e, per un amico, un
/// tasto solo: «Listen with me», oppure «Join their jam» se ospita una stanza. Sul proprio profilo segue il lettore di
/// questo computer (solo se condivido quello che ascolto) e non ha tasti. Niente richieste: la barra si calcola da quello
/// che l'amico ha detto e dall'ora. Quando non c'è niente da mostrare resta nascosta, senza lasciare spazio.
/// </summary>
public sealed class SchedaAscolto : UserControl
{
    readonly AppModel app;
    readonly bool anteprima;
    Profilo profilo;

    /// <param name="anteprima">Vero dove la scheda è solo un'anteprima (il foglio per modificare il profilo): niente scheda dell'ascolto.</param>
    public SchedaAscolto(AppModel app, Profilo profilo, TintaProfilo tinta, bool anteprima = false)
    {
        this.app = app;
        this.profilo = profilo;
        this.anteprima = anteprima;
        // il colore delle barrette di «sta ascoltando»: quello del nome sulla scheda
        Resources["NomeScheda"] = new SolidColorBrush(tinta.Nome);
        Disegna();
        // sul mio profilo la scheda segue il lettore: brano nuovo, pausa, play
        if (profilo.Amicizia == StatoAmicizia.Io && !anteprima)
            this.Osserva(app.Lettore, Disegna, nameof(Lettore.Corrente), nameof(Lettore.Suonando));
    }

    /// <summary>Il profilo è cambiato (il controllo periodico degli amici): la scheda si rifà, tenendo quello che può.</summary>
    public void Aggiorna(Profilo nuovo)
    {
        profilo = nuovo;
        Disegna();
    }

    void Disegna()
    {
        Control? contenuto = null;
        if (!anteprima)
        {
            if (profilo.Amicizia == StatoAmicizia.Io)
            {
                if (profilo.Vivo.Condivide && app.Lettore.Corrente is { } brano) contenuto = Carta(true, brano, app.Lettore.Suonando);
            }
            else if (profilo.Amicizia == StatoAmicizia.Amico)
            {
                if (profilo.Vivo.Ascolto is { } ascolto) contenuto = Carta(false, ascolto.Brano, ascolto.Suona);
                // ospita una stanza ma non ascolta niente: la scheda è solo l'invito
                else if (profilo.Vivo.Stanza is not null)
                {
                    if (Content is TastoAscolto tasto) { tasto.Aggiorna(profilo, null, false); contenuto = tasto; }
                    else contenuto = new TastoAscolto(app, profilo, null, false);
                }
            }
        }
        Content = contenuto;
        IsVisible = contenuto is not null;
    }

    /// <summary>La stessa carta se il brano è lo stesso (la copertina non si ricarica), se no una nuova.</summary>
    CartaAscolto Carta(bool io, Track brano, bool suona)
    {
        if (Content is CartaAscolto carta && carta.Io == io && carta.Brano.Key == brano.Key)
        {
            carta.Aggiorna(profilo, suona);
            return carta;
        }
        return new CartaAscolto(app, profilo, io, brano, suona);
    }
}

/// <summary>La scheda vera: etichetta, copertina, titolo, riga del testo, barra, tasto.</summary>
sealed class CartaAscolto : UserControl
{
    readonly AppModel app;
    Profilo profilo;
    bool suona;
    /// <summary>Gli effetti dei profili fermi (movimento ridotto o scelta di chi guarda): niente barrette, niente scatti.</summary>
    static bool Spenti => !Movimenti.Accesi || Movimento.Fermo;

    readonly StackPanel filaEtichetta;
    readonly TextBlock etichetta;
    readonly TextBlock riga;
    readonly BarraAvanzamento barra;
    readonly TextBlock trascorso;
    readonly TextBlock durataTesto;
    readonly Control progresso;
    readonly TastoAscolto? tasto;
    DispatcherTimer? orologio;
    IReadOnlyList<RigaATempo> righe = [];
    /// <summary>Cresce a ogni lettura del testo: una risposta vecchia non vale più.</summary>
    int lettura;
    bool attaccata;

    /// <summary>Vero sul proprio profilo: la posizione è quella del lettore, non quella detta al server.</summary>
    public bool Io { get; }
    public Track Brano { get; }

    AscoltoVivo? Ascolto => profilo.Vivo.Ascolto;

    public CartaAscolto(AppModel app, Profilo profilo, bool io, Track brano, bool suona)
    {
        this.app = app;
        this.profilo = profilo;
        this.suona = suona;
        Io = io;
        Brano = brano;

        etichetta = Testo("", 12, Peso.Semi, "Inchiostro2");
        etichetta.VerticalAlignment = VerticalAlignment.Center;
        filaEtichetta = Fila(7, Barrette(), etichetta);

        // angoli concentrici: la scheda ha raggio 18 e la copertina sta a 10 dal bordo, quindi 8
        var copertina = new Copertina(app.Rete, brano.Artwork?.Ridotta(260), 8, pixel: 252) { Width = 84, Height = 84, VerticalAlignment = VerticalAlignment.Top };
        var titolo = Testo(brano.Title, 14, Peso.Grassetto, stretto: -0.01, righe: 2);
        titolo.TextTrimming = TextTrimming.CharacterEllipsis;
        var artista = Testo(brano.ArtistLine, 12.5, Peso.Medio, "Inchiostro2");
        riga = Testo("", 12, Peso.Semi);
        riga.IsVisible = false;
        var colonna = new Grid { RowDefinitions = new RowDefinitions("Auto,Auto,*,Auto"), RowSpacing = 3, Height = 84 };
        Grid.SetRow(titolo, 0); Grid.SetRow(artista, 1); Grid.SetRow(riga, 3);
        colonna.Children.Add(titolo);
        colonna.Children.Add(artista);
        colonna.Children.Add(riga);
        var centro = FilaLarga(12, copertina, colonna.Allarga());

        barra = new BarraAvanzamento();
        trascorso = Testo("", 11, Peso.Medio, "Inchiostro2").Cifre();
        durataTesto = Testo("", 11, Peso.Medio, "Inchiostro2").Cifre();
        durataTesto.HorizontalAlignment = HorizontalAlignment.Right;
        var tempi = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto"), Children = { trascorso, durataTesto } };
        Grid.SetColumn(durataTesto, 1);
        progresso = Pila(5, barra, tempi);
        AutomationProperties.SetName(progresso, "Progress");

        var scheda = new Border
        {
            Padding = new Thickness(10), CornerRadius = new CornerRadius(18), Child = Pila(10, filaEtichetta, centro, progresso),
        }.Fondo("Velo8");
        if (io) Content = scheda;
        else
        {
            tasto = new TastoAscolto(app, profilo, Ascolto, suona);
            Content = Pila(8, scheda, tasto);
        }

        Avanza(anima: false);
        AttachedToVisualTree += (_, _) => { attaccata = true; Orologio(); LeggiTesto(); };
        DetachedFromVisualTree += (_, _) => { attaccata = false; orologio?.Stop(); orologio = null; lettura++; };
    }

    /// <summary>Lo stesso brano con un ascolto nuovo (o il lettore che passa da pausa a suona): si rifà solo quello che cambia.</summary>
    public void Aggiorna(Profilo nuovo, bool suonaOra)
    {
        profilo = nuovo;
        var cambiato = suonaOra != suona;
        suona = suonaOra;
        if (cambiato)
        {
            filaEtichetta.Children[0] = Barrette();
            righe = [];
            LeggiTesto();
        }
        tasto?.Aggiorna(profilo, Ascolto, suona);
        Avanza(anima: false);
        Orologio();
    }

    Control Barrette() => new Barre(suona && !Spenti, "NomeScheda") { VerticalAlignment = VerticalAlignment.Center };

    /// <summary>Il tempo scorre a scatti di un secondo, solo se suona e la scheda si vede; in pausa la scheda sta ferma.</summary>
    void Orologio()
    {
        var serve = attaccata && suona && !Spenti && (Io || Ascolto?.Finito() != true);
        if (!serve)
        {
            orologio?.Stop();
            orologio = null;
            return;
        }
        if (orologio is not null) return;
        orologio = new DispatcherTimer(TimeSpan.FromSeconds(1), DispatcherPriority.Background, (_, _) => Avanza(anima: true));
        orologio.Start();
    }

    /// <summary>Etichetta, riga del testo, barra e tempi per questo istante.</summary>
    void Avanza(bool anima)
    {
        var adesso = DateTimeOffset.Now;
        var lettore = app.Lettore;
        var durata = Io ? lettore.Durata : Ascolto?.Durata ?? Brano.Duration ?? 0;
        var posizione = Io ? lettore.PosizioneOra() : Ascolto?.PosizioneOra(adesso) ?? 0;
        var frazione = durata > 0 ? Math.Min(1, Math.Max(0, posizione / durata)) : 0;
        etichetta.Text = Io ? (suona ? "Listening now" : "Paused") : Ascolto?.Etichetta(adesso) ?? "Listening now";
        var testo = RigaDelTesto(Io ? lettore.PosizioneTesto() : posizione);
        riga.Text = testo ?? "";
        riga.IsVisible = testo is not null;
        barra.Imposta(frazione, anima && suona && !Spenti);
        trascorso.Text = posizione.ComeTempo();
        durataTesto.Text = durata > 0 ? durata.ComeTempo() : "";
        AutomationProperties.SetHelpText(progresso, durata > 0 ? $"{posizione.ComeTempo()} of {durata.ComeTempo()}" : posizione.ComeTempo());
        // un amico arrivato in fondo al brano: non c'è più niente da muovere fino al prossimo controllo
        if (!Io && Ascolto?.Finito(adesso) == true) Orologio();
    }

    /// <summary>
    /// La riga del testo che si canta adesso, se si ha il testo a tempo. Sul proprio profilo è quello del lettore; per un
    /// amico si legge il testo del brano (con la cache del testo, una volta sola) senza chiedere niente al server dell'app.
    /// </summary>
    string? RigaDelTesto(double tempo)
    {
        if (!suona) return null;
        var elenco = Io ? app.Lettore.Righe : righe;
        if (elenco.Count == 0) return null;
        var posto = RigheTesto.Indice(elenco, tempo);
        if (posto < 0 || posto >= elenco.Count) return null;
        var questa = elenco[posto];
        // una riga finita da un pezzo non resta lì
        if (tempo > Math.Max(questa.Fine, questa.Inizio) + 4) return null;
        var parole = string.Join(" ", questa.Parole.Select(p => p.Testo)).Trim();
        return parole.Length == 0 ? null : parole;
    }

    void LeggiTesto()
    {
        var mia = ++lettura;
        if (Io || !suona || !attaccata || app.Nucleo is not { } nucleo) return;
        var brano = Brano;
        Lavori.Avvia(async () =>
        {
            var esito = await nucleo.Righe(brano, brano.Duration);
            await Dispatcher.UIThread.InvokeAsync(() =>
            {
                if (mia != lettura) return;
                righe = esito.Righe;
                Avanza(anima: false);
            });
        });
    }
}

/// <summary>
/// La barra dell'ascolto: una capsula alta 4, l'inchiostro al 14% per la pista e pieno per la parte ascoltata (mai più
/// corta di un tondo). Mentre suona la parte piena scivola in un secondo, lineare, fino al punto nuovo.
/// </summary>
sealed class BarraAvanzamento : Panel
{
    public static readonly StyledProperty<double> FrazioneProperty = AvaloniaProperty.Register<BarraAvanzamento, double>(nameof(Frazione));

    static BarraAvanzamento() => AffectsArrange<BarraAvanzamento>(FrazioneProperty);

    public double Frazione { get => GetValue(FrazioneProperty); set => SetValue(FrazioneProperty, value); }

    readonly Border pieno;

    public BarraAvanzamento()
    {
        Height = 4;
        var pista = new Border { CornerRadius = new CornerRadius(2), Opacity = 0.14 }.Fondo("Inchiostro");
        pieno = new Border { CornerRadius = new CornerRadius(2), HorizontalAlignment = HorizontalAlignment.Left }.Fondo("Inchiostro");
        Children.Add(pista);
        Children.Add(pieno);
    }

    /// <summary>Il punto nuovo; con <paramref name="anima"/> ci arriva in un secondo, se no subito.</summary>
    public void Imposta(double frazione, bool anima)
    {
        if (anima)
            Transitions ??= [new DoubleTransition { Property = FrazioneProperty, Duration = TimeSpan.FromSeconds(1), Easing = new LinearEasing() }];
        else
            Transitions = null;
        Frazione = frazione;
    }

    protected override Size ArrangeOverride(Size finale)
    {
        Children[0].Arrange(new Rect(finale));
        var largo = Math.Min(finale.Width, Math.Max(4, finale.Width * Math.Clamp(Frazione, 0, 1)));
        pieno.Arrange(new Rect(0, 0, largo, finale.Height));
        return finale;
    }
}

/// <summary>
/// Il tasto sotto la scheda: «Listen with me» se suona, «Join their jam» se ospita una stanza. Dopo, dice com'è andata:
/// «Invited» finché l'altra persona non entra, mai che c'è già.
/// </summary>
public sealed class TastoAscolto : UserControl
{
    enum Tipo { Ascolta, Entra, Dentro, Invitato, Insieme }
    readonly record struct Voce(Tipo Tipo, string? Codice = null);

    readonly AppModel app;
    Profilo profilo;
    AscoltoVivo? ascolto;
    bool suona;
    bool attesa;
    string? avviso;

    public TastoAscolto(AppModel app, Profilo profilo, AscoltoVivo? ascolto, bool suona)
    {
        this.app = app;
        this.profilo = profilo;
        this.ascolto = ascolto;
        this.suona = suona;
        // la voce segue la jam: entrato, invitato, insieme
        if (app.Servizi.Jam is System.ComponentModel.INotifyPropertyChanged jam) this.Osserva(jam, Disegna, nameof(IServizioJam.Stato));
        Disegna();
    }

    public void Aggiorna(Profilo nuovo, AscoltoVivo? nuovoAscolto, bool suonaOra)
    {
        profilo = nuovo;
        ascolto = nuovoAscolto;
        suona = suonaOra;
        Disegna();
    }

    Voce? Scelta()
    {
        var jam = app.Servizi.Jam.Stato;
        if (profilo.Vivo.Stanza is { } stanza) return jam?.Codice == stanza ? new Voce(Tipo.Dentro) : new Voce(Tipo.Entra, stanza);
        if (ascolto is null || !suona) return null;
        if (jam?.Persone.Any(p => p.Id == profilo.Id) == true) return new Voce(Tipo.Insieme);
        if (jam?.Invitati.Contains(profilo.Id) == true) return new Voce(Tipo.Invitato);
        return new Voce(Tipo.Ascolta);
    }

    static bool Attivo(Voce voce) => voce.Tipo is Tipo.Ascolta or Tipo.Entra;

    string Titolo(Voce voce)
    {
        if (attesa) return "One moment";
        return voce.Tipo switch
        {
            Tipo.Ascolta => "Listen with me",
            Tipo.Entra => "Join their jam",
            Tipo.Dentro => "You're in their jam",
            Tipo.Invitato => "Invited",
            _ => "Listening together",
        };
    }

    static string? Simbolo(Voce voce) => voce.Tipo switch
    {
        Tipo.Ascolta => "headphones",
        Tipo.Entra => "person.2",
        Tipo.Dentro or Tipo.Insieme => "checkmark",
        _ => null,
    };

    void Disegna()
    {
        if (Scelta() is not { } voce)
        {
            Content = null;
            IsVisible = false;
            return;
        }
        IsVisible = true;
        var attivo = Attivo(voce);
        var colore = attivo ? "Fondo" : "Inchiostro2";
        var titolo = Titolo(voce);
        var fila = Fila(7);
        fila.HorizontalAlignment = HorizontalAlignment.Center;
        fila.VerticalAlignment = VerticalAlignment.Center;
        if (Simbolo(voce) is { } nome)
            fila.Children.Add(new Icona { Nome = nome, Misura = 12, Peso = PesoIcona.Semi, VerticalAlignment = VerticalAlignment.Center }.Colore(Icona.ColoreProperty, colore));
        var testo = Testo(titolo, 13, Peso.Grassetto, colore);
        testo.VerticalAlignment = VerticalAlignment.Center;
        fila.Children.Add(testo);
        var fondo = new Border { Height = 36, CornerRadius = new CornerRadius(18), Child = fila, Opacity = attesa ? 0.7 : 1 }
            .Fondo(attivo ? "Inchiostro" : "Velo8");
        var b = Premi(fondo, () => Azione(voce), titolo);
        ToolTip.SetTip(b, null);
        b.HorizontalAlignment = HorizontalAlignment.Stretch;
        b.IsEnabled = attivo && !attesa;
        Content = avviso is null ? b : Pila(6, b, RigaAvviso(avviso, centrato: true));
    }

    void Azione(Voce voce)
    {
        if (attesa) return;
        attesa = true;
        avviso = null;
        Disegna();
        var persona = new Persona
        {
            Id = profilo.Id, Handle = profilo.Handle, Nome = profilo.Nome, Foto = profilo.Foto,
            Colore = profilo.Accento ?? profilo.Tinta(), Amicizia = profilo.Amicizia,
        };
        var questo = ascolto;
        Lavori.Avvia(async () =>
        {
            string? errore = null;
            try
            {
                switch (voce.Tipo)
                {
                    case Tipo.Entra when voce.Codice is { } codice: await app.Servizi.Jam.Entra(codice); break;
                    case Tipo.Ascolta when questo is not null: await app.Servizi.Jam.Ascolta(persona, questo.Brano, questo.PosizioneOra()); break;
                }
            }
            catch (Exception e) { errore = e.Message; }
            await Dispatcher.UIThread.InvokeAsync(() =>
            {
                // la jam si apre accanto: lì si vede chi c'è e a chi è partito l'invito
                if (errore is null) app.Pannello = Pannello.Jam;
                avviso = errore;
                attesa = false;
                Disegna();
            });
        });
    }
}
