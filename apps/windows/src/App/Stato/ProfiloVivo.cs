// Traduzione di apps/mac/Sources/App/Stato/ProfiloVivo.swift.
// Il profilo vivo: la nota veloce di 24 ore, cosa ascolta una persona e la stanza che ospita. Tutto in un pezzo solo
// (Vivo) che sta su Profilo e AmicoInAscolto, così le viste lo leggono sempre allo stesso modo e i servizi lo riempiono
// in un punto. Lo stato scritto con l'emoji sul Mac non si mostra più: qui non c'è.
using PlayerCloud;
using PlayerModels;

namespace App.Stato;

/// <summary>La nota veloce sopra la foto: dura 24 ore e la vedono gli amici.</summary>
public sealed record NotaVeloce(string Testo, DateTimeOffset? Scade = null)
{
    public const int Massimo = 60;

    public bool Attiva(DateTimeOffset? ora = null) =>
        Testo.Trim().Length > 0 && (Scade is not { } scade || scade > (ora ?? DateTimeOffset.Now));
}

/// <summary>Cosa ascolta una persona, con quanto serve per muovere la barra senza richiamare il server: dov'era e quando l'ha detto.</summary>
/// <param name="Posizione">Dov'era, in secondi, all'istante <paramref name="Aggiornato"/>.</param>
public sealed record AscoltoVivo(Track Brano, bool Suona, double Posizione, DateTimeOffset Aggiornato)
{
    public double Durata => Brano.Duration ?? 0;

    /// <summary>Dov'è arrivato adesso: la posizione di allora più il tempo passato, solo se suona, mai oltre la fine.</summary>
    public double PosizioneOra(DateTimeOffset? ora = null)
    {
        if (!Suona) return Posizione;
        var avanti = Math.Max(0, ((ora ?? DateTimeOffset.Now) - Aggiornato).TotalSeconds);
        var tanto = Posizione + avanti;
        return Durata > 0 ? Math.Min(tanto, Durata) : tanto;
    }

    /// <summary>Arrivato in fondo al brano: da lì in poi non c'è più niente da muovere (si aspetta il prossimo controllo).</summary>
    public bool Finito(DateTimeOffset? ora = null) => Suona && Durata > 0 && PosizioneOra(ora) >= Durata;

    /// <summary>Cosa dire sopra il brano: «Listening now», «Paused» o, se è passato tanto, «Last played» col quando.</summary>
    public string Etichetta(DateTimeOffset? ora = null)
    {
        if (Suona) return "Listening now";
        var adesso = ora ?? DateTimeOffset.Now;
        if (adesso - Aggiornato < TimeSpan.FromMinutes(30)) return "Paused";
        return "Last played " + TempoRelativo.Fa(Aggiornato, adesso);
    }
}

/// <summary>Tutto il «vivo» di una persona.</summary>
public sealed record Vivo
{
    public NotaVeloce? Nota { get; init; }
    /// <summary>Cosa ascolta, se lo condivide (per gli amici).</summary>
    public AscoltoVivo? Ascolto { get; init; }
    /// <summary>Il codice della stanza che ospita adesso, se ne ospita una (per gli amici che condividono).</summary>
    public string? Stanza { get; init; }
    /// <summary>
    /// Solo sul mio profilo: vero se condivido quello che ascolto (condivisione accesa e niente sessione privata). Se no
    /// la scheda dell'ascolto non compare nemmeno per me: quello che non vedono gli altri non lo mostro come «live».
    /// </summary>
    public bool Condivide { get; init; } = true;

    /// <summary>La nota di adesso: nulla se non c'è o è scaduta.</summary>
    public NotaVeloce? NotaAttiva(DateTimeOffset? ora = null) => Nota is { } nota && nota.Attiva(ora) ? nota : null;
}

/// <summary>
/// Quanto tempo fa, in inglese americano e per esteso, come <c>RelativeDateTimeFormatter</c> del Mac con
/// <c>unitsStyle = .full</c>: «7 hours ago», «1 day ago», «2 weeks ago». Conta solo l'unità più grande, senza arrotondare.
/// </summary>
public static class TempoRelativo
{
    public static string Fa(DateTimeOffset quando, DateTimeOffset ora)
    {
        var futuro = ora < quando;
        var (da, a) = futuro ? (ora.LocalDateTime, quando.LocalDateTime) : (quando.LocalDateTime, ora.LocalDateTime);
        // mesi e anni sul calendario, come fa il Mac; il resto dal tempo passato
        var mesi = (a.Year - da.Year) * 12 + a.Month - da.Month;
        if (mesi > 0 && da.AddMonths(mesi) > a) mesi--;
        var passato = a - da;
        var (n, unita) = mesi >= 12 ? (mesi / 12, "year")
            : mesi >= 1 ? (mesi, "month")
            : passato.TotalDays >= 7 ? ((int)passato.TotalDays / 7, "week")
            : passato.TotalDays >= 1 ? ((int)passato.TotalDays, "day")
            : passato.TotalHours >= 1 ? ((int)passato.TotalHours, "hour")
            : passato.TotalMinutes >= 1 ? ((int)passato.TotalMinutes, "minute")
            : ((int)passato.TotalSeconds, "second");
        var parole = $"{n} {unita}{(n == 1 ? "" : "s")}";
        return futuro ? "in " + parole : parole + " ago";
    }
}

// MARK: - Dal server

public static partial class Converti
{
    public static NotaVeloce? Nota(ProfileNote? n) => n is { } nota && nota.IsActive() ? new NotaVeloce(nota.Text, nota.ExpiresAt?.Date) : null;

    public static AscoltoVivo? Ascolto(NowPlaying? a) => a is null ? null : new AscoltoVivo(a.Track, a.Playing, a.PositionMs / 1000.0, a.UpdatedAt.Date);

    public static Vivo Vivo(ProfileNote? note, NowPlaying? ascolto = null, JamHint? stanza = null) =>
        new() { Nota = Nota(note), Ascolto = Ascolto(ascolto), Stanza = stanza?.Code };

    public static Vivo Vivo(ActivityEntry voce) => Vivo(voce.Note, voce.NowPlaying);
}

// MARK: - Il profilo aperto segue gli amici che ascoltano

public static class ProfiloVivoEstensioni
{
    /// <summary>
    /// Il profilo di un amico che sta aperto si rinfresca col controllo periodico già in corso (<c>AppModel.Amici</c>):
    /// nessuna richiesta in più. Se l'amico non compare più fra chi ascolta ha smesso di condividere: l'ascolto sparisce.
    /// La stanza non arriva con quelle voci: resta quella del profilo.
    /// </summary>
    public static Profilo Aggiorna(this Profilo profilo, IReadOnlyList<AmicoInAscolto> amici)
    {
        if (profilo.Amicizia != StatoAmicizia.Amico) return profilo;
        var suo = amici.FirstOrDefault(a => a.Id == profilo.Id);
        var vivo = profilo.Vivo with { Ascolto = suo?.Vivo.Ascolto };
        // la nota arriva con le stesse voci; se la voce non c'è si tiene quella che c'era
        if (suo is not null) vivo = vivo with { Nota = suo.Vivo.Nota };
        return profilo with { Vivo = vivo, Ascolta = suo?.Brano, Suona = suo?.Suona ?? false };
    }
}
