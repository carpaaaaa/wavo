// Traduzione di apps/mac/Sources/App/Viste/RigaBrano.swift.
using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.VisualTree;
using App.Design;
using App.Stato;
using PlayerModels;
using static App.Design.Ui;

namespace App.Viste;

/// <summary>
/// Un brano in una lista. Due clic lo fanno partire, con la lista intorno come coda; il tasto destro apre il menu.
/// Con una <see cref="SelezioneBrani"/>, Ctrl-clic e Maiusc-clic la scelgono insieme ad altre (vedi SceltaBrani.cs).
///
/// La riga sporge di 10 punti a destra e a sinistra del contenuto: così numeri, copertine e durate stanno sulla stessa
/// linea dei titoli della pagina, e il fondo che compare passando sopra ha aria intorno. Chi la usa mette le righe in
/// una colonna con margine <c>-Sporgenza</c>.
/// </summary>
public sealed class RigaBrano : Border
{
    public const double Sporgenza = 10;

    readonly AppModel app;
    readonly Track brano;
    readonly IReadOnlyList<Track> coda;
    readonly int? numero;
    readonly bool copertina;
    readonly bool artista, album, colonnaPersona;
    readonly Persona? persona;
    readonly DateTimeOffset? quando;
    readonly Action? togli;
    /// <summary>Per i brani consigliati in fondo a una playlist: il tasto «+» che li aggiunge a quella playlist.</summary>
    readonly Action? aggiungiQui;
    readonly SelezioneBrani? selezione;
    /// <summary>Come la conosce la selezione: l'id della voce nella playlist, o il brano.</summary>
    readonly string chi;
    readonly Panel segnoPosto = new() { Width = 24 };
    readonly Panel tastoCopertina = new();
    PulsanteIcona cuore = null!;
    PulsanteCoda tastoCoda = null!;
    PulsantePlaylist tastoPlaylist = null!;
    bool sopra;

    bool InCorso => app.Lettore.Corrente?.Key == brano.Key;
    bool Piace => app.Lettore.Preferiti.Contains(brano.Key);
    bool Scelta => selezione?.Contiene(chi) == true;

    public RigaBrano(AppModel app, Track brano, IReadOnlyList<Track>? coda = null, int? numero = null, bool copertina = true, bool artista = true,
                     bool album = true, bool colonnaPersona = false, Persona? persona = null, DateTimeOffset? quando = null, Action? togli = null,
                     Action? aggiungiQui = null, SelezioneBrani? selezione = null, string? idRiga = null)
    {
        this.selezione = selezione; chi = idRiga ?? brano.Key;
        this.app = app; this.brano = brano; this.coda = coda ?? []; this.numero = numero; this.copertina = copertina;
        this.artista = artista; this.album = album; this.colonnaPersona = colonnaPersona; this.persona = persona; this.quando = quando; this.togli = togli; this.aggiungiQui = aggiungiQui;
        Padding = new Thickness(Sporgenza, 0);
        Height = copertina ? 52 : 44;
        CornerRadius = new CornerRadius(10);
        Background = Brushes.Transparent;
        Disegna();
        // il brano in corso e i cuori cambiano da fuori: la riga si ridisegna da sola
        this.Osserva(app.Lettore, Disegna, nameof(Lettore.Corrente), nameof(Lettore.Suonando), nameof(Lettore.Preferiti));

        // il fondo si alza in dissolvenza, come il cuore e i tasti che compaiono
        Background ??= Brushes.Transparent;
        this.FondoMorbido();
        PointerEntered += (_, _) => Sopra(true);
        PointerExited += (_, _) => Sopra(false);
        // con Ctrl o Maiusc il doppio clic sceglie, non fa partire. Sui tasti della riga (il nome del disco, il cuore, la
        // coda) i due clic restano a loro, come sul Mac: prima il secondo faceva partire il brano, la riga si rifaceva
        // fra pressione e rilascio e il tasto perdeva il suo clic (un clic svelto dopo un Ctrl-clic non apriva il disco)
        DoubleTapped += (_, e) =>
        {
            if (SuUnTasto(e.Source)) return;
            if (selezione is null || e.KeyModifiers == KeyModifiers.None) Suona();
        };
        if (selezione is not null)
        {
            // Ctrl e Maiusc valgono su tutta la riga, anche sopra il nome del disco (un link) e i tasti: il clic si prende
            // prima di loro, così non porta via dalla pagina. Conta anche il secondo di due clic svelti: due Ctrl-clic sulla
            // stessa riga la scelgono e la tolgono.
            AddHandler(PointerPressedEvent, (_, e) =>
            {
                if (!e.GetCurrentPoint(this).Properties.IsLeftButtonPressed || (e.KeyModifiers & (KeyModifiers.Control | KeyModifiers.Shift | KeyModifiers.Meta)) == 0) return;
                selezione.Clic(chi, e.KeyModifiers);
                e.Handled = true;
            }, Avalonia.Interactivity.RoutingStrategies.Tunnel);
            // il clic semplice sulla riga (non sui suoi tasti, che lo tengono per sé) lascia la scelta; il secondo di un
            // doppio clic fa partire il brano e basta
            PointerPressed += (_, e) =>
            {
                if (e.ClickCount == 1 && e.GetCurrentPoint(this).Properties.IsLeftButtonPressed) selezione.Clic(chi, e.KeyModifiers);
            };
            // la selezione vive quanto la pagina, la riga si rifà spesso: si ascoltano solo finché sono in vista
            AttachedToVisualTree += (_, _) => { selezione.Cambiata += Accendi; Accendi(); };
            DetachedFromVisualTree += (_, _) => selezione.Cambiata -= Accendi;
        }
        Avalonia.Automation.AutomationProperties.SetName(this, $"{brano.Title}, {brano.ArtistLine}");
    }

