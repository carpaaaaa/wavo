// Traduzione di apps/mac/Sources/App/Viste/VistaProfilo.swift (la parte di dati, Badge e Profilo, sta in Stato/Profilo.cs).
using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Input.Platform;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Styling;
using Avalonia.Threading;
using App.Design;
using App.Stato;
using PlayerModels;
using static App.Design.Pezzi;
using static App.Design.PezziSociali;
using static App.Design.Ui;

namespace App.Viste;

/// <summary>Il mio profilo: la scheda, la stagione in corso, la vetrina e le playlist pubbliche.</summary>
public sealed class VistaProfilo : UserControl
{
    readonly AppModel app;
    bool copiato;

    public VistaProfilo(AppModel app)
    {
        this.app = app;
        Disegna();
        this.Osserva(app, Disegna, nameof(AppModel.Profilo));
        // il profilo arriva dal servizio; chi lo modifica lo rimette qui
        Lavori.Avvia(async () =>
        {
            var profilo = await app.Servizi.Sociale.Profilo(null);
            await Dispatcher.UIThread.InvokeAsync(() => app.Profilo = profilo);
        });
    }

    void Disegna()
    {
        if (app.Profilo is not { } profilo) { Content = null; return; }
        Content = new PaginaProfilo(app, profilo, () =>
        {
            var condividi = PillolaScheda(copiato ? "Copied" : "Share", () => Condividi(profilo));
            Avalonia.Automation.AutomationProperties.SetName(condividi, $"Copy @{profilo.Handle}");
            return Fila(8, PillolaScheda("Edit profile", () => app.Foglio = Foglio.ModificaProfilo, piena: true), condividi);
        });
    }

    void Condividi(Profilo profilo)
    {
        _ = TopLevel.GetTopLevel(this)?.Clipboard?.SetTextAsync("@" + profilo.Handle);
        copiato = true;
        Disegna();
        DispatcherTimer.RunOnce(() => { copiato = false; Disegna(); }, TimeSpan.FromSeconds(1.6));
    }
}

/// <summary>
/// La pagina di un profilo, uguale per me e per gli altri: cambiano solo i pulsanti in fondo alla scheda. La
/// personalizzazione sta tutta nella scheda; la pagina resta quella dell'app. Premendo un badge si apre la finestra dei
/// badge: la apre la pagina, fuori dalla scheda, così prende il tema dell'app e non quello della scheda.
/// </summary>
public sealed class PaginaProfilo : PaginaCheScorre
{
    readonly Profilo profilo;
    readonly Func<Control> azioni;

    public PaginaProfilo(AppModel app, Profilo profilo, Func<Control> azioni) : base(app)
    {
        this.profilo = profilo;
        this.azioni = azioni;
    }

    protected override Thickness Margini => new(Tema.Margine, 14, Tema.Margine, Tema.SottoLettore);

    protected override bool CambiaColonne(double prima, double adesso) => false;

    protected override Control Costruisci()
    {
        var scheda = new SchedaProfilo(App, profilo, 330, ApriBadge, azioni);
        // il cartellino dei badge può sporgere: la scheda sta sopra alla colonna accanto
        scheda.ZIndex = 1;
        scheda.VerticalAlignment = VerticalAlignment.Top;
        var colonna = Pila(24, Stagione());
        if (profilo.Vetrina.Count > 0) colonna.Children.Add(Vetrina());
        if (profilo.Playlist.Count > 0) colonna.Children.Add(ListePubbliche());
        if (profilo.InComune.Count > 0) colonna.Children.Add(InComune());
        return FilaLarga(24, scheda, colonna.Allarga());
    }

    void ApriBadge(Badge badge) =>
        App.Foglio = new Foglio("badge", $"{(profilo.Amicizia == StatoAmicizia.Io ? "" : profilo.Handle)}:{badge.Chiave}");

