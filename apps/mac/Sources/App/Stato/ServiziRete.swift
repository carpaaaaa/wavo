import Foundation
import PlayerModels
import SwiftUI

// Chi segue chi, le reazioni ai brani degli amici, le novità sociali e il registro delle playlist a più mani.
// Un servizio solo, in file a parte: dietro ci sono i dati di prova (ProvaRete) o il server (ServerRete).

// MARK: - Reazioni

/// Uno dei sette segni con cui si reagisce al brano di un amico. L'id è quello del server.
enum Reazione: String, CaseIterable, Hashable, Identifiable {
    case love, fire, bolt, clap, headphones, repeatSong = "repeat", drop

    var id: String { rawValue }

    var nome: String {
        switch self {
        case .love: "Love it"
        case .fire: "On fire"
        case .bolt: "Energy"
        case .clap: "Bravo"
        case .headphones: "Great sound"
        case .repeatSong: "On repeat"
        case .drop: "Gets me"
        }
    }

    /// Il segno di sistema, pieno e piatto.
    var simbolo: String {
        switch self {
        case .love: "heart.fill"
        case .fire: "flame.fill"
        case .bolt: "bolt.fill"
        case .clap: "hands.clap.fill"
        case .headphones: "headphones"
        case .repeatSong: "repeat"
        case .drop: "drop.fill"
        }
    }

    /// Un colore piatto a segno: pochi, sobri, leggibili sul piano chiaro e su quello scuro. Il cuore ha l'accento scelto
    /// nell'app (`accento`, già pronto per il testo: `Aspetto.accentoTesto`), gli altri segni il loro colore.
    func colore(accento: Color) -> Color {
        switch self {
        case .love: accento
        case .fire: Color(hex: 0xF0701A)
        case .bolt: Color(hex: 0xE5B000)
        case .clap: Color(hex: 0xC9843A)
        case .headphones: Color(hex: 0x4F7BE0)
        case .repeatSong: Color(hex: 0x2FA36B)
        case .drop: Color(hex: 0x2E9BD1)
        }
    }
}

/// Quante reazioni ha ricevuto il brano che sto ascoltando, per segno.
struct ReazioniRicevute: Hashable {
    var brano: String
    var conteggi: [Reazione: Int]
    var totale: Int { conteggi.values.reduce(0, +) }

    struct Conteggio: Hashable, Identifiable {
        var reazione: Reazione
        var quante: Int
        var id: Reazione { reazione }
    }

    /// I segni con almeno una reazione, i più dati prima (a pari merito nell'ordine in cui si propongono).
    var ordinate: [Conteggio] {
        let ordine = Reazione.allCases
        return conteggi.filter { $0.value > 0 }
            .map { Conteggio(reazione: $0.key, quante: $0.value) }
            .sorted { $0.quante != $1.quante ? $0.quante > $1.quante : (ordine.firstIndex(of: $0.reazione) ?? 0) < (ordine.firstIndex(of: $1.reazione) ?? 0) }
    }
}

// MARK: - Seguire

/// Cosa siamo l'uno per l'altro nel seguire, e i numeri che la persona lascia vedere (nil se li nasconde).
struct ReteProfilo: Hashable {
    var seguaci: Int?
    var seguiti: Int?
    /// Io la seguo.
    var seguo = false
    /// Lei segue me.
    var miSegue = false
    /// Posso cominciare a seguirla (non sono io, e non ha chiuso i follower).
    var puoSeguire = true
}

enum ElencoRete: String, Hashable, Identifiable {
    case seguaci, seguiti

    var id: String { rawValue }

    var titolo: String { self == .seguaci ? "Followers" : "Following" }
}

/// Una riga dell'elenco di chi segue o è seguito.
struct PersonaRete: Identifiable, Hashable {
    var persona: Persona
    var dal: Date
    /// Io la seguo (per disegnare «Follow» o «Following»).
    var seguo: Bool
    var id: String { persona.id }
}

