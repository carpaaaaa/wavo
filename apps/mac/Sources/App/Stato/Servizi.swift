import Foundation
import PlayerModels

// Quello che le pagine chiedono al resto dell'app. Le viste parlano solo con questi servizi:
// dietro possono esserci i dati di prova (per disegnare e provare) o quelli veri (catalogo, server, sorgenti).

// MARK: - Tipi

enum StatoAmicizia: Hashable { case nessuno, richiestaInviata, richiestaRicevuta, amico, io }

/// Una persona come compare in ricerche, classifiche, jam.
struct Persona: Identifiable, Hashable {
    var id: String
    var handle: String
    var nome: String
    var foto: URL?
    /// Il colore piatto dietro l'iniziale quando non c'è la foto.
    var colore: UInt32 = Tema.accentoBase
    var amicizia: StatoAmicizia = .nessuno
}

struct RisultatiRicerca {
    var brani: [Track] = []
    var album: [Album] = []
    var artisti: [Artist] = []
    var persone: [Persona] = []
    var vuoti: Bool { brani.isEmpty && album.isEmpty && artisti.isEmpty && persone.isEmpty }
}

/// Un brano dentro una raccolta: chi l'ha messo e quando (nelle playlist).
struct VoceRaccolta: Identifiable, Hashable {
    var id: String
    var brano: Track
    var aggiuntoDa: Persona?
    var aggiuntoIl: Date?
}

/// Una playlist o un album: la stessa pagina li mostra tutti e due.
struct Raccolta: Identifiable, Hashable {
    enum Tipo: Hashable { case playlist, album }
    enum Visibilita: String, CaseIterable, Hashable { case privata, link, pubblica }

    var id: String
    var tipo: Tipo
    var titolo: String
    /// L'artista per un album, chi l'ha fatta per una playlist.
    var sottotitolo: String
    var descrizione: String = ""
    /// Un'immagine scelta (anche animata) o la copertina del disco.
    var copertina: URL?
    var visibilita: Visibilita = .privata
    var collaborativa = false
    var collaboratori: [Persona] = []
    /// Chi l'ha fatta (per le playlist degli altri).
    var proprietario: Persona? = nil
    /// L'artista del disco, per aprire la sua pagina (per gli album).
    var artistaID: String? = nil
    /// Vero se è mia e la posso modificare.
    var mia = false
    var seguita = false
    var voci: [VoceRaccolta] = []
}

struct PaginaArtista {
    var artista: Artist
    var brani: [Track]
    var album: [Album]
    var simili: [Artist]
}

struct VoceClassifica: Identifiable, Hashable {
    var id: String { persona.id }
    var posto: Int
    var persona: Persona
    /// Secondi di ascolto che contano per la stagione.
    var secondi: Int
}

/// Una stagione della classifica: un mese. I badge dei primi dieci si danno solo quando finisce.
struct Stagione: Hashable {
    /// `2026-11`.
    var id: String
    var fine: Date
    var definitiva: Bool
    var voci: [VoceClassifica]
    var io: VoceClassifica?
}

struct RichiestaAmicizia: Identifiable, Hashable {
    var id: String
    var persona: Persona
    /// Vero se l'ho ricevuta, falso se l'ho mandata io.
    var ricevuta: Bool
}

/// Le scelte su cosa far vedere agli altri.
struct Riservatezza: Hashable {
    var condividiAscolto = true
    var sessionePrivata = false
    var inClassifica = true
    /// Il numero di visite sul mio profilo lo vedono anche gli altri.
    var mostraVisite = true
    var trovabile = true
    var richieste: Richieste = .tutti
    enum Richieste: String, CaseIterable, Hashable { case tutti, amiciDiAmici, nessuno }
}

