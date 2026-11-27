using Avalonia;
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

    public override void OnFrameworkInitializationCompleted()
    {
        if (ApplicationLifetime is IClassicDesktopStyleApplicationLifetime desktop)
        {
            var modello = new AppModel();
            modello.Aspetto.Applica(this);
            desktop.MainWindow = new Viste.Finestra(modello);
            // il mondo di prova finché non ci sono i servizi veri
            Lavori.Avvia(() => Dimostrazione.Carica(modello));
        }
        base.OnFrameworkInitializationCompleted();
    }
}
