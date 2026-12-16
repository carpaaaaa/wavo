// Traduzione di apps/mac/Sources/App/Viste/VistaStazioni.swift.
using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using App.Design;
using App.Stato;
using static App.Design.Pezzi;
using static App.Design.Ui;

namespace App.Viste;

/// <summary>
/// La pagina Radio («Su misura», tavola del 13 dic): in cima «Your station», la radio dei miei artisti, su un mosaico di
/// copertine; sotto i mood e le stazioni di genere, prima quelle più vicine ai miei gusti. Una tessera premuta fa partire
/// la stazione. Si apre dal binario.
/// </summary>
public sealed class VistaStazioni : PaginaCheScorre
{
    Stazioni Stazioni => App.Stazioni;

    public VistaStazioni(AppModel app) : base(app)
    {
        this.Osserva(app.Stazioni, Ricostruisci, nameof(Stato.Stazioni.Versione));
        this.Osserva(app.Lettore, Ricostruisci, nameof(Lettore.Corrente));
        if (app.Servizi.Jam is System.ComponentModel.INotifyPropertyChanged jam) this.Osserva(jam, Ricostruisci, nameof(IServizioJam.Stato));
        Lavori.Avvia(() => app.Stazioni.Prepara(app));
        Ricostruisci();
    }

    protected override Thickness Margini => new(Tema.Margine, 14, Tema.Margine, Tema.SottoLettore);

    protected override Control Costruisci()
    {
        var eroe = Eroe();
        eroe.Margin = new Thickness(0, 18, 0, 0);
        return Pila(0, Testo("Radio", 34, Peso.Extra, stretto: -0.03), eroe,
                    Gruppo("Moods for you", Stazioni.MoodVisibili.ToList()), Gruppo("More stations", Stazioni.GeneriVisibili.ToList()));
    }

    /// <summary>
    /// Quante tessere in una fila: quante ce ne stanno (mai più strette di 150), ma scelte così che le file siano piene
    /// (sei mood stanno in una fila da sei o in due da tre, mai cinque e una da sola).
    /// </summary>
    int Colonne(int quante)
    {
        var massimo = Math.Max(2, Griglia.Colonne(Largo, 150, 12));
        for (var c = massimo; c >= 2; c--) if (quante % c == 0) return c;
        return massimo;
    }

    Control? Gruppo(string titolo, IReadOnlyList<Stazione> elenco)
    {
        if (elenco.Count == 0) return null;
        var griglia = new GrigliaSchede { Colonne = Colonne(elenco.Count), Spazio = 12, SpazioRighe = 12 };
        foreach (var s in elenco) griglia.Children.Add(new TesseraStazione(App, s));
        var pila = Pila(12, Testo(titolo, 21, Peso.Extra, stretto: -0.02), griglia);
        pila.Margin = new Thickness(0, 30, 0, 0);
        return pila;
    }

    /// <summary>«Your station»: le copertine in due file, scurite, con il nome, i tre artisti da cui nasce e Play.</summary>
    Control Eroe()
    {
        var copertine = Stazioni.CopertineTua;
        var colonne = Largo > 600 ? 4 : 2;
        var mosaico = new Grid
        {
            ColumnDefinitions = new ColumnDefinitions(string.Join(",", Enumerable.Repeat("*", colonne))),
            RowDefinitions = new RowDefinitions("*,*"),
        };
        mosaico.Children.Add(new Border { Background = new SolidColorBrush(Tema.Colore(0x2A2928)), [Grid.ColumnSpanProperty] = colonne, [Grid.RowSpanProperty] = 2 });
        if (copertine.Count > 0)
            for (var i = 0; i < colonne * 2; i++)
            {
                var c = new Copertina(App.Rete, copertine[i % copertine.Count].Ridotta(500), 0, pixel: 500);
                Grid.SetColumn(c, i % colonne);
                Grid.SetRow(c, i / colonne);
                mosaico.Children.Add(c);
            }

        var suona = Stazioni.Suona(Stato.Stazioni.TuaId, App);
        var nome = Testo("Your station", 28, Peso.Extra, stretto: -0.02);
        var artisti = Testo(string.Join(", ", Stazioni.ArtistiTua), 14, Peso.Regolare);
        artisti.Foreground = new SolidColorBrush(Tema.Colore(0xFFFFFF, 0.78));
        nome.Foreground = Brushes.White;
        var scritta = Testo(suona ? "Playing" : "Play", 15, Peso.Grassetto, "SopraAccento");
        scritta.VerticalAlignment = VerticalAlignment.Center;
        var segno = new Icona { Nome = suona ? "speaker.wave.2" : "play.fill", Misura = 14, VerticalAlignment = VerticalAlignment.Center }
            .Colore(Icona.ColoreProperty, "SopraAccento");
        var pillola = new Border
        {
            Height = 44, Padding = new Thickness(22, 0), CornerRadius = new CornerRadius(22), Margin = new Thickness(0, 12, 0, 0),
            HorizontalAlignment = HorizontalAlignment.Center, Child = Fila(8, segno, scritta),
            Opacity = Stazioni.Tua.Count > 0 ? 1 : 0.5,
        }.Fondo("Accento");
        foreach (var t in new[] { nome, artisti }) { t.HorizontalAlignment = HorizontalAlignment.Center; t.TextAlignment = TextAlignment.Center; }
        var testo = Pila(6, nome, artisti, pillola);
        testo.HorizontalAlignment = HorizontalAlignment.Center;
        testo.VerticalAlignment = VerticalAlignment.Center;
        testo.Margin = new Thickness(24, 0);

        var figura = new Panel();
        figura.Children.Add(mosaico);
        figura.Children.Add(new Border { Background = new SolidColorBrush(Tema.Colore(0x0C0C0C, 0.58)) });
        figura.Children.Add(testo);
        var riquadro = new Border { Height = 214, CornerRadius = new CornerRadius(24), ClipToBounds = true, Child = figura };
        var pulsante = Premi(riquadro, () => Stazioni.SuonaTua(App), "Your station");
        pulsante.HorizontalContentAlignment = HorizontalAlignment.Stretch;
        pulsante.IsEnabled = Stazioni.Tua.Count > 0 && Stazioni.Disponibile(App);
        return pulsante;
    }
}

