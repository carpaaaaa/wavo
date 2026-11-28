// Traduzione di apps/mac/Sources/App/Stato/RiproduzioneDiSistema.swift. Su Windows: i controlli multimediali
// (SystemMediaTransportControls) e i tasti sotto l'anteprima nella barra delle applicazioni, da PlayerWindows.
using Avalonia.Threading;
using PlayerModels;
#if WINDOWS
using PlayerWindows;
#endif

namespace App.Stato;

/// <summary>
/// Quello che il sistema sa di cosa suona: i controlli multimediali, i tasti della tastiera e quelli nella barra delle
/// applicazioni. Il lettore gli racconta brano, posizione e stato; i comandi che arrivano dal sistema tornano al
/// lettore. Fuori da Windows non fa niente.
/// </summary>
public sealed class RiproduzioneDiSistema : IDisposable
{
    readonly Lettore lettore;
#if WINDOWS
    string? chiave;
    readonly MediaControls? controlli;
    readonly TaskbarButtons? tasti;
#endif

    /// <param name="finestra">La finestra principale (HWND).</param>
    public RiproduzioneDiSistema(Lettore lettore, IntPtr finestra)
    {
        this.lettore = lettore;
#if WINDOWS
        if (!OperatingSystem.IsWindowsVersionAtLeast(10, 0, 10240) || finestra == IntPtr.Zero) return;
        try
        {
            controlli = new MediaControls(finestra);
            // gli eventi arrivano da un filo di Windows qualunque: si portano su quello dell'interfaccia
            controlli.CommandReceived += comando => Dispatcher.UIThread.Post(() => Esegui(comando));
            controlli.SeekRequested += secondi => Dispatcher.UIThread.Post(() => lettore.Cerca(secondi));
        }
        catch (Exception) { controlli = null; }
        try
        {
            tasti = new TaskbarButtons(finestra);
            tasti.Pressed += tasto =>
            {
                switch (tasto)
                {
                    case TaskbarButton.Previous: lettore.Indietro(); break;
                    case TaskbarButton.PlayPause: lettore.Alterna(); break;
                    case TaskbarButton.Next: lettore.Avanti(); break;
                }
            };
        }
        catch (Exception) { tasti = null; }
#endif
    }

#if WINDOWS
    /// <summary>Play e pausa agiscono solo quando cambiano lo stato; il resto va ai comandi del lettore.</summary>
    void Esegui(MediaCommand comando)
    {
        switch (comando)
        {
            case MediaCommand.Play: if (!lettore.Suonando) lettore.Alterna(); break;
            case MediaCommand.Pause or MediaCommand.Stop: if (lettore.Suonando) lettore.Alterna(); break;
            case MediaCommand.PlayPause: lettore.Alterna(); break;
            case MediaCommand.Next: lettore.Avanti(); break;
            case MediaCommand.Previous: lettore.Indietro(); break;
        }
    }
#endif

    /// <summary>Un messaggio della finestra: vero se era per i tasti della barra (e allora non va passato oltre).</summary>
    public bool ElaboraMessaggio(uint messaggio, IntPtr wParam, IntPtr lParam)
    {
#if WINDOWS
        return tasti?.ProcessMessage(messaggio, wParam, lParam) ?? false;
#else
        return false;
#endif
    }

    public void Racconta(Track? brano, double posizione, double durata, bool suona)
    {
        // nelle prove in silenzio chi lavora non deve vedere niente nei controlli di sistema
        if (lettore.PerFinta || lettore.InSilenzio) return;
#if WINDOWS
        var tutta = durata > 0 ? durata : brano?.Duration ?? 0;
        tasti?.Update(suona, canPrevious: brano is not null, canNext: brano is not null);
        if (controlli is null) return;
        if (brano is null)
        {
            chiave = null;
            _ = Prova(controlli.SetNowPlayingAsync(null));
            return;
        }
        if (brano.Key != chiave)
        {
            // la copertina la scarica Windows da sé, dall'indirizzo: solo se è https (un file:// di un amico sarebbe una
            // cartella condivisa di rete)
            chiave = brano.Key;
            _ = Prova(controlli.SetNowPlayingAsync(new NowPlaying
            {
                Title = brano.Title, Artist = brano.ArtistLine, Album = brano.Album?.Title,
                ArtworkUrl = PlayerCore.RemoteAddress.Allowed(brano.Artwork), Duration = tutta,
            }));
        }
        controlli.SetAvailable(canPrevious: true, canNext: true);
        controlli.SetPlaying(suona);
        controlli.SetTimeline(posizione, tutta);
#else
        _ = (brano, posizione, durata, suona);
#endif
    }

    static async Task Prova(Task compito)
    {
        try { await compito; } catch (Exception) { }
    }

    public void Dispose()
    {
#if WINDOWS
        controlli?.Dispose();
        tasti?.Dispose();
#endif
    }
}