    void Disegna()
    {
        var colonne = new List<Control?>();
        segnoPosto.Children.Clear();
        tastoCopertina.Children.Clear();
        (segnoPosto.Parent as Panel)?.Children.Remove(segnoPosto);
        (tastoCopertina.Parent as Panel)?.Children.Remove(tastoCopertina);
        if (numero is not null) { segnoPosto.VerticalAlignment = VerticalAlignment.Center; colonne.Add(segnoPosto); }
        if (copertina)
        {
            var figura = new Panel { Width = 40, Height = 40, VerticalAlignment = VerticalAlignment.Center };
            figura.Children.Add(new Copertina(app.Rete, brano.Artwork?.Ridotta(250), 8, pixel: 160));
            figura.Children.Add(tastoCopertina);
            colonne.Add(figura);
        }
        var accento = InCorso ? "AccentoTesto" : "Inchiostro";
        var titoli = Pila(1, Testo(brano.Title, 13, Peso.Semi, accento));
        if (artista) titoli.Children.Add(Testo(brano.ArtistLine, 12, Peso.Regolare, "Inchiostro2"));
        titoli.VerticalAlignment = VerticalAlignment.Center;
        var nome = numero is null && InCorso ? FilaLarga(8, new Barre(app.Lettore.Suonando, "AccentoTesto"), titoli.Allarga()) : (Control)titoli;
        nome.VerticalAlignment = VerticalAlignment.Center;
        colonne.Add(nome.Allarga());
        if (album) colonne.Add(Disco().Allarga());
        if (colonnaPersona) colonne.Add(Chi(persona, quando));
        // in coda e in una playlist: compaiono passando sopra, il posto resta loro (la spunta si vede comunque)
        tastoCoda = new PulsanteCoda(app, brano) { VerticalAlignment = VerticalAlignment.Center, Visibile = sopra };
        tastoPlaylist = new PulsantePlaylist(app, brano) { VerticalAlignment = VerticalAlignment.Center, Visibile = sopra };
        // col selettore aperto la riga resta accesa: il tasto da cui parte non sparisce
        tastoPlaylist.ApertoCambiato += aperto => { if (!aperto && !sopra) Sopra(false); };
        cuore = new PulsanteIcona(Piace ? "heart.fill" : "heart", Piace ? "Unlike" : "Like", () => app.Scaffale.AlternaPreferito(brano), 13,
                                  colore: Piace ? "AccentoTesto" : "Inchiostro2")
        { VerticalAlignment = VerticalAlignment.Center };
        // si vede passando sopra, o sempre se il cuore c'è già; il posto resta suo, così le colonne non si spostano
        cuore.Opacity = Piace || sopra ? 1 : 0;
        cuore.Morbido();
        colonne.Add(Fila(0, tastoCoda, tastoPlaylist, cuore).Allinea(v: VerticalAlignment.Center));
        if (aggiungiQui is not null)
            colonne.Add(new PulsanteIcona("plus", "Add to this playlist", aggiungiQui, 14, colore: "Inchiostro", peso: PesoIcona.Semi) { VerticalAlignment = VerticalAlignment.Center });
        var durata = Testo((brano.Duration ?? 0).ComeTempo(), 12, Peso.Regolare, "Inchiostro2").Cifre();
        durata.Width = 38;
        durata.TextAlignment = TextAlignment.Right;
        durata.VerticalAlignment = VerticalAlignment.Center;
        colonne.Add(durata);
        Child = FilaLarga(12, colonne.ToArray());
        ContextMenu = Menu(togli);
        Segno();
    }

    /// <summary>La ricerca anticipata del brano, se il puntatore resta sulla riga: al clic parte prima.</summary>
    IDisposable? anticipo;

    void Sopra(bool dentro)
    {
        sopra = dentro;
        anticipo?.Dispose();
        anticipo = dentro ? Avalonia.Threading.DispatcherTimer.RunOnce(() => { if (sopra) app.Lettore.Anticipa(brano); }, TimeSpan.FromMilliseconds(250)) : null;
        var acceso = dentro || tastoPlaylist.Aperto;
        Accendi();
        cuore.Opacity = Piace || acceso ? 1 : 0;
        tastoCoda.Visibile = acceso;
        tastoPlaylist.Visibile = acceso;
        Segno();
    }