/// Quello che si può cambiare del proprio profilo. Le immagini sono file scelti dal disco (anche GIF animate):
/// un file nuovo le sostituisce, `togli…` le leva.
struct ModificaProfilo: Hashable {
    var nome: String
    var handle: String
    var bio: String
    var pronomi: String = ""
    var luogo: String = ""
    var accento: UInt32
    var sfumatura: [UInt32]
    var verso: Double
    var nuovaFoto: URL?
    var togliFoto = false
    var nuovoBanner: URL?
    var togliBanner = false
    var nuovoSfondo: URL?
    var togliSfondo = false
    var schedaOpacita: Double = 1
    var schedaSfocatura: Double = 0
    var effettoNome: Profilo.EffettoNome = .nessuno
    var anello: Profilo.Anello?
    var inno: Track?
    var vetrina: [Album] = []
    var legami: [Profilo.Legame] = []
    /// Il nome su Discord, mostrato fra i legami; vuoto per non mostrarlo.
    var discord: String = ""
    /// I badge da mostrare per primi, nell'ordine scelto (al massimo sei).
    var badgeInVista: [Badge]
}

enum EsitoHandle: Hashable { case libero, occupato, riservato, nonValido(String) }

/// Le regole del nome con la chiocciola, uguali a quelle del server: da 3 a 24 caratteri fra lettere minuscole,
/// numeri, punto e trattino basso; niente punto ai bordi, niente due punti di fila.
enum RegoleHandle {
    static let spiegazione = "3 to 24 characters: lowercase letters, numbers, periods and underscores."
    /// Le regole e il limite dei cambi, in una riga sola.
    static let inBreve = "3 to 24: lowercase, digits, period and _. Two changes every 14 days."

    /// Cosa non va, in parole semplici; `nil` se è scritto bene.
    static func difetto(_ handle: String) -> String? {
        if handle.count < 3 { return "At least 3 characters" }
        if handle.count > 24 { return "24 characters at most" }
        let ammessi = Set("abcdefghijklmnopqrstuvwxyz0123456789_.")
        if handle.contains(where: { !ammessi.contains($0) }) { return "Only lowercase letters, numbers, periods and underscores" }
        if handle.hasPrefix(".") || handle.hasSuffix(".") { return "A period can't be first or last" }
        if handle.contains("..") { return "No two periods in a row" }
        return nil
    }
}

struct Account: Hashable {
    var id: String
    var email: String
    var handle: String
    var nome: String
}

/// Una jam: la stanza in cui si ascolta insieme.
struct StatoJam: Hashable {
    var codice: String
    var padrone: Persona
    var persone: [Persona]
    var coda: [VoceRaccolta]
    var corrente: Track?
    var ospitiAggiungono = true
    var ospitiControllano = false
    var sonoIlPadrone = false
    /// Gli amici a cui è già partito l'invito.
    var invitati: Set<String> = []
}

/// Una sorgente da cui può arrivare l'audio, com'è elencata nelle Impostazioni.
struct VoceSorgente: Identifiable, Hashable {
    var id: String
    var nome: String
    var spiegazione: String
    var accesa: Bool
    /// Vero se chiede di accedere con un account della sorgente.
    var chiedeAccesso = false
    var accessoFatto = false
    /// Solo per la sorgente che passa dal lettore web: se le pubblicità vengono bloccate. `nil` dove non ha senso.
    var bloccaPubblicita: Bool?
}

/// Com'è andata un'importazione da un altro servizio.
struct EsitoImportazione: Hashable {
    struct Lista: Identifiable, Hashable {
        var id: String
        var nome: String
        var trovati: Int
        var incerti: Int
        var mancanti: Int
        /// Falso per gli album salvati e gli artisti seguiti: non sono brani e non si contano nel titolo.
        var diBrani = true
    }
    /// Un brano trovato senza certezza: chi importa sceglie quello giusto o lo salta.
    struct Incerto: Identifiable, Hashable {
        var id: String
        var lista: String
        /// Com'era scritto nel file o nella pagina d'origine.
        var cercato: String
        var candidati: [Track]
    }
    var liste: [Lista]
    var avvisi: [String]
    var incerti: [Incerto] = []
}

/// Un errore da mostrare così com'è, già in parole semplici.
struct Avviso: LocalizedError, Hashable {
    var testo: String
    init(_ testo: String) { self.testo = testo }
    var errorDescription: String? { testo }
}

// MARK: - Servizi

