// Traduzione di apps/mac/Sources/App/Viste/VistaStanze.swift e di SchedaStanza (VistaHome.swift).
using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using App.Design;
using App.Stato;
using static App.Design.Pezzi;
using static App.Design.Ui;

namespace App.Viste;

/// <summary>
/// Rooms: solo le stanze pubbliche aperte adesso, quelle in cui chiunque può entrare, in una griglia. Le schede sono le
/// stesse di «Rooms for you» nella Home: un clic entra, e il perché di un'entrata non riuscita compare sulla copertina.
/// Si rilegge quando si apre e ogni minuto finché resta aperta (il server tiene la lista in cache 30 secondi).
/// </summary>
public sealed class VistaStanze : PaginaCheScorre
{
    readonly DispatcherTimer orologio;

    public VistaStanze(AppModel app) : base(app)
    {
        this.Osserva(app.Scoperta, Ricostruisci, nameof(Scoperta.Stanze), nameof(Scoperta.StanzeProvate));
        Lavori.Avvia(() => app.Scoperta.CaricaStanze(app, forza: true));
        orologio = new DispatcherTimer(TimeSpan.FromSeconds(60), DispatcherPriority.Normal, (_, _) => Lavori.Avvia(() => app.Scoperta.CaricaStanze(app)));
        AttachedToVisualTree += (_, _) => orologio.Start();
        DetachedFromVisualTree += (_, _) => orologio.Stop();
        Ricostruisci();
    }

    protected override Control Costruisci()
    {
        var testata = Pila(6, Testo("Rooms", 34, Peso.Extra, stretto: -0.03),
                           Testo("Open jams anyone can join. The busiest ones come first.", 13, Peso.Medio, "Inchiostro2", righe: 2));
        var pila = Pila(22, testata);
        var stanze = App.Scoperta.Stanze;
        if (stanze.Count > 0)
        {
            var griglia = new GrigliaSchede { Colonne = Math.Min(6, Griglia.Colonne(Largo, 160, 16)), Spazio = 16, SpazioRighe = 22 };
            foreach (var s in stanze) griglia.Children.Add(new SchedaStanza(App, s));
            pila.Children.Add(griglia);
        }
        else if (!App.Scoperta.StanzeProvate)
            pila.Children.Add(new Rotella("Inchiostro3") { HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 60, 0, 0) });
        else
        {
            // nessuna stanza aperta: lo si dice, e si può aprirne una dal pannello della jam
            var segno = new Icona { Nome = "dot.radiowaves.left.and.right", Misura = 20, HorizontalAlignment = HorizontalAlignment.Center }.Colore(Icona.ColoreProperty, "Inchiostro3");
            var a = Testo("No public rooms right now", 15, Peso.Grassetto);
            var b = Testo("When someone opens a jam to everyone, it shows up here.", 13, Peso.Medio, "Inchiostro2", righe: 2);
            a.HorizontalAlignment = b.HorizontalAlignment = HorizontalAlignment.Center;
            b.TextAlignment = TextAlignment.Center;
            var avvia = new Pillola("Start a jam", () => App.Pannello = Pannello.Jam, quieta: true) { Margin = new Thickness(0, 6, 0, 0) };
            pila.Children.Add(Pila(10, segno, a, b, avvia).Margine(0, 70, 0, 0));
        }
        return pila;
    }
}

/// <summary>
/// Una stanza pubblica, come sulla tavola: la copertina di quello che suona (o la tinta di chi la ospita), sopra la foto di
/// chi la ospita e quante persone ascoltano, sotto il titolo e chi la ospita. Un clic entra e apre il pannello della jam.
/// </summary>
public sealed class SchedaStanza : Button
{
    readonly AppModel app;
    readonly StanzaPubblica stanza;
    readonly Panel figura = new();
    Control? avviso;
    bool attesa;

