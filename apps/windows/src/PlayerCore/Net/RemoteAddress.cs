// Il controllo unico sugli indirizzi che arrivano da fuori. Non ha un pari nel Swift: su Windows un indirizzo file://
// con un nome di macchina (file://qualcuno.example/s/a.jpg) diventa una cartella condivisa di rete, e solo aprirla
// manda a quella macchina l'impronta della password di chi usa l'app.
namespace PlayerCore;

/// <summary>
/// Gli indirizzi che arrivano dai cataloghi, dal server o dagli amici (copertine, anteprime, foto, legami, l'audio
/// trovato da una sorgente) si aprono solo in https, con un nome di macchina. Nessun catalogo del Swift chiede http, e
/// niente che viene dalla rete apre un file del disco: i file li apre solo chi li ha scelti qui (vedi chi chiama).
/// </summary>
public static class RemoteAddress
{
    /// <summary>Vero se l'indirizzo, arrivato da fuori, si può aprire: assoluto, https, con un nome di macchina.</summary>
    public static bool IsAllowed(Uri? url) =>
        url is { IsAbsoluteUri: true } && url.Scheme == Uri.UriSchemeHttps && !string.IsNullOrEmpty(url.Host) && !url.IsUnc;

    /// <summary>L'indirizzo se si può aprire, se no <c>null</c>: per le copertine e le foto, che senza restano vuote.</summary>
    public static Uri? Allowed(Uri? url) => IsAllowed(url) ? url : null;
}