    Control Stagione()
    {
        var fila = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        if (profilo.PostoStagione is int posto)
        {
            fila.Children.Add(Numero(posto.Ordinale(), "this month"));
            fila.Children.Add(Filo(1, 34));
        }
        fila.Children.Add(Numero($"{profilo.OreStagione} h", "listened"));
        // i giorni di fila degli altri il server non li dice: meglio niente che uno zero inventato
        if (profilo.GiorniNoti)
        {
            fila.Children.Add(Filo(1, 34));
            fila.Children.Add(Numero($"{profilo.GiorniDiFila}", profilo.GiorniDiFila == 1 ? "day in a row" : "days in a row"));
        }
        var classifica = new Pillola("Leaderboard", () => App.Vai(Pagina.Classifica), quieta: true) { Margin = new Thickness(0, 0, 16, 0), VerticalAlignment = VerticalAlignment.Center };
        return new Border
        {
            Padding = new Thickness(0, 14), CornerRadius = new CornerRadius(Tema.Raggio), Child = FilaLarga(12, fila.Allarga(), classifica),
        }.Fondo("Piano");
    }

    static Control Numero(string valore, string sotto)
    {
        var a = Testo(valore, 21, Peso.Extra, stretto: -0.02).Cifre();
        var b = Testo(sotto, 12, Peso.Medio, "Inchiostro2");
        a.HorizontalAlignment = b.HorizontalAlignment = HorizontalAlignment.Center;
        return Pila(1, a, b).Misura(larghezza: 150).Allinea(v: VerticalAlignment.Center);
    }

    Control Vetrina()
    {
        // fino a quattro dischi stanno larghi; cinque o sei si stringono sulla stessa riga
        var griglia = new GrigliaSchede { Colonne = Math.Max(4, Math.Min(6, profilo.Vetrina.Count)), Spazio = 14, SpazioRighe = 14 };
        foreach (var album in profilo.Vetrina.Take(6))
        {
            var a = album;
            var scheda = Pila(8, new Quadrato(new Copertina(App.Rete, a.Artwork?.Ridotta(400), pixel: 400)), DueRighe(a.Title, a.ArtistLine));
            var b = Premi(scheda, () => App.Vai(Pagina.Album(a.Id)), $"{a.Title}, {a.ArtistLine}");
            ToolTip.SetTip(b, null);
            griglia.Children.Add(b);
        }
        return Pila(12, TitoloSezione("Showcase"), griglia);
    }

    Control ListePubbliche()
    {
        var griglia = new GrigliaSchede { Colonne = 3, Spazio = 8, SpazioRighe = 8 };
        foreach (var lista in profilo.Playlist)
        {
            var l = lista;
            griglia.Children.Add(TesseraLista(App.Rete, l.Nome, l.Copertina, () => App.Vai(Pagina.Playlist(l.Id))));
        }
        return Pila(12, TitoloSezione("Playlists"), griglia);
    }

    Control InComune()
    {
        var flusso = new WrapPanel { ItemSpacing = 8, LineSpacing = 8 };
        foreach (var persona in profilo.InComune)
        {
            var p = persona;
            var nome = Testo(p.Nome, 13, Peso.Semi);
            nome.VerticalAlignment = VerticalAlignment.Center;
            var pillola = new Border
            {
                Height = 34, CornerRadius = new CornerRadius(17), Padding = new Thickness(3, 0, 12, 0),
                Child = Fila(8, new Avatar(App.Rete, p.Foto, p.Nome, 28, p.Colore), nome),
            }.Fondo("Piano");
            var b = Premi(pillola, () => App.Vai(Pagina.Persona(p.Handle)), $"{p.Nome}, @{p.Handle}");
            ToolTip.SetTip(b, null);
            flusso.Children.Add(b);
        }
        return Pila(12, TitoloSezione("Mutual friends"), flusso);
    }
}

