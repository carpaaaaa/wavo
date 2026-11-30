using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.ApplicationLifetimes;
using Avalonia.Markup.Xaml;
using App.Design;
using App.Stato;

namespace App;

public partial class App : Application
{
    public override void Initialize()
    {
        AvaloniaXamlLoader.Load(this);
        Tema.Registra(Resources);
        new Aspetto().Applica(this);
    }

    /// <summary>
    /// Solo l'app vera passa di qui (le prove senza finestre non hanno questo ciclo di vita): si accendono i pezzi veri,
    /// poi si apre la finestra, che trova già i servizi veri; aperta, le si legano i controlli di sistema. Poi, come sul
    /// Mac: col server le classifiche per la Home, il controllo del server e la sessione salvata; con
    /// <c>DATI_PROVA=1</c> il mondo di prova.
    /// </summary>
    public override void OnFrameworkInitializationCompleted()
    {
        if (ApplicationLifetime is IClassicDesktopStyleApplicationLifetime desktop)
        {
            var modello = new AppModel();
            modello.Accendi();
            modello.Aspetto.Applica(this);
            var finestra = new Viste.Finestra(modello);
            desktop.MainWindow = finestra;
            // un'altra copia ha provato a partire: questa viene davanti, anche se era ridotta a icona
            Program.Istanza?.QuandoChiamata(() => Avalonia.Threading.Dispatcher.UIThread.Post(() =>
            {
                if (finestra.WindowState == WindowState.Minimized) finestra.WindowState = WindowState.Normal;
                finestra.Show();
                finestra.Activate();
            }));
            finestra.Opened += (_, _) => Accendi(modello, finestra);
            desktop.Exit += (_, _) =>
            {
                modello.Cronologia.ScriviSubito(attendi: true);
                modello.Sistema?.Dispose();
            };
        }
        base.OnFrameworkInitializationCompleted();
    }

    static void Accendi(AppModel modello, Window finestra)
    {
        if (modello.Sistema is not null) return;
        modello.CollegaFinestra(finestra.TryGetPlatformHandle()?.Handle ?? IntPtr.Zero);
        // i messaggi della finestra: i tasti sotto l'anteprima nella barra delle applicazioni
        if (OperatingSystem.IsWindows())
        {
            Win32Properties.AddWndProcHookCallback(finestra, (IntPtr _, uint messaggio, IntPtr wParam, IntPtr lParam, ref bool gestito) =>
            {
                if (modello.Sistema?.ElaboraMessaggio(messaggio, wParam, lParam) == true) gestito = true;
                return IntPtr.Zero;
            });
        }
        // il giro degli amici chiede al server solo con l'app davanti; tornando all'app si controlla subito
        Server.AppDavanti = () => finestra.IsActive;
        Server.Comune.PortaDavanti = finestra.Activate;
        finestra.Activated += (_, _) => { if (Server.Scelto) Server.Comune.AppTornataDavanti(); };
        Lavori.Avvia(() => Server.Scelto ? Server.Comune.Avvia(modello) : Dimostrazione.Carica(modello));
        // gli aggiornamenti (solo l'app installata dal Setup): «Restart to update» chiude l'app come la chiude chi la usa,
        // con la cronologia salvata (desktop.Exit qui sopra), poi l'installatore aggiorna e la riapre
        Aggiornamenti.Avvia(() => (Current?.ApplicationLifetime as IClassicDesktopStyleApplicationLifetime)?.Shutdown());
    }
}
