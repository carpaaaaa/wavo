// Traduzione di apps/mac/Sources/App/Stato/Portachiavi.swift. Sul Mac il token sta nel Portachiavi; su Windows nella
// Gestione credenziali (PlayerWindows.CredentialStore). Sulla build di sviluppo per il Mac resta in memoria.
using PlayerCloud;

namespace App.Stato;

/// <summary>Dove resta il token della sessione fra un avvio e l'altro.</summary>
public static class Portachiavi
{
    /// <summary>Il deposito di questo sistema: la Gestione credenziali su Windows, la memoria altrove.</summary>
    public static ISessionStore Deposito()
    {
        // le prove con una cartella dati loro (PROVA_CARTELLA) non toccano mai la sessione vera: la credenziale di Windows
        // è una sola per tutti i server, e un accesso di prova (anche a un server locale) l'avrebbe sovrascritta
        // (PROVA_SESSIONE: una sessione già aperta da dare a quella prova, per esempio su un server locale)
        if (Environment.GetEnvironmentVariable("PROVA_CARTELLA") is { Length: > 0 })
            return new InMemorySessionStore(Environment.GetEnvironmentVariable("PROVA_SESSIONE") is { Length: > 0 } s ? s : null);
#if WINDOWS
        return new CredenzialiWindows();
#else
        return new InMemorySessionStore();
#endif
    }
}

#if WINDOWS
/// <summary>
/// Il token della sessione nella Gestione credenziali: una credenziale generica che ha per servizio l'identificativo
/// dell'app e per conto «sessione». Un errore di Windows in lettura vale come «nessuna sessione».
/// </summary>
public sealed class CredenzialiWindows(string servizio = Marchio.Identificativo, string conto = "sessione") : ISessionStore
{
    readonly PlayerWindows.CredentialStore deposito = new(servizio, conto, $"{Marchio.Nome} session");

    public string? Load()
    {
        try { return deposito.Load(); }
        catch (Exception) { return null; }
    }

    public void Save(string token) => deposito.Save(token);

    public void Clear() => deposito.Clear();
}
#endif

/// <summary>
/// Il token non si è potuto salvare (su Windows la Gestione credenziali ha detto di no): la sessione appena aperta sul
/// server non resterebbe, quindi l'accesso non si considera fatto. Il testo è già quello da mostrare.
/// </summary>
public sealed class DepositoNonScritto(Exception causa) : Exception("Windows couldn't save your sign-in. Try again, or restart the app.", causa);

/// <summary>
/// Il deposito del sistema con gli errori detti in chiaro: un salvataggio che non va diventa <see cref="DepositoNonScritto"/>
/// e finisce nel diario dell'accesso, invece di un errore generico.
/// </summary>
public sealed class DepositoControllato(ISessionStore dentro) : ISessionStore
{
    public string? Load() => dentro.Load();

    public void Save(string token)
    {
        try
        {
            dentro.Save(token);
        }
        catch (Exception errore)
        {
            DiarioAccesso.Scrivi("store", $"save failed: {DiarioAccesso.Descrivi(errore)}");
            throw new DepositoNonScritto(errore);
        }
    }

    public void Clear() => dentro.Clear();
}
