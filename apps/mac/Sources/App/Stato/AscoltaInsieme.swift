import Foundation
import PlayerModels

/// «Listen along»: seguire la sessione di un'altra persona. Si sente quello che suona lei, dal punto in cui è arrivata, e
/// si seguono i suoi salti e le sue pause. Non c'è una stanza e non si aggiunge niente: è la differenza con la jam,
/// dove chi ospita invita e sceglie chi aggiunge brani.
///
/// Il lettore ci tratta come una stanza (`Stanza`): il brano e il tempo arrivano da qui (`Lettore.allinea`), e i comandi
/// che la persona dà a mano tornano qui. Un comando a mano (un altro brano, un salto, una pausa) vuol dire «ascolto per
/// conto mio»: si smette di seguire e il comando vale sul lettore di questo Mac.
///
/// La sessione si chiede ogni `ogni` secondi (prima, se il brano sta per finire): ogni richiesta mi tiene fra chi la
/// ascolta, e lei mi vede. Se il server dice che non c'è più (smesso, sessione privata, non posso più) si smette e lo si
/// dice una volta.
@MainActor @Observable
final class AscoltaInsieme: Stanza {
    /// Chi sto ascoltando adesso.
    private(set) var con: Persona?
    /// Quante persone la stanno ascoltando, io compreso (all'ultima lettura).
    private(set) var ascoltatori = 0
    /// Una frase da mostrare una volta: la sessione è finita.
    var avviso: String?

    /// Il lettore da guidare e da dove si chiede la sessione: li mette l'app appena nata (`AppModel.init`).
    @ObservationIgnored weak var lettore: Lettore?
    @ObservationIgnored var rete: (@MainActor () -> any ServizioRete)?
    /// Prima di cominciare si esce dalla jam in cui si è: le due cose insieme non stanno.
    @ObservationIgnored var lasciaLaJam: (@MainActor () async -> Void)?
    @ObservationIgnored private var giro: Task<Void, Never>?
    @ObservationIgnored private var ultima: SessioneInsieme?

    /// Ogni quanto chiedere la sessione. Il server tiene «in ascolto» chi ha chiesto negli ultimi 45 secondi.
    static let ogni: TimeInterval = 12

    /// Comincia a seguire quella persona. Se non si può (non suona, non lo permette) lo dice e non cambia niente.
    func inizia(con persona: Persona) async throws {
        if con?.id == persona.id { return }
        guard let rete, let prima = try await rete().sessione(di: persona) else {
            throw Avviso("\(persona.nome) isn't playing anything you can listen along to right now.")
        }
        if let vecchia = con { await lascia(vecchia) }
        await lasciaLaJam?()
        con = prima.persona
        avviso = nil
        lettore?.stanza = self
        applica(prima)
        giro?.cancel()
        giro = Task { [weak self] in await self?.segui() }
    }

    /// Smette di seguire (il tasto «Stop listening», l'uscita dall'account): la musica resta dov'è, adesso è mia.
    func smetti() {
        guard let persona = con else { return }
        finisci(frase: nil)
        Task { await self.lascia(persona) }
    }

    // MARK: Il giro

    private func segui() async {
        while !Task.isCancelled, let persona = con {
            try? await Task.sleep(for: .seconds(prossimaAttesa()))
            guard !Task.isCancelled, con?.id == persona.id else { return }
            // un'altra stanza (una jam) ha preso il lettore: si smette senza dire niente
            guard lettore?.stanza === self else {
                finisci(frase: nil, staccaLettore: false)
                await lascia(persona)
                return
            }
            do {
                guard let rete, let sessione = try await rete().sessione(di: persona) else {
                    finisci(frase: "\(persona.nome) stopped sharing. You're listening on your own now.")
                    return
                }
                guard con?.id == persona.id else { return }
                applica(sessione)
            } catch {
                // la rete che non risponde: si riprova al giro dopo, la musica intanto va avanti da sola
            }
        }
    }

    /// Il prossimo giro: di solito fra `ogni` secondi, prima se il brano finisce prima (il successivo lo dice lei).
    private func prossimaAttesa() -> TimeInterval {
        guard let ultima, ultima.suona, let durata = ultima.brano.duration, durata > 0 else { return Self.ogni }
        return max(2, min(Self.ogni, durata - ultima.posizioneOra() + 1.5))
    }

    private func applica(_ sessione: SessioneInsieme) {
        ultima = sessione
        if ascoltatori != sessione.ascoltatori { ascoltatori = sessione.ascoltatori }
        lettore?.allinea(brano: sessione.brano, coda: [sessione.brano], posizione: sessione.posizioneOra(), suona: sessione.suona)
    }

    private func finisci(frase: String?, staccaLettore: Bool = true) {
        giro?.cancel()
        giro = nil
        con = nil
        ultima = nil
        ascoltatori = 0
        if staccaLettore, lettore?.stanza === self { lettore?.stanza = nil }
        if let frase { avviso = frase }
    }

    private func lascia(_ persona: Persona) async {
        await rete?().lasciaSessione(di: persona)
    }

    // MARK: I comandi a mano (Stanza): ascolto per conto mio

    /// Smette di seguire e poi dà il comando al lettore, che adesso non ha più una stanza e lo fa qui.
    private func perContoMio(_ comando: (Lettore) -> Void) {
        guard let lettore else { return }
        smetti()
        comando(lettore)
    }

    func suona(da posizione: Double) { perContoMio { $0.alterna() } }
    func pausa() { perContoMio { $0.alterna() } }
    func vai(a posizione: Double) { perContoMio { $0.cerca(a: posizione) } }
    func avanti() { perContoMio { $0.avanti() } }
    func indietro() { perContoMio { $0.indietro() } }
    func suonaSubito(_ brano: Track) { perContoMio { $0.suona(brano) } }
    func aggiungi(_ brano: Track, subito dopo: Bool) {
        perContoMio { dopo ? $0.riproduciDopo(brano) : $0.accoda(brano) }
    }
    // cambiare la coda è un comando a mano come gli altri: si smette di seguire e la coda diventa mia
    func togliProssimo(_ posto: Int) { perContoMio { $0.togliDaiProssimi(posto) } }
    func spostaProssimo(da: Int, a: Int) { perContoMio { $0.spostaNeiProssimi(da: da, a: a) } }
    func svuotaProssimi() { perContoMio { $0.svuotaProssimi() } }
    func salta(a brano: Track) { perContoMio { $0.salta(a: brano) } }
}
