import Foundation
import PlayerCore
import PlayerModels
import SwiftUI

/// Com'è andato il confronto fra i miei gusti e quelli di un'altra persona.
struct ConfrontoGusti: Hashable {
    var percento: Int
    /// Gli artisti che ascoltiamo tutti e due, il più importante per tutti e due per primo.
    var artisti: [String]
    var generi: [String]
    var frase: String
    /// Una canzone che conosciamo tutti e due (fra quelle che l'altra persona mostra sul profilo).
    var brano: Track?
}

/// I gusti di ascolto: i miei, calcolati sul Mac per confrontarli; quelli degli amici che li condividono; e, solo se lo
/// voglio («Share my taste», accesa di base per gli account nuovi), la mia sintesi che parte per il server, al massimo una volta al giorno.
///
/// Il confronto lo fa il Mac con le due sintesi in mano: le mie non lasciano il Mac se non l'ho acceso. Niente giri
/// periodici: si guarda se è ora di pubblicare all'accesso, dopo aver cambiato l'impostazione e quando si apre la
/// pagina degli amici o un profilo, e fuori da lì non si chiede niente.
@MainActor @Observable
final class GustiCondivisi {
    /// La mia sintesi, fatta con la stessa funzione che pubblica (`TasteProfile.summary`).
    private(set) var mio: TasteSummary?
    /// Quelle degli amici che condividono, per identificativo della persona.
    private(set) var amici: [String: TasteSummary] = [:]
    /// Le canzoni che conosco (ascoltate o con il cuore), come chiavi di `SongIdentity`.
    private(set) var conosciute: Set<String> = []
    /// Vero se la condivisione è accesa, per quanto si sa dal server.
    private(set) var acceso = false

    @ObservationIgnored private var mioIl: Date?
    @ObservationIgnored private var mioVersione = -1
    @ObservationIgnored private var amiciIl: Date?
    @ObservationIgnored private var ultimoInvio: Date?
    @ObservationIgnored private var occupato = false
    @ObservationIgnored private var chi: String?

    /// Ogni quanto si pubblica: al massimo una volta al giorno.
    static let ogniGiorno: TimeInterval = 86_400

    // MARK: Confronto

    /// Il confronto con un'altra persona; nullo se uno dei due non ha gusti (niente numeri inventati).
    func confronto(con altri: TasteSummary?, brani: [Track] = []) -> ConfrontoGusti? {
        guard let mio, let altri, !mio.isEmpty, !altri.isEmpty, let risultato = TasteCompatibility.compare(mio, altri) else { return nil }
        return ConfrontoGusti(percento: risultato.percent, artisti: risultato.commonArtists, generi: risultato.commonGenres,
                              frase: risultato.sentence, brano: TasteCompatibility.commonSong(theirs: brani, mine: conosciute))
    }

    /// La percentuale con un amico, se si può dire.
    func percento(amico id: String) -> Int? {
        confronto(con: amici[id])?.percento
    }

    // MARK: Lettura

    /// Rilegge i miei gusti (al più ogni dieci minuti, o dopo qualche ascolto nuovo) e quelli degli amici (al più ogni
    /// quindici minuti). Quello che già c'è resta finché non arriva il nuovo.
    func aggiorna(_ app: AppModel, amici leggi: Bool = true, forza: Bool = false) async {
        guard !occupato else { return }
        occupato = true
        defer { occupato = false }
        let account = app.servizi.account.account?.id
        if account != chi { chi = account; mio = nil; amici = [:]; mioIl = nil; amiciIl = nil; ultimoInvio = nil }
        app.cronologia.usa(account: account)
        let adesso = Date()
        let versione = app.cronologia.versione
        if forza || mio == nil || mioIl.map({ adesso.timeIntervalSince($0) > 600 }) == true || versione - mioVersione >= 3 {
            let libreria = app.servizi.libreria
            let preferiti = (try? await libreria.preferiti()) ?? []
            let artisti = (try? await libreria.artistiSeguiti()) ?? []
            let dischi = (try? await libreria.albumSalvati()) ?? []
            mio = TasteProfile.summary(plays: app.cronologia.ascolti, hearts: preferiti, followed: artisti, albums: dischi,
                                       albumGenres: app.cronologia.generi, now: adesso)
            conosciute = Set(app.cronologia.conteggi.keys).union(preferiti.map(SongIdentity.key))
            mioIl = adesso
            mioVersione = versione
        }
        if leggi, forza || amiciIl.map({ adesso.timeIntervalSince($0) > 900 }) ?? true {
            amici = await app.servizi.gusti.gustiDegliAmici()
            amiciIl = adesso
        }
    }

    /// All'uscita dall'account: niente di quello che si sapeva resta per chi entra dopo.
    func dimentica() {
        mio = nil
        amici = [:]
        conosciute = []
        acceso = false
        chi = nil
        mioIl = nil
        mioVersione = -1
        amiciIl = nil
        ultimoInvio = nil
    }

    // MARK: Pubblicare (solo se acceso)

    /// All'accesso: la condivisione com'è sul server, e quando è stata pubblicata l'ultima volta (dal server stesso,
    /// così un altro dispositivo che ha pubblicato da poco basta).
    func accesso(acceso nuovo: Bool, pubblicatoIl: Date?, _ app: AppModel) {
        chi = app.servizi.account.account?.id
        acceso = nuovo
        ultimoInvio = pubblicatoIl
        if nuovo { Task { await sincronizza(app) } }
    }

    /// Dopo che le impostazioni sono state salvate: se la condivisione si è appena accesa si pubblica subito, se si è
    /// spenta il server ha già cancellato la sintesi.
    func impostato(_ nuovo: Bool, _ app: AppModel) async {
        let eraSpenta = !acceso
        acceso = nuovo
        if nuovo { await sincronizza(app, forza: eraSpenta) } else { ultimoInvio = nil }
    }

    /// Pubblica la mia sintesi se la condivisione è accesa e l'ultima volta è più vecchia di un giorno. Fuori da lì non
    /// fa niente e non chiede niente alla rete.
    func sincronizza(_ app: AppModel, forza: Bool = false) async {
        guard acceso, app.servizi.account.account != nil else { return }
        if !forza, let ultimoInvio, Date().timeIntervalSince(ultimoInvio) < Self.ogniGiorno { return }
        // chi guarda Home o amici non deve aspettare la libreria: qui sì, perché la sintesi si fa su quella
        await aggiorna(app, amici: false, forza: true)
        guard let mio, !mio.isEmpty else { return }
        do {
            try await app.servizi.gusti.pubblica(mio)
            ultimoInvio = Date()
        } catch {
            // il server non c'è o la richiesta è fallita: si riprova la prossima volta che serve
        }
    }
}
