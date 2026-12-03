// Nella barra del lettore, accanto ai tasti di destra: con chi sto ascoltando («Listening along with Ada», con «Stop»),
// oppure chi sta ascoltando me («3 listening» con le foto; un clic apre l'elenco «Listening to you»). Piatto e quieto:
// niente pallini che pulsano.
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Layout;
using Avalonia.Threading;
using App.Design;
using App.Stato;
using static App.Design.Ui;

namespace App.Viste;

public sealed class RigaAscoltoInsieme : UserControl
{
    readonly AppModel app;
    DispatcherTimer? spegniAvviso;

    public RigaAscoltoInsieme(AppModel app)
    {
        this.app = app;
        VerticalAlignment = VerticalAlignment.Center;
        this.Osserva(app.Ascolto, Disegna, nameof(AscoltoInsieme.Chi), nameof(AscoltoInsieme.Avviso));
        this.Osserva(app, Disegna, nameof(AppModel.Ascoltatori));
        Disegna();
    }

    void Disegna()
    {
        var ascolto = app.Ascolto;
        if (ascolto.Chi is { } chi) Content = Seguo(chi);
        else if (ascolto.Avviso is { } avviso) Content = Avviso(avviso);
        else if (app.Ascoltatori.Quanti > 0) Content = MiAscoltano(app.Ascoltatori);
        else Content = null;
        IsVisible = Content is not null;
    }

    /// <summary>«Listening along with Ada» e la crocetta per smettere.</summary>
    Control Seguo(Persona chi)
    {
        var testo = Testo($"Listening along with {chi.Nome}", 12, Peso.Semi, "Inchiostro2");
        testo.VerticalAlignment = VerticalAlignment.Center;
        testo.MaxWidth = 200;
        testo.TextTrimming = Avalonia.Media.TextTrimming.CharacterEllipsis;
        var ferma = new PulsanteIcona("xmark", "Stop listening", app.Ascolto.Ferma, 11) { VerticalAlignment = VerticalAlignment.Center };
        var fila = Fila(6, new Avatar(app.Rete, chi.Foto, chi.Nome, 20, chi.Colore) { VerticalAlignment = VerticalAlignment.Center }, testo, ferma);
        // la capsula è alta 28 e la foto sta a 4 dal bordo: raggio 14 fuori, 10 per la foto (che è tonda: 20 di lato)
        return new Border { Height = 28, CornerRadius = new CornerRadius(14), Padding = new Thickness(4, 0, 2, 0), Child = fila }.Fondo("Velo8");
    }

    /// <summary>La frase di fine sessione («{nome} stopped sharing…»): resta qualche secondo, poi sparisce da solo.</summary>
    Control Avviso(string avviso)
    {
        spegniAvviso?.Stop();
        spegniAvviso = new DispatcherTimer(TimeSpan.FromSeconds(5), DispatcherPriority.Background, (_, _) =>
        {
            spegniAvviso?.Stop();
            spegniAvviso = null;
            app.Ascolto.Avviso = null;
        });
        spegniAvviso.Start();
        var testo = Testo(avviso, 12, Peso.Semi, "Inchiostro2");
        testo.VerticalAlignment = VerticalAlignment.Center;
        return new Border { Height = 28, CornerRadius = new CornerRadius(14), Padding = new Thickness(12, 0), Child = testo }.Fondo("Velo8");
    }

    /// <summary>Fino a tre foto sovrapposte e «N listening»; un clic apre chi sono.</summary>
    Control MiAscoltano(Ascoltatori chi)
    {
        var foto = new Panel { Height = 20, VerticalAlignment = VerticalAlignment.Center };
        var prime = chi.Persone.Take(3).ToList();
        foto.Width = prime.Count == 0 ? 0 : 20 + (prime.Count - 1) * 12;
        for (var i = 0; i < prime.Count; i++)
            foto.Children.Add(new Avatar(app.Rete, prime[i].Foto, prime[i].Nome, 20, prime[i].Colore) { HorizontalAlignment = HorizontalAlignment.Left, Margin = new Thickness(i * 12, 0, 0, 0) });
        var testo = Testo($"{chi.Quanti} listening", 12, Peso.Semi, "Inchiostro2");
        testo.VerticalAlignment = VerticalAlignment.Center;
        var fila = Fila(6, foto, testo);
        var capsula = new Border { Height = 28, CornerRadius = new CornerRadius(14), Padding = new Thickness(4, 0, 10, 0), Child = fila }.Fondo("Velo8");
        Button? b = null;
        b = Premi(capsula, () => Elenco(chi).ShowAt(b!), $"{chi.Quanti} listening to you");
        return b;
    }

    Flyout Elenco(Ascoltatori chi)
    {
        var righe = Pila(8, Testo("Listening to you", 13, Peso.Grassetto));
        foreach (var p in chi.Persone)
        {
            var nome = Testo(p.Nome, 13, Peso.Semi);
            nome.VerticalAlignment = VerticalAlignment.Center;
            var riga = Fila(8, new Avatar(app.Rete, p.Foto, p.Nome, 26, p.Colore), nome);
            righe.Children.Add(Premi(riga, () => app.Vai(Pagina.Persona(p.Handle)), $"{p.Nome}, @{p.Handle}"));
        }
        if (chi.Quanti > chi.Persone.Count) righe.Children.Add(Testo($"and {chi.Quanti - chi.Persone.Count} more", 12, Peso.Medio, "Inchiostro2"));
        righe.Width = 220;
        return new Flyout { Content = righe, Placement = PlacementMode.Top };
    }
}
