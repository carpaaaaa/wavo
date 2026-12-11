// Traduzione di apps/mac/Sources/App/Viste/VistaRadio.swift.
using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Threading;
using App.Design;
using App.Stato;
using PlayerModels;
using static App.Design.Pezzi;
using static App.Design.Ui;

namespace App.Viste;

/// <summary>
/// La radio di un brano: lui per primo, poi canzoni simili scelte dal catalogo. Si apre da «Play radio» nel menu di un
/// brano, che la fa anche partire; da qui si riascolta, si mescola, si sceglie un brano o se ne scelgono tanti.
/// </summary>
public sealed class VistaRadio : PaginaCheScorre
{
    readonly Track seme;
    /// <summary>I brani della radio: null finché arrivano, vuota se il catalogo non ha risposto.</summary>
    IReadOnlyList<Track>? brani;
    readonly SelezioneBrani selezione = new();
    /// <summary>Cresce a ogni «Try again»: una risposta vecchia non copre quella nuova.</summary>
    int giro;

    bool SuonaDaQui => brani?.Any(b => b.Key == App.Lettore.Corrente?.Key) == true;

    public VistaRadio(AppModel app, Track seme) : base(app)
    {
        this.seme = seme;
        this.Osserva(app.Lettore, Ricostruisci, nameof(Lettore.Corrente), nameof(Lettore.Suonando));
        selezione.EscDa(this);
        Chiedi();
    }

    protected override Thickness Margini => new(Tema.Margine, 14, Tema.Margine, Tema.SottoLettore);

    void Chiedi()
    {
        var questo = ++giro;
        brani = null;
        Ricostruisci();
        Lavori.Avvia(async () =>
        {
            var trovati = await App.Radio(seme);
            await Dispatcher.UIThread.InvokeAsync(() =>
            {
                if (giro != questo) return;
                brani = trovati;
                Ricostruisci();
            });
        });
    }

    protected override Control Costruisci()
    {
        var comandi = Comandi();
        comandi.Margin = new Thickness(0, 22, 0, 0);
        var elenco = Elenco();
        elenco.Margin = new Thickness(0, 14, 0, 0);
        return Pila(0, Intestazione(), comandi, elenco);
    }

    Control Intestazione()
    {
        var artista = seme.Artists.FirstOrDefault()?.Id;
        var nome = Premi(Testo(seme.ArtistLine, 15, Peso.Semi), () => { if (artista is not null) App.Vai(Pagina.Artista(artista)); }, $"Go to {seme.ArtistLine}");
        nome.HorizontalAlignment = HorizontalAlignment.Left;
        nome.Margin = new Thickness(0, 6, 0, 0);
        nome.IsEnabled = artista is not null;
        var detto = Testo("Starts with this song, then plays songs like it", 13, Peso.Regolare, "Inchiostro2");
        detto.Margin = new Thickness(0, 8, 0, 0);
        return Pezzi.Intestazione("Song radio", seme.Title, new Copertina(App.Rete, seme.Artwork?.Ridotta(500), 14, pixel: 500), nome, detto);
    }

    Control Comandi()
    {
        var pronti = brani ?? [];
        var suonaDaQui = SuonaDaQui;
        var ascolta = PulsanteAscolta(suonaDaQui && App.Lettore.Suonando, () => { if (suonaDaQui) App.Lettore.Alterna(); else App.Scaffale.Suona(pronti); });
        ascolta.Margin = new Thickness(0, 0, 8, 0);
        var fila = Fila(4, ascolta, new PulsanteIcona("shuffle", "Shuffle", () => App.Scaffale.Suona(pronti, casuale: true), 15, 36));
        foreach (var c in fila.Children) c.VerticalAlignment = VerticalAlignment.Center;
        fila.IsEnabled = pronti.Count > 0;
        fila.Opacity = pronti.Count > 0 ? 1 : 0.4;
        return fila;
    }

    Control Elenco()
    {
        if (brani is { Count: 0 })
        {
            var t = Testo("Couldn't find songs like this one right now", 13, Peso.Regolare, "Inchiostro2");
            t.HorizontalAlignment = HorizontalAlignment.Center;
            var pila = Pila(14, t, new Pillola("Try again", Chiedi, quieta: true));
            pila.Margin = new Thickness(0, 60, 0, 0);
            return pila;
        }
        if (brani is { } lista)
        {
            selezione.Elenco = lista.Select(b => new SelezioneBrani.Voce(b.Key, b)).ToList();
            return RigaBrano.Colonna(lista.Select((b, i) => (Control)new RigaBrano(App, b, lista, i + 1, selezione: selezione)));
        }
        return RigaBrano.Colonna(Enumerable.Range(0, 8).Select(_ => RigaInArrivo.Nuova()));
    }
}
