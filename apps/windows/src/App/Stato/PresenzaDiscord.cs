// La parte di apps/mac/Sources/App/Stato/PresenzaDiscord.swift che sta nell'app: la scelta ricordata e lo stato da
// mostrare. Il canale con Discord (cornici, named pipe, ritmo degli aggiornamenti) è PlayerWindows.DiscordPresence.
using Avalonia.Threading;
using PlayerModels;
#if WINDOWS
using PlayerWindows.Discord;
#endif

namespace App.Stato;

/// <summary>«Sta ascoltando» su Discord: l'app la accende dalle impostazioni e le dice cosa suona. Fuori da Windows non c'è.</summary>
public sealed class PresenzaDiscord : Osservabile
{
    public enum StatoPresenza
    {
        Spenta,
        /// <summary>Manca l'applicazione Discord dell'app: non c'è niente da collegare.</summary>
        NonConfigurata,
        DiscordChiuso,
        Collegata,
    }

    public static PresenzaDiscord Comune { get; } = new();

    StatoPresenza stato;
    bool attiva;
    /// <summary>Vero dopo <see cref="Avvia"/>: prima (nelle prove) la scelta si tiene ma Discord non si chiama.</summary>
    bool avviata;
#if WINDOWS
    DiscordPresence? canale;
#endif

    PresenzaDiscord()
    {
        // senza applicazione Discord non c'è niente da collegare: lo si dice subito, acceso o spento che sia
        if (string.IsNullOrEmpty(Marchio.DiscordClientId)) stato = StatoPresenza.NonConfigurata;
    }

    public StatoPresenza Stato { get => stato; private set => Imposta(ref stato, value); }

    /// <summary>Accesa o spenta, ricordata fra un avvio e l'altro.</summary>
    public bool Attiva
    {
        get => attiva;
        set
        {
            if (!Imposta(ref attiva, value)) return;
            Preferenze.Imposta("discordPresenza", value);
            Applica();
        }
    }

    /// <summary>All'avvio dell'app: la scelta di prima.</summary>
    public void Avvia()
    {
        avviata = true;
        attiva = Preferenze.Vero("discordPresenza") ?? false;
        Avvisa(nameof(Attiva));
        Applica();
    }

    void Applica()
    {
        if (!avviata) return;
#if WINDOWS
        if (!OperatingSystem.IsWindows()) return;
        if (attiva && canale is null && !string.IsNullOrEmpty(Marchio.DiscordClientId))
        {
            canale = new DiscordPresence(Marchio.DiscordClientId, new NamedPipeDiscordConnector());
            canale.StateChanged += nuovo => Dispatcher.UIThread.Post(() => Stato = nuovo switch
            {
                DiscordPresence.PresenceState.NotConfigured => StatoPresenza.NonConfigurata,
                DiscordPresence.PresenceState.DiscordClosed => StatoPresenza.DiscordChiuso,
                DiscordPresence.PresenceState.Connected => StatoPresenza.Collegata,
                _ => StatoPresenza.Spenta,
            });
        }
        if (canale is not null) canale.Active = attiva;
#endif
        if (!attiva && Stato != StatoPresenza.NonConfigurata) Stato = StatoPresenza.Spenta;
    }

    /// <summary>Il lettore dice cosa suona. In pausa, o senza brano, su Discord non resta niente.</summary>
    public void Aggiorna(Track? brano, double posizione, double durata, bool suona)
    {
#if WINDOWS
        canale?.Update(brano, posizione, durata, suona);
#else
        _ = (brano, posizione, durata, suona);
#endif
    }
}