struct PaginaPersoneRete {
    var voci: [PersonaRete]
    /// Il segnaposto per chiedere la pagina dopo; nil sull'ultima.
    var dopo: String?
}

/// Cosa possono fare gli altri con me: chi mi può seguire, se i numeri si vedono, chi può reagire a quello che ascolto.
struct ImpostazioniRete: Hashable {
    enum ChiSegue: String, CaseIterable, Hashable { case tutti, nessuno }
    enum ChiReagisce: String, CaseIterable, Hashable { case amici, amiciESeguaci, nessuno }
    enum ChiAscolta: String, CaseIterable, Hashable { case tutti, amiciESeguaci, amici, nessuno }

    var chiMiSegue: ChiSegue = .tutti
    var mostraNumeri = true
    var chiReagisce: ChiReagisce = .amici
    /// Chi può seguire la mia sessione («Listen along»): serve anche che condivida quello che ascolto.
    var chiAscolta: ChiAscolta = .amici
}

// MARK: - Ascoltare insieme

/// La sessione di chi sto ascoltando, all'istante `letta`: il brano, se suona, dov'era e quante persone la seguono.
struct SessioneInsieme: Hashable {
    var persona: Persona
    var brano: Track
    var suona: Bool
    /// Dov'era, in secondi, all'istante `letta`.
    var posizione: Double
    var letta: Date
    /// Quante persone la stanno ascoltando, io compreso.
    var ascoltatori: Int

    /// Dov'è arrivata adesso: la posizione di allora più il tempo passato, solo se suona, mai oltre la fine.
    func posizioneOra(_ ora: Date = Date()) -> Double {
        guard suona else { return posizione }
        let tanto = posizione + max(0, ora.timeIntervalSince(letta))
        return brano.duration.map { min(tanto, $0) } ?? tanto
    }
}

/// Chi sta ascoltando la mia sessione adesso: il numero vero e le prime persone, dal primo arrivato.
struct Ascoltatori: Hashable {
    var quanti = 0
    var persone: [Persona] = []

    static let nessuno = Ascoltatori()
}

// MARK: - Novità

/// Una notizia sociale: qualcuno ha cominciato a seguirmi, qualcuno ha reagito a un brano.
struct Novita: Identifiable, Hashable {
    enum Tipo: Hashable {
        case segue(quanti: Int)
        case reazione(brano: String, titolo: String, artista: String, quanti: Int, segni: [Reazione: Int])
        /// Un amico ha condiviso il suo Year in music: si apre il suo profilo.
        case anno
    }

    var id: String
    var tipo: Tipo
    /// L'ultima persona che l'ha fatto.
    var persona: Persona?
    var quando: Date
    var letta: Bool

    /// «Ben and 2 others started following you».
    var testo: String {
        let nome = persona?.nome ?? "Someone"
        switch tipo {
        case .segue(let quanti): return Self.insieme(nome, quanti, "started following you")
        case .reazione(_, let titolo, _, let quanti, _):
            return Self.insieme(nome, quanti, "reacted to") + (titolo.isEmpty ? " your song" : " \(titolo)")
        case .anno: return "\(nome) shared their year in music"
        }
    }

    /// Per le reazioni i segni dati, per i follow niente.
    var segni: [Reazione] {
        if case .reazione(_, _, _, _, let segni) = tipo { return Reazione.allCases.filter { (segni[$0] ?? 0) > 0 } }
        return []
    }

    private static func insieme(_ nome: String, _ quanti: Int, _ azione: String) -> String {
        switch quanti {
        case ...1: return "\(nome) \(azione)"
        case 2: return "\(nome) and 1 other \(azione)"
        default: return "\(nome) and \(quanti - 1) others \(azione)"
        }
    }
}

// MARK: - Registro

/// Una riga del registro di una playlist a più mani: chi ha fatto cosa, e quando.
struct VoceAttivita: Identifiable, Hashable {
    enum Tipo: String, Hashable { case aggiunto, tolto, spostato, entrato, uscito }