    public SchedaStanza(AppModel app, StanzaPubblica stanza)
    {
        this.app = app;
        this.stanza = stanza;
        Control copertina = stanza.Copertina is { } url
            ? new Copertina(app.Rete, url, 0)
            : new Border
            {
                Child = new Icona { Nome = "person.2", Misura = 22, Opacity = 0.55, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center }
                    .Colore(Icona.ColoreProperty, "Fondo"),
                Background = new SolidColorBrush(Tema.Colore(stanza.Ospite.Colore)),
            };
        figura.Children.Add(copertina);
        // la foto di chi ospita e quante persone ascoltano, su una pillola scura che si legge su ogni copertina
        var ascoltano = Testo($"{stanza.Ascoltano} listening", 11.5, Peso.Grassetto).Cifre();
        ascoltano.Foreground = Brushes.White;
        ascoltano.VerticalAlignment = VerticalAlignment.Center;
        var gente = new Border
        {
            Padding = new Thickness(3, 3, 9, 3), CornerRadius = new CornerRadius(14), Margin = new Thickness(8),
            HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Top,
            Background = new SolidColorBrush(Tema.Colore(0x0A0A0C, 0.78)),
            Child = Fila(6, new Avatar(app.Rete, stanza.Ospite.Foto, stanza.Ospite.Nome, 22, stanza.Ospite.Colore), ascoltano),
        };
        figura.Children.Add(gente);
        var quadrato = new Border { CornerRadius = new CornerRadius(Tema.RaggioCopertina), ClipToBounds = true, Child = new Quadrato(figura) };
        var sotto = "@" + stanza.Ospite.Handle + (stanza.Riga.Length > 0 ? " · " + stanza.Riga : "");
        Content = Pila(8, quadrato, DueRighe(stanza.Titolo, sotto));
        HorizontalContentAlignment = HorizontalAlignment.Stretch;
        VerticalAlignment = VerticalAlignment.Top;
        Click += (_, _) => Entra();
        ToolTip.SetTip(this, stanza.Brano is { } b ? $"Playing {b}" + (stanza.Artista is { } a ? $" by {a}" : "") : stanza.Titolo);
        Avalonia.Automation.AutomationProperties.SetName(this, $"{stanza.Titolo}, hosted by @{stanza.Ospite.Handle}, {stanza.Ascoltano} listening. Join");
    }

    void Entra()
    {
        if (attesa) return;
        attesa = true;
        Opacity = 0.7;
        Lavori.Avvia(async () =>
        {
            string? perche = null;
            try { await app.Servizi.Jam.Entra(stanza.Codice); }
            catch (StanzaChiusa e) { perche = e.Message; }
            catch (Exception e) { perche = e is Avviso ? e.Message : TestiJam.Frase(e); }
            await Dispatcher.UIThread.InvokeAsync(() =>
            {
                attesa = false;
                Opacity = 1;
                if (perche is null) { app.Pannello = Pannello.Jam; return; }
                MostraAvviso(perche);
            });
        });
    }

    /// <summary>Il perché di un'entrata non riuscita, sulla copertina per qualche secondo; una stanza chiusa poi esce dalla fila.</summary>
    void MostraAvviso(string testo)
    {
        if (avviso is not null) figura.Children.Remove(avviso);
        var t = Testo(testo, 12, Peso.Semi, righe: 2);
        t.Foreground = Brushes.White;
        avviso = new Border
        {
            Padding = new Thickness(9, 7), CornerRadius = new CornerRadius(Tema.RaggioCopertina - 8), Margin = new Thickness(8),
            VerticalAlignment = VerticalAlignment.Bottom, Background = new SolidColorBrush(Tema.Colore(0x0A0A0C, 0.78)),
            Child = Fila(6, new Icona { Nome = "exclamationmark.circle", Misura = 11.5, VerticalAlignment = VerticalAlignment.Top }.Colore(Icona.ColoreProperty, "Fondo"), t),
        };
        figura.Children.Add(avviso);
        var chiusa = testo == new StanzaChiusa().Message;
        DispatcherTimer.RunOnce(() =>
        {
            if (avviso is not null) figura.Children.Remove(avviso);
            avviso = null;
            if (chiusa) app.Scoperta.StanzaChiusa(stanza.Codice);
        }, TimeSpan.FromSeconds(3));
    }
}