/// <summary>
/// La scheda del profilo, come su Discord: tutto quello che si personalizza sta qui dentro. Il testo sta al centro;
/// sotto corrono le due tinte scelte da chi è il profilo, con un filo di grana. Col bianco o il nero la scheda può
/// avere il tema opposto a quello dell'app: i suoi testi lo seguono (<see cref="ThemeVariantScope"/>).
/// </summary>
public sealed class SchedaProfilo : UserControl
{
    readonly AppModel app;
    Profilo profilo;
    readonly double larghezza;
    readonly Action<Badge>? apriBadge;
    readonly Func<Control>? azioni;
    readonly bool seguiNeutri;
    readonly bool anteprima;
    bool nomeCopiato;
    SchedaAscolto? ascolto;
    const double Raggio = 22;

    /// <param name="apriBadge">Cosa fare premendo un badge; null nell'anteprima del foglio, dove i badge non aprono niente.</param>
    /// <param name="anteprima">Vero nel foglio per modificare il profilo: la scheda è solo un'anteprima, senza la scheda dell'ascolto.</param>
    public SchedaProfilo(AppModel app, Profilo profilo, double larghezza = 330, Action<Badge>? apriBadge = null, Func<Control>? azioni = null,
                         bool seguiNeutri = true, bool anteprima = false)
    {
        this.app = app;
        this.profilo = profilo;
        this.larghezza = larghezza;
        this.apriBadge = apriBadge;
        this.azioni = azioni;
        this.seguiNeutri = seguiNeutri;
        this.anteprima = anteprima;
        Width = larghezza;
        ActualThemeVariantChanged += (_, _) => Disegna();
        AttachedToVisualTree += (_, _) => Disegna();
        this.Osserva(app.Lettore, Disegna, nameof(Lettore.Corrente), nameof(Lettore.Suonando));
        // il controllo periodico già in corso porta l'ascolto aggiornato degli amici: la scheda aperta lo segue
        this.Osserva(app, SeguiAmici, nameof(AppModel.Amici));
    }

    /// <summary>Solo la scheda dell'ascolto si rifà: il resto della scheda (banner, foto, badge) resta com'è.</summary>
    void SeguiAmici()
    {
        var nuovo = profilo.Aggiorna(app.Amici);
        if (nuovo == profilo) return;
        profilo = nuovo;
        ascolto?.Aggiorna(nuovo);
    }

    bool AppScura => ActualThemeVariant == ThemeVariant.Dark;

    void Disegna()
    {
        var tinta = new TintaProfilo(profilo, AppScura, seguiNeutri);
        var pila = new StackPanel { Spacing = 12, Margin = new Thickness(18, 0, 18, 20) };
        var foto = new FotoProfilo(app.Rete, profilo, tinta) { Margin = new Thickness(0, -44, 0, 0), HorizontalAlignment = HorizontalAlignment.Center };
        pila.Children.Add(foto);
        var nome = new NomeProfilo(profilo.Nome, profilo.Effetto, profilo.Carattere, tinta) { MaxWidth = larghezza - 40, HorizontalAlignment = HorizontalAlignment.Center };
        var chi = ChiSono();
        pila.Children.Add(Pila(4, nome, chi));
        if (profilo.Badge.Count > 0) pila.Children.Add(new StrisciaBadge(profilo.Badge, larghezza / 2 - 10, apriBadge) { HorizontalAlignment = HorizontalAlignment.Center });
        if (profilo.Bio.Length > 0)
        {
            var bio = Testo(profilo.Bio, 13, Peso.Medio, "Inchiostro2", righe: 6);
            bio.TextAlignment = TextAlignment.Center;
            bio.MaxWidth = 250;
            bio.HorizontalAlignment = HorizontalAlignment.Center;
            pila.Children.Add(bio);
        }
        // cosa ascolta adesso: sul mio profilo il lettore, su quello di un amico quello che ha detto (nascosta se non c'è niente)
        ascolto = new SchedaAscolto(app, profilo, tinta, anteprima);
        pila.Children.Add(ascolto);
        if (profilo.Inni.Count > 0) pila.Children.Add(Canzoni());
        if (profilo.Legami.Count > 0 || profilo.Discord is not null) pila.Children.Add(Legami());
        if (azioni?.Invoke() is { } a)
        {
            a.Margin = new Thickness(0, 2, 0, 0);
            a.HorizontalAlignment = HorizontalAlignment.Center;
            pila.Children.Add(a);
        }
        var colonna = new StackPanel { Children = { Banner(), pila } };
        var corpo = new Panel { Children = { new FondoScheda(tinta), colonna } };
        var scheda = new Border { CornerRadius = new CornerRadius(Raggio), ClipToBounds = true, Child = corpo };
        var ambito = new ThemeVariantScope { RequestedThemeVariant = tinta.Schema, Child = scheda };
        // il colore del nome, per le barrette di «sta ascoltando»
        ambito.Resources["NomeScheda"] = new SolidColorBrush(tinta.Nome);
        Content = ambito;
    }

