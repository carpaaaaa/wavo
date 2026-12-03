import Foundation
import PlayerModels

// Il mondo di prova di chi segue chi, delle reazioni, delle novità e del registro delle playlist: stesse persone di
// `MondoProva`, tutto in memoria, abbastanza pieno da disegnarci sopra senza server.

@MainActor @Observable
final class ProvaRete: ServizioRete {
    private var mondo: MondoProva { .comune }

    var disponibile: Bool { true }

    /// Quello che si sa di ogni persona: i numeri inventati sono sempre gli stessi per la stessa persona.
    private var reti: [String: ReteProfilo] = [:]
    private var seguiti: Set<String> = []
    /// Le reazioni date: amico → (brano, segno). Il brano «*» vale per qualunque brano in corso: i brani di prova
    /// arrivano dalla rete e non si sanno in anticipo.
    private var date: [String: (brano: String, segno: Reazione)] = ["giuli": ("*", .fire), "sarabanda": ("*", .headphones)]
    private var impostazioniSalvate = ImpostazioniRete()

    private(set) var novita: [Novita]
    var novitaDaLeggere: Int { novita.filter { !$0.letta }.count }

    /// Sul brano che sto ascoltando: due «On fire», un cuore, un'onda.
    var ricevute: ReazioniRicevute? {
        Prova.valore("PROVA_SENZA_REAZIONI") != nil ? nil : ReazioniRicevute(brano: "*", conteggi: [.fire: 3, .love: 2, .clap: 1])
    }

    init() {
        let giulia = PersoneProva.giulia, tommi = PersoneProva.tommi, sara = PersoneProva.sara, bea = PersoneProva.bea
        let adesso = Date()
        novita = [
            Novita(id: "n1", tipo: .reazione(brano: "*", titolo: "Tangenziale est", artista: "Orchestra di prova", quanti: 3, segni: [.fire: 2, .love: 1]),
                   persona: tommi, quando: adesso.addingTimeInterval(-9 * 60), letta: false),
            Novita(id: "n2", tipo: .segue(quanti: 3), persona: bea, quando: adesso.addingTimeInterval(-47 * 60), letta: false),
            Novita(id: "n3", tipo: .reazione(brano: "*", titolo: "Luce bassa", artista: "Orchestra di prova", quanti: 1, segni: [.headphones: 1]),
                   persona: sara, quando: adesso.addingTimeInterval(-6 * 3600), letta: true),
            Novita(id: "n4", tipo: .segue(quanti: 1), persona: giulia, quando: adesso.addingTimeInterval(-26 * 3600), letta: true),
        ]
        seguiti = Set(mondo.persone.prefix(4).map(\.handle))
    }

    // MARK: Seguire

    private func numeri(_ handle: String) -> (seguaci: Int, seguiti: Int) {
        if handle == mondo.io.handle || handle == "carpa" { return (318, 64) }
        let posto = mondo.persone.firstIndex { $0.handle == handle } ?? 0
        return (12 + posto * 29 % 700, 20 + posto * 7 % 140)
    }

    func rete(di handle: String) -> ReteProfilo? {
        if handle == mondo.io.handle || handle == "carpa" {
            let n = numeri(handle)
            return ReteProfilo(seguaci: n.seguaci, seguiti: n.seguiti, seguo: false, miSegue: false, puoSeguire: false)
        }
        guard mondo.persone.contains(where: { $0.handle == handle }) else { return nil }
        var rete = reti[handle] ?? ReteProfilo()
        let n = numeri(handle)
        let io = seguiti.contains(handle)
        rete.seguaci = n.seguaci + (io ? 1 : 0)
        rete.seguiti = n.seguiti
        rete.seguo = io
        rete.miSegue = mondo.persone.firstIndex { $0.handle == handle }.map { $0 % 3 == 0 } ?? false
        return rete
    }

    func segui(_ handle: String) async throws {
        guard mondo.persone.contains(where: { $0.handle == handle }) else { throw Avviso("Can't find anyone with this name.") }
        seguiti.insert(handle)
    }

    func smettiDiSeguire(_ handle: String) async throws { seguiti.remove(handle) }