    var id: Int
    var tipo: Tipo
    var persona: Persona?
    /// Per chi è entrato o uscito.
    var bersaglio: Persona?
    var quanti: Int
    /// I titoli dei primi brani.
    var titoli: [String]
    var quando: Date

    /// La frase: «Ben added 3 songs», «Ada moved “Title”», «Ada added Ben as a collaborator».
    var frase: String {
        let chi = persona?.nome ?? "Someone"
        let brani = quanti == 1 ? (titoli.first.map { "“\($0)”" } ?? "1 song") : "\(quanti) songs"
        switch tipo {
        case .aggiunto: return "\(chi) added \(brani)"
        case .tolto: return "\(chi) removed \(brani)"
        case .spostato: return quanti == 1 ? "\(chi) moved \(brani)" : "\(chi) reordered the playlist"
        case .entrato: return "\(chi) added \(bersaglio?.nome ?? "someone") as a collaborator"
        case .uscito:
            if persona != nil, persona?.id == bersaglio?.id { return "\(chi) left the playlist" }
            return "\(chi) removed \(bersaglio?.nome ?? "someone") from the playlist"
        }
    }

    /// La seconda riga: i titoli dei brani quando sono più d'uno.
    var dettaglio: String? {
        guard tipo == .aggiunto || tipo == .tolto, quanti > 1, !titoli.isEmpty else { return nil }
        let resto = quanti - titoli.count
        return titoli.joined(separator: ", ") + (resto > 0 ? " and \(resto) more" : "")
    }
}

struct PaginaAttivita {
    var voci: [VoceAttivita]
    var dopo: String?
}

// MARK: - Il servizio

@MainActor protocol ServizioRete: AnyObject {
    /// Vero se il server conosce queste funzioni (un server di prima non ne sa niente: le pagine nascondono tutto).
    var disponibile: Bool { get }

    // Seguire
    /// Quello che si sa di una persona, dall'ultima lettura del suo profilo (nessuna richiesta in più).
    func rete(di handle: String) -> ReteProfilo?
    func segui(_ handle: String) async throws
    func smettiDiSeguire(_ handle: String) async throws
    func persone(_ elenco: ElencoRete, di handle: String, dopo: String?) async throws -> PaginaPersoneRete
    func togliSeguace(_ id: String) async throws

    // Reazioni
    /// La mia reazione al brano che quell'amico sta ascoltando.
    func reazione(di amico: String, brano: String) -> Reazione?
    /// Falso quando quell'amico ha spento le reazioni.
    func puoReagire(a amico: String) -> Bool
    /// Reagisce (o, con nil, toglie la reazione) al brano che l'amico sta ascoltando.
    func reagisci(a amico: Persona, brano: Track, con reazione: Reazione?) async throws
    /// Le reazioni arrivate al brano che sto ascoltando adesso.
    var ricevute: ReazioniRicevute? { get }

    // Ascoltare insieme
    /// La sessione di quella persona adesso, e mi tiene fra chi la ascolta. Nullo se non c'è più o non posso seguirla
    /// (il server non dice quale delle due: è lo stesso 404).
    func sessione(di persona: Persona) async throws -> SessioneInsieme?
    /// Smetto di ascoltarla: esco subito dalla sua lista.
    func lasciaSessione(di persona: Persona) async
    /// Chi sta ascoltando me adesso (dal controllo periodico: nessuna richiesta in più).
    var ascoltatori: Ascoltatori { get }

    // Novità
    var novita: [Novita] { get }
    var novitaDaLeggere: Int { get }
    func segnaLette() async

    // Impostazioni
    func impostazioni() async throws -> ImpostazioniRete
    func salva(_ impostazioni: ImpostazioniRete) async throws

    // Registro di una playlist
    func attivita(playlist id: String, dopo: String?) async throws -> PaginaAttivita
}