    /// <summary>Il banner: un'immagine (anche animata) o, senza, le tinte da sole. In alto a destra le visite.</summary>
    Control Banner()
    {
        var banner = new Panel { Height = profilo.Banner is null ? 96 : 118, ClipToBounds = true };
        if (profilo.Banner is { } url) banner.Children.Add(new Immagine(app.Rete, url, 0, Movimenti.Accesi, 800));
        if (profilo.Visite is int visite)
        {
            // a 10 dal bordo di una scheda con raggio 22: pillola alta 24, raggio 12
            var numero = new TextBlock
            {
                Text = visite.Migliaia(), FontFamily = Tema.Jakarta, FontSize = 11.5, FontWeight = FontWeight.Bold, Foreground = Brushes.White,
                VerticalAlignment = VerticalAlignment.Center, LineHeight = Math.Round(11.5 * 1.26),
            }.Cifre();
            var occhio = new Icona { Nome = "eye", Misura = 10.5, Peso = PesoIcona.Semi, Colore = Brushes.White, VerticalAlignment = VerticalAlignment.Center };
            var pillola = new Border
            {
                Height = 24, Padding = new Thickness(9, 0), CornerRadius = new CornerRadius(12), Margin = new Thickness(10),
                Background = new SolidColorBrush(Color.FromArgb(107, 0, 0, 0)), HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Top,
                Child = Fila(5, occhio, numero),
            };
            ToolTip.SetTip(pillola, "Profile views");
            Avalonia.Automation.AutomationProperties.SetName(pillola, $"{visite} profile views");
            banner.Children.Add(pillola);
        }
        return banner;
    }

    /// <summary>@nome, pronomi e luogo: una riga sola, quieta.</summary>
    Control ChiSono()
    {
        var fila = Fila(10, Testo("@" + profilo.Handle, 13, Peso.Semi, "Inchiostro2"));
        if (profilo.Pronomi.Length > 0) fila.Children.Add(Testo(profilo.Pronomi, 12.5, Peso.Medio, "Inchiostro2"));
        if (profilo.Luogo.Length > 0)
        {
            var spillo = new Icona { Nome = "mappin", Misura = 10, VerticalAlignment = VerticalAlignment.Center }.Colore(Icona.ColoreProperty, "Inchiostro2");
            fila.Children.Add(Fila(3, spillo, Testo(profilo.Luogo, 12.5, Peso.Medio, "Inchiostro2")));
        }
        foreach (var c in fila.Children) c.VerticalAlignment = VerticalAlignment.Center;
        fila.HorizontalAlignment = HorizontalAlignment.Center;
        return fila;
    }

