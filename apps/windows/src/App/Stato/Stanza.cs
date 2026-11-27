// Il protocollo `Stanza` di apps/mac/Sources/App/Stato/Lettore.swift.
using PlayerModels;

namespace App.Stato;

/// <summary>
/// I comandi di una jam. Dentro una stanza la coda e il tempo sono della stanza: il lettore manda i comandi a lei
/// (che decide se la persona può darli) e suona quello che lei dice con <see cref="Lettore.Allinea"/>.
/// </summary>
public interface IStanza
{
    void Suona(double da);
    void Pausa();
    void Vai(double a);
    void Avanti();
    void Indietro();
    /// <summary>Un brano scelto adesso: in cima alla coda della stanza e subito.</summary>
    void SuonaSubito(Track brano);
    void Aggiungi(Track brano, bool subitoDopo);
}
