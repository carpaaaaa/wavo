// Traduzione di apps/mac/Sources/App/Viste/VistaSceltaHandle.swift.
using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Threading;
using App.Design;
using App.Stato;
using static App.Design.PezziSociali;
using static App.Design.Ui;

namespace App.Viste;

/// <summary>
/// Il primo passo di chi entra con Google o con Discord: scegliere il proprio @nome. Il server ne dà uno provvisorio e
/// casuale, che non dice niente della persona; finché non ne sceglie uno vero l'app mostra solo questa pagina (si può
/// solo uscire). La scelta non conta fra i cambi del @nome.
/// </summary>
public sealed class VistaSceltaHandle : UserControl
{
    readonly AppModel app;
    readonly StackPanel colonna = new() { Width = 320, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Top };
    readonly Decorator stato = new() { Margin = new Thickness(14, 0) };
    readonly Decorator sotto = new();
    string handle = "";
    EsitoHandle? esito;
    string? errore;
    bool attesa;
    CancellationTokenSource? annulla;

    public VistaSceltaHandle(AppModel app)
    {
        this.app = app;
        Content = new Panel { Children = { colonna } };
        this.Fondo("Fondo");
        var titolo = Testo("Choose your @name", 20, Peso.Grassetto, stretto: -0.02);
        var spiega = Testo("It's how friends find you and how you appear in jams. You can change it later.", 13, Peso.Medio, "Inchiostro2", righe: 3);
        spiega.TextAlignment = Avalonia.Media.TextAlignment.Center;
        titolo.HorizontalAlignment = spiega.HorizontalAlignment = HorizontalAlignment.Center;
        var testa = Pila(6, titolo, spiega);
        testa.Margin = new Thickness(0, 0, 0, 22);
        var campo = new Campo("name", "", t =>
        {
            // sempre minuscolo e senza spazi né chiocciola: lo si sistema mentre si scrive
            handle = new string(t.ToLowerInvariant().Where(c => !char.IsWhiteSpace(c) && c != '@').ToArray());
            errore = null;
            Controlla();
        }, prefisso: "@", altezza: 40, invio: Scegli);
        colonna.Children.Add(VistaAccesso.Nome());
        colonna.Children.Add(testa);
        colonna.Children.Add(Pila(10, Pila(6, campo, stato), sotto));
        Disegna();
    }

    protected override void OnSizeChanged(SizeChangedEventArgs e)
    {
        base.OnSizeChanged(e);
        colonna.Margin = new Thickness(0, Math.Max(72, e.NewSize.Height * 0.19), 0, 0);
    }

    void Disegna()
    {
        stato.Child = VistaAccesso.StatoDelNome(handle, esito);
        var pila = Pila(10);
        if (errore is not null) pila.Children.Add(RigaAvviso(errore).Margine(14, 0, 14, 0));
        var libero = esito?.Tipo == EsitoHandleTipo.Libero;
        var continua = new PillolaLarga("Continue", Scegli, attesa: attesa) { Margin = new Thickness(0, 6, 0, 0), Opacity = libero || attesa ? 1 : 0.5 };
        continua.IsEnabled = libero && !attesa;
        pila.Children.Add(continua);
        var esci = PulsanteParole("Sign out", () => Lavori.Avvia(() => app.Servizi.Account.Esci()));
        esci.HorizontalAlignment = HorizontalAlignment.Center;
        esci.Margin = new Thickness(0, 8, 0, 0);
        pila.Children.Add(esci);
        sotto.Child = pila;
    }

    void Controlla()
    {
        esito = null;
        Disegna();
        annulla?.Cancel();
        if (handle.Length == 0) return;
        var mio = annulla = new CancellationTokenSource();
        var cercato = handle;
        Lavori.Avvia(async () =>
        {
            // si aspetta che la scrittura si fermi
            await Task.Delay(280, mio.Token);
            // il provvisorio dato dal server non vale come scelta: va scritto un nome proprio
            var risposta = cercato == app.Servizi.Account.Account?.Handle
                ? new EsitoHandle(EsitoHandleTipo.NonValido, "Pick a name of your own")
                : await app.Servizi.Account.HandleLibero(cercato);
            if (mio.IsCancellationRequested) return;
            await Dispatcher.UIThread.InvokeAsync(() => { esito = risposta; Disegna(); });
        });
    }

    void Scegli()
    {
        if (esito?.Tipo != EsitoHandleTipo.Libero || attesa) return;
        attesa = true;
        errore = null;
        Disegna();
        var scelto = handle;
        Lavori.Avvia(async () =>
        {
            try { await app.Servizi.Account.ScegliHandle(scelto); }
            catch (Exception e) { errore = e.Message; }
            attesa = false;
            await Dispatcher.UIThread.InvokeAsync(Disegna);
        });
    }
}