    /// <summary>
    /// Le canzoni del profilo, fino a 3, in una tessera sola con un filo fra una e l'altra. Angoli concentrici: la
    /// tessera ha raggio 14, le copertine stanno a 5 dal bordo e hanno raggio 9.
    /// </summary>
    Control Canzoni()
    {
        var pila = new StackPanel();
        var posto = 0;
        foreach (var inno in profilo.Inni.Take(3))
        {
            if (posto++ > 0) pila.Children.Add(new Border { Height = 1, Margin = new Thickness(44, 0, 0, 0) }.Fondo("Velo8"));
            pila.Children.Add(Canzone(inno));
        }
        return new Border { Padding = new Thickness(5), CornerRadius = new CornerRadius(14), Child = pila }.Fondo("Velo8");
    }

    /// <summary>Una canzone del profilo: copertina, titolo e un tasto per ascoltarla.</summary>
    Control Canzone(Track inno)
    {
        var questa = app.Lettore.Corrente?.Key == inno.Key;
        var suona = questa && app.Lettore.Suonando;
        var copertina = new Copertina(app.Rete, inno.Artwork?.Ridotta(120), 9, pixel: 102) { Width = 34, Height = 34 };
        var righe = DueRighe(inno.Title, inno.ArtistLine, 12.5);
        righe.VerticalAlignment = VerticalAlignment.Center;
        var simbolo = new Icona { Nome = suona ? "pause.fill" : "play.fill", Misura = 10, Peso = PesoIcona.Semi, RenderTransform = new TranslateTransform(suona ? 0 : 0.5, 0) }
            .Colore(Icona.ColoreProperty, "Fondo");
        var tasto = Premi(new Border { Width = 26, Height = 26, CornerRadius = new CornerRadius(13), Child = simbolo }.Fondo("Inchiostro"),
            () => { if (questa) app.Lettore.Alterna(); else app.Lettore.Suona(inno); }, suona ? "Pause" : $"Play {inno.Title}");
        tasto.VerticalAlignment = VerticalAlignment.Center;
        var riga = FilaLarga(10, copertina, righe.Allarga(), tasto);
        riga.Height = 44;
        riga.Margin = new Thickness(0, 0, 3, 0);
        ToolTip.SetTip(riga, "Profile song");
        return riga;
    }

    /// <summary>I legami: segni nudi, senza cerchi.</summary>
    Control Legami()
    {
        var fila = Fila(4);
        fila.HorizontalAlignment = HorizontalAlignment.Center;
        foreach (var legame in profilo.Legami.Take(6))
        {
            var l = legame;
            fila.Children.Add(Segno(l.Icona(), l.Nome(), () => Apri(l.Url)));
        }
        if (profilo.Discord is { } discord)
            fila.Children.Add(Segno(nomeCopiato ? "checkmark" : "bubble.left", $"Discord: {discord}. Click to copy", () =>
            {
                _ = TopLevel.GetTopLevel(this)?.Clipboard?.SetTextAsync(discord);
                nomeCopiato = true;
                Disegna();
                DispatcherTimer.RunOnce(() => { nomeCopiato = false; Disegna(); }, TimeSpan.FromSeconds(1.6));
            }));
        return fila;
    }

    /// <summary>Un legame del profilo (anche di un amico, dal server): si apre solo se è https.</summary>
    void Apri(Uri url)
    {
        if (PlayerCore.RemoteAddress.IsAllowed(url)) _ = TopLevel.GetTopLevel(this)?.Launcher.LaunchUriAsync(url);
    }

    /// <summary>Un legame sulla scheda: solo il segno, che si scurisce passandoci sopra.</summary>
    static Button Segno(string icona, string etichetta, Action azione)
    {
        var simbolo = new Icona { Nome = icona, Misura = 14 }.Colore(Icona.ColoreProperty, "Inchiostro2");
        var b = Premi(new Panel { Width = 30, Height = 26, Background = Brushes.Transparent, Children = { simbolo } }, azione, etichetta);
        b.PointerEntered += (_, _) => simbolo.Colore(Icona.ColoreProperty, "Inchiostro");
        b.PointerExited += (_, _) => simbolo.Colore(Icona.ColoreProperty, "Inchiostro2");
        return b;
    }
}