    /// <summary>Il fondo: più deciso se la riga è scelta, leggero sotto il puntatore, niente altrimenti.</summary>
    void Accendi()
    {
        if (Scelta) this.Fondo("Scelta");
        else if (sopra || tastoPlaylist.Aperto) this.Fondo("Piano");
        else Background = Brushes.Transparent;
    }

    /// <summary>Davanti alla riga: il numero, le barrette se è il brano in corso, il tasto per ascoltare passando sopra.</summary>
    void Segno()
    {
        var pausa = InCorso && app.Lettore.Suonando;
        segnoPosto.Children.Clear();
        if (numero is int n)
        {
            if (sopra)
            {
                var b = Premi(new Icona { Nome = pausa ? "pause.fill" : "play.fill", Misura = 12, HorizontalAlignment = HorizontalAlignment.Left }
                    .Colore(Icona.ColoreProperty, "Inchiostro"), AscoltaOFerma, pausa ? "Pause" : "Play");
                b.Height = 28;
                segnoPosto.Children.Add(b);
            }
            else if (InCorso) segnoPosto.Children.Add(new Barre(app.Lettore.Suonando, "AccentoTesto") { HorizontalAlignment = HorizontalAlignment.Left });
            else segnoPosto.Children.Add(Testo(n.ToString(), 12, Peso.Regolare, "Inchiostro3").Cifre());
        }
        tastoCopertina.Children.Clear();
        if (numero is null && copertina && sopra)
        {
            var simbolo = new Icona { Nome = pausa ? "pause.fill" : "play.fill", Misura = 10, Peso = PesoIcona.Grassetto,
                                      RenderTransform = new TranslateTransform(pausa ? 0 : 0.5, 0) }.Colore(Icona.ColoreProperty, "Fondo");
            var cerchio = new Border { Width = 26, Height = 26, CornerRadius = new CornerRadius(13), Child = simbolo }.Fondo("Inchiostro");
            tastoCopertina.Children.Add(Premi(cerchio, AscoltaOFerma, pausa ? "Pause" : "Play").Allinea(HorizontalAlignment.Center, VerticalAlignment.Center));
        }
    }

    Control Disco()
    {
        if (brano.Album is not { } disco) return new Panel();
        var t = Testo(disco.Title, 12, Peso.Regolare, "Inchiostro2");
        t.VerticalAlignment = VerticalAlignment.Center;
        var b = Premi(t, () => { if (disco.Id is { } id) app.Vai(Pagina.Album(id)); }, $"Go to album {disco.Title}");
        b.HorizontalAlignment = HorizontalAlignment.Left;
        b.VerticalAlignment = VerticalAlignment.Center;
        b.IsEnabled = disco.Id is not null;
        b.RenderTransform = null;
        t.ColoreMorbido();
        b.PointerEntered += (_, _) => { t.Colore(TextBlock.ForegroundProperty, "Inchiostro"); t.TextDecorations = TextDecorations.Underline; };
        b.PointerExited += (_, _) => { t.Colore(TextBlock.ForegroundProperty, "Inchiostro2"); t.TextDecorations = null; };
        return b;
    }

    Control Chi(Persona? persona, DateTimeOffset? quando)
    {
        var posto = new Panel { Width = 128, VerticalAlignment = VerticalAlignment.Center };
        if (persona is null) return posto;
        var t = Testo(persona.Nome, 12, Peso.Regolare, "Inchiostro2");
        t.VerticalAlignment = VerticalAlignment.Center;
        var fila = Fila(7, new Avatar(app.Rete, persona.Foto, persona.Nome, 20, persona.Colore), t);
        var detto = quando is { } q ? $"Added by {persona.Nome} on {q.ToString("MMMM d", System.Globalization.CultureInfo.GetCultureInfo("en-US"))}" : $"Added by {persona.Nome}";
        ToolTip.SetTip(fila, detto);
        posto.Children.Add(fila);
        return posto;
    }

    ContextMenu Menu(Action? togli) => MenuBrano.Nuovo(app, brano, Suona, togli, selezione, chi);

    void Suona() => app.Lettore.Suona(brano, coda);

    /// <summary>Se il punto toccato sta dentro un tasto acceso della riga.</summary>
    bool SuUnTasto(object? fonte) =>
        fonte is Visual v && v.GetSelfAndVisualAncestors().TakeWhile(x => x != this).Any(x => x is Button { IsEffectivelyEnabled: true });

    void AscoltaOFerma()
    {
        if (InCorso) app.Lettore.Alterna(); else Suona();
    }

    /// <summary>Una colonna di righe, che sporge di <see cref="Sporgenza"/> ai lati come chiede la riga.</summary>
    public static Control Colonna(IEnumerable<Control> righe)
    {
        var p = Riempi(new StackPanel { Spacing = 2 }, righe);
        p.Margin = new Thickness(-Sporgenza, 0);
        // dentro un contenitore: chi la usa può dare i suoi margini senza togliere la sporgenza
        return new Panel { Children = { p } };
    }
}
