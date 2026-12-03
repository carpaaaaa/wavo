// Traduzione di apps/mac/Sources/App/Viste/VistaClassifica.swift.
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Styling;
using Avalonia.Threading;
using App.Design;
using App.Stato;
using static App.Design.Pezzi;
using static App.Design.PezziSociali;
using static App.Design.Ui;

namespace App.Viste;

/// <summary>
/// La classifica: una stagione è un mese. In cima il podio, sotto tutti gli altri; i badge dei primi dieci arrivano solo
/// quando il mese finisce.
/// </summary>
public sealed class VistaClassifica : UserControl
{
    /// <summary>Solo per le prove (<c>PROVA_STAGIONE</c>): «amici» o una stagione passata.</summary>
    public static string? Prova { get; set; }

    readonly AppModel app;
    readonly ScrollViewer scorre = new() { VerticalScrollBarVisibility = ScrollBarVisibility.Hidden, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
    readonly Panel fondo = new() { VerticalAlignment = VerticalAlignment.Bottom };
    Stagione? stagione;
    IReadOnlyList<string> passate = [];
    /// <summary>null è la stagione in corso.</summary>
    string? scelta;
    bool soloAmici;
    string? avviso;
    int richiesta;

    public VistaClassifica(AppModel app)
    {
        this.app = app;
        Content = new Panel { Children = { scorre, fondo } };
        // le tinte di foto e nomi seguono il tema: se cambia mentre la pagina è aperta si ridisegna
        ActualThemeVariantChanged += (_, _) => Disegna();
        if (Prova is { } prova) { if (prova == "amici") soloAmici = true; else scelta = prova; }
        Disegna();
        Lavori.Avvia(async () =>
        {
            IReadOnlyList<string> lette = [];
            try { lette = await app.Servizi.Sociale.StagioniPassate(); } catch { }
            await Dispatcher.UIThread.InvokeAsync(() => { passate = lette; Disegna(); });
        });
        Carica();
    }

    /// <summary>La mia voce quando non sono fra quelli elencati: resta in vista in fondo.</summary>
    VoceClassifica? FuoriLista => stagione is { Io: { } mia } s && s.Voci.All(v => v.Persona.Id != mia.Persona.Id) ? mia : null;

    void Disegna()
    {
        var pila = new StackPanel { Spacing = 26 };
        pila.Children.Add(Testata());
        if (stagione is { } s)
        {
            if (s.Voci.Count == 0)
                pila.Children.Add(Testo(soloAmici ? "None of your friends have listened this month yet." : "No one on the leaderboard yet.", 13, Peso.Medio, "Inchiostro2"));
            else { pila.Children.Add(Podio(s)); pila.Children.Add(Elenco(s)); }
        }
        else if (avviso is not null) pila.Children.Add(RigaAvviso(avviso));
        // se la mia riga è fissata in fondo, la lista le lascia il posto
        var largo = AlPiu1100(pila);
        largo.Margin = new Thickness(Tema.Margine, 14, Tema.Margine, Tema.SottoLettore + (FuoriLista is null ? 0 : 64));
        var dove = scorre.Offset;
        scorre.Content = largo;
        scorre.Offset = dove;
        fondo.Children.Clear();
        if (FuoriLista is { } mia) fondo.Children.Add(Fissata(mia));
    }

    // MARK: Testata

    Control Testata()
    {
        var colonna = Pila(6, Testo(NomeMese, 34, Peso.Extra, stretto: -0.03), Testo(Frase, 13, Peso.Medio, "Inchiostro2", righe: 3));
        colonna.VerticalAlignment = VerticalAlignment.Bottom;
        Control? menu = null;
        if (passate.Count > 0)
        {
            var voci = new List<VoceMenu>();
            if (scelta is not null) voci.Add(new VoceMenu("Back to this month", () => { scelta = null; Carica(); }));
            voci.AddRange(passate.Select(id => new VoceMenu(Maiuscola(Badge.Mese(id)), () => { scelta = id; Carica(); })));
            menu = MenuPillola(scelta is null ? "Past seasons" : "Other seasons", voci);
            menu.VerticalAlignment = VerticalAlignment.Bottom;
        }
        var chi = new SegmentiPiano<bool>([(false, "Everyone"), (true, "Friends")], soloAmici, v => { soloAmici = v; Carica(); }) { Width = 168, VerticalAlignment = VerticalAlignment.Bottom };
        return FilaLarga(20, colonna.Allarga(), menu, chi);
    }

    string NomeMese
    {
        get
        {
            var id = stagione?.Id ?? scelta ?? $"{DateTime.Now.Year:0000}-{DateTime.Now.Month:00}";
            var intero = Maiuscola(Badge.Mese(id));
            // l'anno si dice solo per le stagioni passate
            return stagione?.Definitiva == true ? intero : intero.Split(' ')[0];
        }
    }

    string Frase
    {
        get
        {
            if (stagione is not { } s) return " ";
            if (s.Definitiva)
            {
                var primo = s.Voci.FirstOrDefault() is { } v ? (v.Persona.Amicizia == StatoAmicizia.Io ? "You won" : $"{v.Persona.Nome} won") : null;
                return "Season closed. " + (primo is null ? "" : primo + ": the top ten got their badges.");
            }
            var giorni = Math.Max(0, (int)(s.Fine.LocalDateTime - DateTime.Now).TotalDays);
            var quanto = giorni == 0 ? "Last day." : giorni == 1 ? "One day left." : $"{giorni} days left.";
            return quanto + " When the month ends the top ten get their badge, and keep it forever.";
        }
    }

    static string Maiuscola(string testo) => testo.Length == 0 ? testo : char.ToUpperInvariant(testo[0]) + testo[1..];

    // MARK: Podio

    /// <summary>Tre tessere piatte: il primo al centro, un po' più alto.</summary>
    Control Podio(Stagione s)
    {
        var primi = s.Voci.Take(3).ToList();
        var ordine = new List<VoceClassifica>();
        if (primi.Count > 1) ordine.Add(primi[1]);
        ordine.Add(primi[0]);
        if (primi.Count > 2) ordine.Add(primi[2]);
        var g = new Grid { ColumnSpacing = 12 };
        for (var i = 0; i < ordine.Count; i++)
        {
            g.ColumnDefinitions.Add(new ColumnDefinition(GridLength.Star));
            var gradino = Gradino(ordine[i], s);
            gradino.VerticalAlignment = VerticalAlignment.Bottom;
            Grid.SetColumn(gradino, i);
            g.Children.Add(gradino);
        }
        return g;
    }

    Control Gradino(VoceClassifica voce, Stagione s)
    {
        var primo = voce.Posto == 1;
        var io = voce.Persona.Amicizia == StatoAmicizia.Io;
        // chi ha i bonus dei membri ha dietro la tessera il suo banner e attorno il bordo della sua scheda; sul banner la
        // tessera è scura qualunque sia il tema, come la scheda del profilo con l'immagine dietro
        var banner = BannerDi(voce);
        var scuro = banner is not null;
        var bordo = voce.Aspetto?.Bordo;
        var badge = new Badge(primo ? "season_champion" : "season_podium", s.Id, voce.Posto);
        var posto = Testo($"{voce.Posto}", 13, Peso.Extra, io ? "AccentoTesto" : (scuro ? "Inchiostro2" : "Inchiostro3")).Cifre();
        var nome = NomeVoce(voce, primo ? 16 : 14, Peso.Grassetto, -0.01, scuro);
        var handle = Testo("@" + voce.Persona.Handle, 12, Peso.Medio, "Inchiostro2");
        var ore = Testo(voce.Secondi.ComeOre(), 13, Peso.Semi).Cifre();
        var foto = FotoVoce(voce, primo ? 68 : 56, scuro ? FondoVoce.BordoSulBanner : ColoreTema("Piano"), scuro);
        var pila = Pila(10, posto, foto, Pila(1, nome, handle), ore);
        // il badge che avrà (o che ha avuto, a stagione chiusa): lo dà la classifica di tutti, non quella fra amici
        if (!soloAmici)
        {
            var disegno = new Panel { Width = 26, Height = 26, Opacity = s.Definitiva ? 1 : 0.55,
                Children = { new DisegnoBadge(badge.Id, null, 24) { HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center } } };
            ToolTip.SetTip(disegno, s.Definitiva ? badge.Aspetto.Nome : $"At the end of the month: {badge.Aspetto.Nome}");
            pila.Children.Add(disegno);
        }
        void Centra(Control c) { c.HorizontalAlignment = HorizontalAlignment.Center; if (c is StackPanel p) foreach (var f in p.Children) Centra(f); if (c is TextBlock t) t.TextAlignment = TextAlignment.Center; }
        Centra(pila);
        pila.Margin = new Thickness(12, primo ? 22 : 16, 12, 16);
        var tessera = new Panel();
        tessera.Children.Add(banner is { } url
            ? new FondoVoce(app.Rete, url, Tema.Raggio, false, FondoVoce.VeloTessera)
            : new Border { CornerRadius = new CornerRadius(Tema.Raggio) }.Fondo("Piano"));
        tessera.Children.Add(pila);
        if (bordo is not null)
        {
            // il bordo dei membri prende il posto del filo d'accento che segna la mia tessera
            if (BordoVoce.Sopra(bordo, Tema.Raggio) is { } sopra) tessera.Children.Add(sopra);
        }
        else if (io) tessera.Children.Add(new Border { CornerRadius = new CornerRadius(Tema.Raggio), BorderThickness = new Thickness(1.5) }.Colore(Border.BorderBrushProperty, "AccentoTesto"));
        var b = Premi(scuro ? ScuroSopra(tessera) : tessera, () => Apri(voce.Persona), $"{voce.Posto.Ordinale()} place, {voce.Persona.Nome}, {voce.Secondi.ComeOre()}" + (io ? ", that's you" : ""));
        ToolTip.SetTip(b, null);
        if (bordo is null) return b;
        // il bordo sta fuori dal pulsante, che ritaglia quello che sporge; l'aura del bordo Shadow esce di una trentina di
        // punti: passa dietro alle tessere accanto, non sopra
        var guscio = new Panel { Children = { BordoVoce.Dietro(bordo, Tema.Raggio), b } };
        guscio.ZIndex = bordo == "shadow" ? 0 : 1;
        return guscio;
    }

    // MARK: L'aspetto delle voci

    /// <summary>Il banner dietro la voce: solo per chi ha i bonus dei membri.</summary>
    internal static Uri? BannerDi(VoceClassifica voce) => voce.Aspetto is { Membro: true, Banner: { } banner } ? banner : null;

    Color ColoreTema(string chiave) => (this.Pennello(chiave) as ISolidColorBrush)?.Color ?? Colors.Gray;

    bool TemaScuro => ActualThemeVariant == ThemeVariant.Dark;

    /// <summary>Il contenuto nel tema scuro, qualunque sia quello dell'app: i testi sul banner sono quelli del tema scuro.</summary>
    static Control ScuroSopra(Control contenuto) => new ThemeVariantScope { RequestedThemeVariant = ThemeVariant.Dark, Child = contenuto };

    /// <summary>
    /// La foto di una voce com'è sul profilo: anello e bordo, alla misura della classifica. <paramref name="dietro"/> è il colore
    /// su cui sta la foto, per il bordo fra foto e anello. Senza l'aspetto (un server di prima) la foto semplice di sempre.
    /// </summary>
    Control FotoVoce(VoceClassifica voce, double lato, Color dietro, bool scuro)
    {
        if (voce.Aspetto is not { } profilo) return new Avatar(app.Rete, voce.Persona.Foto, voce.Persona.Nome, lato, voce.Persona.Colore);
        // le tinte col tema dell'app (o lo scuro del banner): qui il bianco e il nero non cambiano il tema della voce
        var tinta = new TintaProfilo(profilo, scuro || TemaScuro, seguiNeutri: false).ConBordo(dietro);
        return new FotoProfilo(app.Rete, profilo, tinta, lato);
    }

    /// <summary>Il nome di una voce col carattere e l'effetto del profilo; chi non li ha scelti tiene il nome di sempre.</summary>
    Control NomeVoce(VoceClassifica voce, double misura, Peso peso, double stretto, bool scuro)
    {
        Control contenuto = voce.Aspetto is { } p && (p.Effetto != Profilo.EffettoNome.Nessuno || p.Carattere != Profilo.CarattereNome.Jakarta)
            ? new NomeProfilo(voce.Persona.Nome, p.Effetto, p.Carattere, new TintaProfilo(p, scuro || TemaScuro, seguiNeutri: false), misura)
            : Testo(voce.Persona.Nome, misura, peso, stretto: stretto);
        // un'altezza sola per tutti i caratteri: un nome in Serif o in Wide non fa più alta o più bassa la sua tessera
        return new Border { Height = Math.Ceiling(misura * 1.3), Child = contenuto, VerticalAlignment = VerticalAlignment.Center };
    }

    // MARK: Elenco

    Control Elenco(Stagione s)
    {
        var resto = s.Voci.Skip(3).Take(97).ToList();
        var pila = Pila(2);
        foreach (var voce in resto)
        {
            var v = voce;
            pila.Children.Add(RigaClassifica(v, () => Apri(v.Persona)));
            // dopo il decimo finisce la zona dei badge
            if (v.Posto == 10 && resto[^1].Posto != 10 && !soloAmici) pila.Children.Add(Filo().Margine(12, 6, 12, 6));
        }
        return pila;
    }

    /// <summary>Una riga della classifica: posto, foto, nome e @nome, ore di ascolto a destra. La mia è in evidenza.</summary>
    Control RigaClassifica(VoceClassifica voce, Action azione)
    {
        var io = voce.Persona.Amicizia == StatoAmicizia.Io;
        // chi ha i bonus dei membri ha dietro la riga il suo banner, fermo, con un velo scuro
        var banner = BannerDi(voce);
        var scuro = banner is not null;
        var posto = Testo($"{voce.Posto}", 13, Peso.Semi, io ? "AccentoTesto" : (scuro ? "Inchiostro2" : "Inchiostro3")).Cifre();
        posto.Width = 30;
        posto.TextAlignment = TextAlignment.Right;
        var nome = NomeVoce(voce, 13, Peso.Semi, 0, scuro);
        var handle = Testo("@" + voce.Persona.Handle, 12, Peso.Medio, "Inchiostro2");
        var ore = Testo(voce.Secondi.ComeOre(), 13, io ? Peso.Semi : Peso.Medio, io || scuro ? "Inchiostro" : "Inchiostro2").Cifre();
        // la foto sta sul piano nella mia riga e passandoci sopra, sul fondo nelle altre: il bordo fra foto e anello prende quel colore
        Control Foto(bool sopra) => FotoVoce(voce, 34, scuro ? FondoVoce.BordoSulBanner : ColoreTema(io || sopra ? "Piano" : "Fondo"), scuro);
        var foto = new ContentControl { Content = Foto(false) };
        var fila = FilaLarga(12, posto, foto, nome, handle, new Panel().Allarga(), ore);
        foreach (var c in fila.Children) c.VerticalAlignment = VerticalAlignment.Center;
        fila.Margin = new Thickness(6, 0, 14, 0);
        var fondoVoce = banner is { } url ? new FondoVoce(app.Rete, url, 14, true, FondoVoce.VeloRiga(false)) : null;
        var fondo = new Border { CornerRadius = new CornerRadius(14), Opacity = io ? 1 : 0 }.Fondo("Piano").Morbido();
        var riga = new Panel { Height = 48, Background = Brushes.Transparent, Children = { fondoVoce is not null ? fondoVoce : fondo, fila } };
        var b = Premi(scuro ? ScuroSopra(riga) : riga, azione, $"{voce.Posto.Ordinale()} place, {voce.Persona.Nome}, {voce.Secondi.ComeOre()}" + (io ? ", that's you" : ""));
        b.RenderTransform = null;
        ToolTip.SetTip(b, null);
        // l'anello ha un bordo del colore del fondo: passandoci sopra la foto si rifà con quello del piano
        var anelloSuFondo = voce.Aspetto is { AnelloFoto: not null } && !scuro && !io;
        if (fondoVoce is not null)
        {
            b.PointerEntered += (_, _) => fondoVoce.ImpostaVelo(FondoVoce.VeloRiga(true));
            b.PointerExited += (_, _) => fondoVoce.ImpostaVelo(FondoVoce.VeloRiga(false));
        }
        else if (!io)
        {
            b.PointerEntered += (_, _) => { fondo.Opacity = 1; if (anelloSuFondo) foto.Content = Foto(true); };
            b.PointerExited += (_, _) => { fondo.Opacity = 0; if (anelloSuFondo) foto.Content = Foto(false); };
        }
        return b;
    }

    /// <summary>La mia riga, ferma in fondo sopra la barra del lettore; la lista le sfuma sotto.</summary>
    Control Fissata(VoceClassifica mia)
    {
        var sfuma = new Border { Height = 40 };
        sfuma.Background = Sfumatura();
        ActualThemeVariantChanged += (_, _) => sfuma.Background = Sfumatura();
        var riga = RigaClassifica(mia, () => app.Vai(Pagina.Profilo));
        var sotto = new Border { Padding = new Thickness(Tema.Margine, 0, Tema.Margine, Tema.LettoreAltezza + 12), Child = AlPiu1100(riga) }.Fondo("Fondo");
        return new StackPanel { Children = { sfuma, sotto } };
    }

    /// <summary>Largo quanto lo spazio, fino a 1100, attaccato a sinistra (<c>frame(maxWidth: 1100)</c> poi a sinistra).</summary>
    static Grid AlPiu1100(Control contenuto)
    {
        var g = new Grid { ColumnDefinitions = { new ColumnDefinition(GridLength.Star) { MaxWidth = 1100 }, new ColumnDefinition(GridLength.Auto) } };
        g.Children.Add(contenuto);
        return g;
    }

    IBrush Sfumatura()
    {
        var c = (this.Pennello("Fondo") as ISolidColorBrush)?.Color ?? Colors.White;
        return new LinearGradientBrush
        {
            StartPoint = new RelativePoint(0, 0, RelativeUnit.Relative), EndPoint = new RelativePoint(0, 1, RelativeUnit.Relative),
            GradientStops = { new GradientStop(Color.FromArgb(0, c.R, c.G, c.B), 0), new GradientStop(c, 1) },
        };
    }

    void Apri(Persona persona) => app.Vai(persona.Amicizia == StatoAmicizia.Io ? Pagina.Profilo : Pagina.Persona(persona.Handle));

    void Carica()
    {
        var numero = ++richiesta;
        var (s, amici) = (scelta, soloAmici);
        Lavori.Avvia(async () =>
        {
            try
            {
                var nuova = await app.Servizi.Sociale.Classifica(s, amici);
                await Dispatcher.UIThread.InvokeAsync(() => { if (numero != richiesta) return; stagione = nuova; avviso = null; Disegna(); });
            }
            catch (Exception e) { await Dispatcher.UIThread.InvokeAsync(() => { avviso = e.Message; Disegna(); }); }
        });
    }
}
