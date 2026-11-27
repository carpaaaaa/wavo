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