    func persone(_ elenco: ElencoRete, di handle: String, dopo: String?) async throws -> PaginaPersoneRete {
        let tutte = mondo.persone
        // alcune persone: sempre le stesse per la stessa pagina e lo stesso elenco
        let inizio = elenco == .seguaci ? 3 : 8
        let quante = elenco == .seguaci ? 17 : 11
        let voci = (0..<quante).map { passo -> PersonaRete in
            let persona = tutte[(inizio + passo * 3) % tutte.count]
            var conAmicizia = persona
            conAmicizia.amicizia = mondo.amicizia(persona.handle)
            return PersonaRete(persona: conAmicizia, dal: Date(timeIntervalSinceNow: -Double(passo * 29 + 7) * 3600 * 2),
                               seguo: elenco == .seguiti || seguiti.contains(persona.handle))
        }
        let da = Int(dopo ?? "") ?? 0
        let pagina = Array(voci.dropFirst(da).prefix(8))
        return PaginaPersoneRete(voci: pagina, dopo: da + 8 < voci.count ? String(da + 8) : nil)
    }

    func togliSeguace(_ id: String) async throws {}

    // MARK: Reazioni

    func reazione(di amico: String, brano: String) -> Reazione? {
        guard let voce = date[amico], voce.brano == "*" || voce.brano == brano else { return nil }
        return voce.segno
    }

    func puoReagire(a amico: String) -> Bool { amico != "tommi.wav" || Prova.valore("PROVA_TUTTE_REAZIONI") != nil }

    func reagisci(a amico: Persona, brano: Track, con reazione: Reazione?) async throws {
        if let reazione { date[amico.id] = (brano.key, reazione) } else { date[amico.id] = nil }
    }

    // MARK: Ascoltare insieme

    /// Gli amici che suonano (i primi quattro del mondo di prova) si possono seguire; gli altri no, come un 404.
    func sessione(di persona: Persona) async throws -> SessioneInsieme? {
        let brani = await mondo.materiale().brani
        guard let ascolto = mondo.ascoltoDi(persona.handle, brani: brani), ascolto.suona else { return nil }
        return SessioneInsieme(persona: persona, brano: ascolto.brano, suona: true, posizione: ascolto.posizioneOra(),
                               letta: Date(), ascoltatori: 2)
    }

    func lasciaSessione(di persona: Persona) async {}

    /// `PROVA_ASCOLTATORI=<n>`: n persone stanno ascoltando me (di serie nessuna).
    var ascoltatori: Ascoltatori {
        guard let quanti = Int(Prova.valore("PROVA_ASCOLTATORI") ?? ""), quanti > 0 else { return .nessuno }
        let persone = mondo.persone.prefix(min(quanti, 12)).map { $0 }
        return Ascoltatori(quanti: quanti, persone: Array(persone))
    }

    // MARK: Novità

    func segnaLette() async {
        novita = novita.map { var n = $0; n.letta = true; return n }
    }

    // MARK: Impostazioni

    func impostazioni() async throws -> ImpostazioniRete { impostazioniSalvate }

    func salva(_ nuove: ImpostazioniRete) async throws { impostazioniSalvate = nuove }

    // MARK: Registro

    func attivita(playlist id: String, dopo: String?) async throws -> PaginaAttivita {
        let giulia = PersoneProva.giulia, tommi = PersoneProva.tommi, io = mondo.io
        let titoli = await mondo.materiale().brani.map(\.title)
        func brani(_ da: Int, _ n: Int) -> [String] { (0..<n).map { titoli[(da + $0) % max(1, titoli.count)] } }
        let adesso = Date()
        let voci = [
            VoceAttivita(id: 9, tipo: .aggiunto, persona: tommi, bersaglio: nil, quanti: 3, titoli: brani(2, 3), quando: adesso.addingTimeInterval(-11 * 60)),
            VoceAttivita(id: 8, tipo: .spostato, persona: io, bersaglio: nil, quanti: 1, titoli: brani(7, 1), quando: adesso.addingTimeInterval(-52 * 60)),
            VoceAttivita(id: 7, tipo: .aggiunto, persona: giulia, bersaglio: nil, quanti: 1, titoli: brani(5, 1), quando: adesso.addingTimeInterval(-3 * 3600)),
            VoceAttivita(id: 6, tipo: .tolto, persona: io, bersaglio: nil, quanti: 2, titoli: brani(9, 2), quando: adesso.addingTimeInterval(-9 * 3600)),
            VoceAttivita(id: 5, tipo: .aggiunto, persona: tommi, bersaglio: nil, quanti: 6, titoli: brani(11, 3), quando: adesso.addingTimeInterval(-26 * 3600)),
            VoceAttivita(id: 4, tipo: .entrato, persona: io, bersaglio: tommi, quanti: 1, titoli: [], quando: adesso.addingTimeInterval(-3 * 86400)),
            VoceAttivita(id: 3, tipo: .entrato, persona: io, bersaglio: giulia, quanti: 1, titoli: [], quando: adesso.addingTimeInterval(-4 * 86400)),
        ]
        return PaginaAttivita(voci: voci, dopo: nil)
    }
}