/// <summary>Una stazione: la copertina di un suo brano sfocata, il nome al centro e due artisti.</summary>
public sealed class TesseraStazione : Button
{
    public TesseraStazione(AppModel app, Stazione stazione)
    {
        var stazioni = app.Stazioni;
        var artisti = stazioni.Artisti(stazione);
        var suona = stazioni.Suona(stazione.Id, app);

        // finché la copertina non arriva, un fondo scuro: il testo bianco si legge anche col tema chiaro
        var figura = new Panel { Background = new SolidColorBrush(Tema.Colore(0x2A2928)) };
        if (stazioni.Copertina(stazione) is { } url)
        {
            // la sfocatura si calcola una volta e resta in memoria come immagine
            var sfocata = new Panel { IsHitTestVisible = false, CacheMode = new BitmapCache() };
            sfocata.Children.Add(new Copertina(app.Rete, url.Ridotta(250), 0, pixel: 250)
            {
                RenderTransform = new ScaleTransform(1.4, 1.4), Effect = new BlurEffect { Radius = 32 },
            });
            figura.Children.Add(sfocata);
        }
        // un velo un po' più scuro della tavola (0,3): sulle copertine chiare il bianco si perdeva
        figura.Children.Add(new Border { Background = new SolidColorBrush(Tema.Colore(0x0A0A0A, 0.38)) });

        var nome = Testo(stazione.Nome, 19, Peso.Extra, stretto: -0.01);
        nome.Foreground = Brushes.White;
        nome.VerticalAlignment = VerticalAlignment.Center;
        Control titolo = suona
            ? Fila(6, new Icona { Nome = "speaker.wave.2", Misura = 13, VerticalAlignment = VerticalAlignment.Center }.Colore(Icona.ColoreProperty, "Fondo"), nome)
            : nome;
        titolo.HorizontalAlignment = HorizontalAlignment.Center;
        var sotto = Testo(string.Join(", ", artisti), 12, Peso.Regolare);
        sotto.Foreground = new SolidColorBrush(Tema.Colore(0xFFFFFF, 0.8));
        sotto.HorizontalAlignment = HorizontalAlignment.Center;
        sotto.Opacity = artisti.Count == 0 ? 0 : 1;
        var testo = Pila(4, titolo, sotto);
        testo.HorizontalAlignment = HorizontalAlignment.Center;
        testo.VerticalAlignment = VerticalAlignment.Center;
        testo.Margin = new Thickness(12, 0);
        figura.Children.Add(testo);

        Content = new Border { Height = 132, CornerRadius = new CornerRadius(20), ClipToBounds = true, Child = figura };
        HorizontalContentAlignment = HorizontalAlignment.Stretch;
        VerticalAlignment = VerticalAlignment.Top;
        var disponibile = stazioni.Disponibile(app);
        IsEnabled = disponibile;
        Opacity = disponibile ? 1 : 0.45;
        Click += (_, _) => stazioni.Suona(stazione, app);
        ToolTip.SetTip(this, artisti.Count > 0 ? $"{stazione.Nome}: {string.Join(", ", artisti)}" : stazione.Nome);
        Avalonia.Automation.AutomationProperties.SetName(this, $"{stazione.Nome} radio{(suona ? ", playing" : "")}. Play");
    }
}