@MainActor protocol ServizioCatalogo {
    func cerca(_ testo: String) async throws -> RisultatiRicerca
    func album(_ id: String) async throws -> Raccolta
    func artista(_ id: String) async throws -> PaginaArtista
}

@MainActor protocol ServizioLibreria {
    func playlist() async throws -> [Raccolta]
    func playlist(_ id: String) async throws -> Raccolta
    func crea(nome: String) async throws -> Raccolta
    /// Nome, descrizione, visibilità, collaborativa: quello che cambia nella raccolta passata.
    func salva(_ raccolta: Raccolta) async throws
    func impostaCopertina(_ id: String, file: URL?) async throws -> URL?
    func elimina(_ id: String) async throws
    func aggiungi(_ brani: [Track], a id: String) async throws
    func togli(voci: [String], da id: String) async throws
    func sposta(voce: String, dopo: String?, in id: String) async throws
    func preferiti() async throws -> [Track]
    func imposta(preferito: Bool, _ brano: Track) async throws
    func albumSalvati() async throws -> [Album]
    func artistiSeguiti() async throws -> [Artist]
    func imposta(salvato: Bool, _ album: Album) async throws
    func imposta(seguito: Bool, _ artista: Artist) async throws
}

@MainActor protocol ServizioSociale {
    func amiciInAscolto() async throws -> [AmicoInAscolto]
    func amici() async throws -> [Persona]
    func richieste() async throws -> [RichiestaAmicizia]
    func chiediAmicizia(handle: String) async throws
    func rispondi(richiesta id: String, accetta: Bool) async throws
    /// Ritira una richiesta che ho mandato io.
    func annulla(richiesta id: String) async throws
    func rimuoviAmico(_ id: String) async throws
    func cercaPersone(_ testo: String) async throws -> [Persona]
    func profilo(handle: String?) async throws -> Profilo
    func salva(_ modifica: ModificaProfilo) async throws -> Profilo
    func riservatezza() async throws -> Riservatezza
    func salva(_ riservatezza: Riservatezza) async throws
    /// `stagione` nil è quella in corso.
    func classifica(stagione: String?, soloAmici: Bool) async throws -> Stagione
    func stagioniPassate() async throws -> [String]
}

@MainActor protocol ServizioAccount {
    var account: Account? { get }
    func registra(email: String, password: String, handle: String, nome: String) async throws
    func verifica(email: String, codice: String) async throws
    func rimandaCodice(email: String) async throws
    func entra(login: String, password: String) async throws
    /// Apre Discord nel browser e torna con l'accesso fatto.
    func entraConDiscord() async throws
    func esci() async
    /// Cancella l'account e tutto quello che contiene.
    func elimina() async throws
    func handleLibero(_ handle: String) async -> EsitoHandle
}

@MainActor protocol ServizioJam {
    var stato: StatoJam? { get }
    func apri() async throws
    func entra(codice: String) async throws
    func esci() async
    func aggiungi(_ brani: [Track]) async throws
    func togli(voce: String) async throws
    func imposta(ospitiAggiungono: Bool, ospitiControllano: Bool) async throws
    func invita(_ persone: [String]) async throws
}

@MainActor protocol ServizioImpostazioni {
    func sorgenti() async -> [VoceSorgente]
    func imposta(sorgente id: String, accesa: Bool) async
    func ordina(sorgenti ids: [String]) async
    func imposta(sorgente id: String, bloccaPubblicita: Bool) async
    func imposta(sorgente id: String, accessoFatto: Bool) async
    /// Legge file esportati o un link pubblico e porta playlist e preferiti nella libreria.
    func importa(file: [URL], link: String?, avanzamento: @escaping @MainActor (Double, String) -> Void) async throws -> EsitoImportazione
    /// Chiude un brano incerto dell'ultima importazione: con quello giusto, o saltandolo (`nil`).
    func risolvi(incerto id: String, con brano: Track?) async
}

/// Tutti i servizi insieme, come li riceve l'app.
@MainActor
struct Servizi {
    var catalogo: any ServizioCatalogo
    var libreria: any ServizioLibreria
    var sociale: any ServizioSociale
    var account: any ServizioAccount
    var jam: any ServizioJam
    var impostazioni: any ServizioImpostazioni
}