/// <summary>
/// I badge in vista, in una striscia come su Discord. Passandoci sopra il badge si muove a modo suo e sopra compare il
/// cartellino col nome; il cartellino resta dentro la scheda e la sua freccia punta il badge. Angoli concentrici:
/// striscia con raggio 10, margine 3, il riquadro di ogni badge raggio 7.
/// </summary>
public sealed class StrisciaBadge : Panel
{
    /// <summary>Solo nelle prove (<c>PROVA_BADGE</c>): tiene quel badge acceso, fermo a metà movimento.</summary>
    public static int? Prova { get; set; }
    const double Lato = 28;

    readonly IReadOnlyList<Badge> mostrati;
    readonly double margine;
    readonly Border striscia;
    readonly List<DisegnoBadge> disegni = [];
    CartellinoBadge? cartellino;
    int posto;
    int? sopra;

    /// <param name="margine">Quanto può allargarsi il cartellino a destra e a sinistra del centro della striscia.</param>
    /// <param name="apri">Premendo un badge: apre la finestra dei badge.</param>
    public StrisciaBadge(IReadOnlyList<Badge> badge, double margine = 150, Action<Badge>? apri = null)
    {
        mostrati = badge.Take(6).ToList();
        this.margine = margine;
        var fila = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 1 };
        for (var i = 0; i < mostrati.Count; i++)
        {
            var uno = mostrati[i];
            var indice = i;
            var disegno = new DisegnoBadge(uno.Id, uno.Livello, 22, istante: Prova == i ? 0.3 : null)
            { HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
            disegni.Add(disegno);
            var cella = new Border { Width = Lato, Height = Lato, CornerRadius = new CornerRadius(7), Background = Brushes.Transparent, Child = disegno };
            cella.PointerEntered += (_, _) => { sopra = indice; Accendi(); };
            cella.PointerExited += (_, _) => { if (sopra == indice) { sopra = null; Accendi(); } };
            cella.PointerPressed += (_, e) => { if (e.GetCurrentPoint(cella).Properties.IsLeftButtonPressed) apri?.Invoke(uno); };
            if (apri is not null) cella.Cursor = new Cursor(StandardCursorType.Hand);
            Avalonia.Automation.AutomationProperties.SetName(cella, uno.Descrizione());
            fila.Children.Add(cella);
        }
        striscia = new Border { Padding = new Thickness(3), CornerRadius = new CornerRadius(10), Child = fila }.Fondo("Velo8");
        Children.Add(striscia);
        Accendi();
    }

    void Accendi()
    {
        var acceso = sopra ?? Prova;
        for (var i = 0; i < disegni.Count; i++) disegni[i].Attivo = acceso == i;
        if (cartellino is not null) { Children.Remove(cartellino); cartellino = null; }
        if (acceso is int a && a >= 0 && a < mostrati.Count)
        {
            posto = a;
            cartellino = new CartellinoBadge(mostrati[a].Aspetto.Nome, mostrati[a].Dettaglio);
            Children.Add(cartellino);
        }
        InvalidateArrange();
    }

    protected override Size MeasureOverride(Size disponibile)
    {
        striscia.Measure(disponibile);
        cartellino?.Measure(Size.Infinity);
        return striscia.DesiredSize;
    }

    protected override Size ArrangeOverride(Size finale)
    {
        striscia.Arrange(new Rect(striscia.DesiredSize));
        if (cartellino is not null)
        {
            var misura = cartellino.DesiredSize;
            var largo = 6 + mostrati.Count * Lato + (mostrati.Count - 1);
            var centro = 3 + Lato / 2 + posto * (Lato + 1);
            var x = Math.Min(Math.Max(centro - misura.Width / 2, largo / 2 - margine), largo / 2 + margine - misura.Width);
            cartellino.Freccia = centro - x;
            cartellino.Arrange(new Rect(new Point(x, -misura.Height - 4), misura));
        }
        return striscia.DesiredSize;
    }
}
