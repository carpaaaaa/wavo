// Traduzione di apps/mac/Sources/App/Viste/RigaBrano.swift.
using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using App.Design;
using App.Stato;
using PlayerModels;
using static App.Design.Ui;

namespace App.Viste;

/// <summary>
/// Un brano in una lista. Due clic lo fanno partire, con la lista intorno come coda; il tasto destro apre il menu.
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
    readonly Panel segnoPosto = new() { Width = 24 };
    readonly Panel tastoCopertina = new();
    PulsanteIcona cuore = null!;
    bool sopra;

    bool InCorso => app.Lettore.Corrente?.Key == brano.Key;
    bool Piace => app.Lettore.Preferiti.Contains(brano.Key);

    public RigaBrano(AppModel app, Track brano, IReadOnlyList<Track>? coda = null, int? numero = null, bool copertina = true, bool artista = true,
                     bool album = true, bool colonnaPersona = false, Persona? persona = null, DateTimeOffset? quando = null, Action? togli = null,
                     Action? aggiungiQui = null)
    {
        this.app = app; this.brano = brano; this.coda = coda ?? []; this.numero = numero; this.copertina = copertina;
        this.artista = artista; this.album = album; this.colonnaPersona = colonnaPersona; this.persona = persona; this.quando = quando; this.togli = togli; this.aggiungiQui = aggiungiQui;
        Padding = new Thickness(Sporgenza, 0);
        Height = copertina ? 52 : 44;
        CornerRadius = new CornerRadius(10);
        Background = Brushes.Transparent;
        Disegna();
        // il brano in corso e i cuori cambiano da fuori: la riga si ridisegna da sola
        this.Osserva(app.Lettore, Disegna, nameof(Lettore.Corrente), nameof(Lettore.Suonando), nameof(Lettore.Preferiti));

        PointerEntered += (_, _) => Sopra(true);
        PointerExited += (_, _) => Sopra(false);
        DoubleTapped += (_, _) => Suona();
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
        cuore = new PulsanteIcona(Piace ? "heart.fill" : "heart", Piace ? "Unlike" : "Like", () => app.Scaffale.AlternaPreferito(brano), 13,
                                  colore: Piace ? "AccentoTesto" : "Inchiostro2")
        { VerticalAlignment = VerticalAlignment.Center };
        // si vede passando sopra, o sempre se il cuore c'è già; il posto resta suo, così le colonne non si spostano
        cuore.Opacity = Piace || sopra ? 1 : 0;
        colonne.Add(cuore);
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
        if (dentro) this.Fondo("Piano"); else Background = Brushes.Transparent;
        cuore.Opacity = Piace || dentro ? 1 : 0;
        Segno();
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

    ContextMenu Menu(Action? togli)
    {
        MenuItem Voce(string testo, Action azione, bool attiva = true)
        {
            var v = new MenuItem { Header = testo, IsEnabled = attiva };
            v.Click += (_, _) => azione();
            return v;
        }
        var aggiungi = new MenuItem { Header = "Add to playlist", IsEnabled = app.Scaffale.Mie.Count > 0 };
        foreach (var lista in app.Scaffale.Mie) aggiungi.Items.Add(Voce(lista.Titolo, () => app.Scaffale.Aggiungi([brano], lista.Id)));
        var menu = new ContextMenu();
        menu.Items.Add(Voce("Play", Suona));
        menu.Items.Add(Voce("Play next", () => app.Lettore.RiproduciDopo(brano)));
        menu.Items.Add(Voce("Add to queue", () => app.Lettore.Accoda(brano)));
        menu.Items.Add(aggiungi);
        menu.Items.Add(new Separator());
        menu.Items.Add(Voce(Piace ? "Unlike" : "Like", () => app.Scaffale.AlternaPreferito(brano)));
        menu.Items.Add(new Separator());
        menu.Items.Add(Voce("Go to album", () => { if (brano.Album?.Id is { } id) app.Vai(Pagina.Album(id)); }, brano.Album?.Id is not null));
        menu.Items.Add(Voce("Go to artist", () => { if (brano.Artists.FirstOrDefault()?.Id is { } id) app.Vai(Pagina.Artista(id)); }, brano.Artists.FirstOrDefault()?.Id is not null));
        if (togli is not null)
        {
            menu.Items.Add(new Separator());
            menu.Items.Add(Voce("Remove from playlist", togli));
        }
        return menu;
    }

    void Suona() => app.Lettore.Suona(brano, coda);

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
