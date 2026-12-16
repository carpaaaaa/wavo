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
    /// Il colore piatto dietro l'iniziale quando non c'è la foto. Di riserva (chi non ne ha uno suo) l'accento scelto.
    var colore: UInt32 = Tema.accentoScelto
    var amicizia: StatoAmicizia = .nessuno
    /// Stato scritto e nota veloce (negli elenchi di amici); vuoto per chi non li ha.
    var vivo = Vivo()
    /// L'anello della foto com'è sul suo profilo (le persone di una jam): linea, decorazione e tema dei membri. Arriva già
    /// con le regole del server (decorazione solo se i badge la aprono, tema solo a chi è membro): si disegna com'è.
    var anello: Profilo.Anello? = nil
}

struct RisultatiRicerca {
    var brani: [Track] = []
    var album: [Album] = []
    var artisti: [Artist] = []
    var persone: [Persona] = []
    /// Le playlist pubbliche, le più seguite prima. Senza brani: la pagina li legge quando si apre.
    var playlist: [Raccolta] = []
    var vuoti: Bool { brani.isEmpty && album.isEmpty && artisti.isEmpty && persone.isEmpty && playlist.isEmpty }
}

/// Un brano dentro una raccolta: chi l'ha messo e quando (nelle playlist).
struct VoceRaccolta: Identifiable, Hashable {
    var id: String
    var brano: Track
    var aggiuntoDa: Persona?
    var aggiuntoIl: Date?
    /// Nella coda di una jam: l'ha messo la riproduzione automatica, a coda finita (al posto della foto, il segno di Wavo).
    var automatico = false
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
    /// Vero se l'ho fissata in cima alla libreria (si fissano solo le mie, al massimo `Scaffale.massimoFissate`).
    var fissata = false
    /// Quante persone la seguono; nil dove non si sa (gli album, le pagine che non lo leggono).
    var seguaci: Int? = nil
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
    /// Com'è vestito il profilo della persona, ridotto a quello che la classifica disegna: la foto con l'anello e la
    /// decorazione, il nome col suo carattere e il suo effetto, per i membri il bordo e il banner (Viste/VistaClassifica.swift).
    /// Nullo quando non si sa (un server di prima): la voce si disegna semplice.
    var aspetto: Profilo? = nil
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
    /// «Share my taste»: gli amici vedono quanto i gusti combaciano. Accesa di base per gli account nuovi (dal 30
    /// novembre 2026); quella vera la dice il server, questa vale per il mondo di prova.
    var condividiGusti = true
    /// I gusti li vedono tutti, non solo gli amici (vale con `condividiGusti` acceso). Di serie solo gli amici.
    var gustiATutti = false
    var sessionePrivata = false
    var inClassifica = true
    /// Il numero di visite sul mio profilo lo vedono anche gli altri.
    var mostraVisite = true
    var trovabile = true
    var richieste: Richieste = .tutti
    enum Richieste: String, CaseIterable, Hashable { case tutti, amiciDiAmici, nessuno }

    /// Le scelte vere del server con sopra solo quelle che la persona ha toccato (diverse dai valori di serie). Serve
    /// quando il foglio non è riuscito a leggerle: prima si salvavano i valori di serie interi, e chi aveva tolto la
    /// classifica, la ricerca o la condivisione se le ritrovava accese (anche «Share my taste»), senza saperlo.
    static func unite(vere: Riservatezza, toccate: Riservatezza) -> Riservatezza {
        let serie = Riservatezza()
        var r = vere
        if toccate.condividiAscolto != serie.condividiAscolto { r.condividiAscolto = toccate.condividiAscolto }
        if toccate.condividiGusti != serie.condividiGusti { r.condividiGusti = toccate.condividiGusti }
        if toccate.gustiATutti != serie.gustiATutti { r.gustiATutti = toccate.gustiATutti }
        if toccate.sessionePrivata != serie.sessionePrivata { r.sessionePrivata = toccate.sessionePrivata }
        if toccate.inClassifica != serie.inClassifica { r.inClassifica = toccate.inClassifica }
        if toccate.mostraVisite != serie.mostraVisite { r.mostraVisite = toccate.mostraVisite }
        if toccate.trovabile != serie.trovabile { r.trovabile = toccate.trovabile }
        if toccate.richieste != serie.richieste { r.richieste = toccate.richieste }
        return r
    }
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
    /// Quanta parte della scheda copre la prima tinta, da 0 a 100.
    var mix: Int = 50
    /// Il bordo della scheda dei membri, o nulla.
    var bordo: TemaMembro?
    var effettoNome: Profilo.EffettoNome = .nessuno
    var carattereNome: Profilo.CarattereNome = .jakarta
    var anello: Profilo.Anello?
    /// Le canzoni del profilo, fino a 3.
    var inni: [Track] = []
    /// La prima canzone, col nome di quando ce n'era una sola: scriverla lascia solo quella.
    var inno: Track? {
        get { inni.first }
        set { inni = newValue.map { [$0] } ?? [] }
    }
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
    static let spiegazione = "Up to 24 characters: lowercase letters, numbers, periods and underscores."
    /// Le regole e il limite dei cambi, in una riga sola.
    static let inBreve = "Up to 24: lowercase, digits, period and _. Two changes every 14 days."

    /// Cosa non va, in parole semplici; `nil` se è scritto bene.
    static func difetto(_ handle: String) -> String? {
        if handle.isEmpty { return "Write a name" }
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
    /// Vero per chi è entrato con Google o Discord e non ha ancora scelto il suo @nome (ha quello provvisorio del
    /// server): l'app mostra solo `VistaSceltaHandle` finché non lo sceglie.
    var scegliHandle = false
    /// Gli altri modi per entrare: Google collegato, il nome su Discord se è collegato, la password.
    var google = false
    var discord: String?
    var password = false
}

/// Un account esterno che si può collegare a quello di Wavo, per entrare anche da lì.
enum AccountEsterno: String, Hashable {
    case google, discord
    var nome: String { self == .google ? "Google" : "Discord" }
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
    /// Con `ospitiAggiungono`, aggiungono solo gli amici di chi ospita: gli altri entrano e ascoltano.
    var soloAmiciAggiungono = false
    /// Vero se sono amico di chi ospita (conta solo con `soloAmiciAggiungono`).
    var amicoDelPadrone = false
    var sonoIlPadrone = false
    /// Gli amici a cui è già partito l'invito.
    var invitati: Set<String> = []
    /// Il titolo, la riga e se sta fra le stanze pubbliche (bonus dei membri).
    var annuncio = AnnuncioStanza()

    /// Vero se posso mettere brani nella coda: chi ospita sempre, gli altri come vuole chi ospita.
    var possoAggiungere: Bool { sonoIlPadrone || (ospitiAggiungono && (!soloAmiciAggiungono || amicoDelPadrone)) }
}

/// Il titolo di una stanza (da 1 a 40 caratteri), una riga (fino a 80) e se compare in «Rooms for you» nella Home degli
/// altri. Sceglierli viene con qualsiasi sostegno (`Profilo.stanzePubbliche`); una stanza pubblica ha sempre un titolo.
struct AnnuncioStanza: Hashable {
    static let massimoTitolo = 40
    static let massimoRiga = 80

    var titolo = ""
    var riga = ""
    var pubblica = false

    var vuoto: Bool { titolo.trimmingCharacters(in: .whitespaces).isEmpty && riga.trimmingCharacters(in: .whitespaces).isEmpty && !pubblica }
}

/// Entrare in una stanza non riesce perché la stanza non c'è più (o c'è un blocco con chi la ospita: per il server è lo
/// stesso 404). Una scheda di «Rooms for you» che lo riceve si toglie dalla fila.
struct StanzaChiusa: LocalizedError, Hashable {
    var errorDescription: String? { "This room isn't open anymore." }
}

/// Una stanza pubblica in «Rooms for you» (Home) e nella pagina Rooms: chi la ospita, quanti ci sono e cosa suona.
struct StanzaPubblica: Identifiable, Hashable {
    /// Un artista di quello che suona e di quello che viene dopo, con quanti brani ha.
    struct Artista: Hashable { var nome: String; var brani: Int }

    var codice: String
    var titolo: String
    var riga: String
    var ospite: Persona
    var ascoltano: Int
    /// Cosa suona: titolo, primo artista e copertina se c'è.
    var brano: String?
    var artista: String?
    var copertina: URL?
    /// Gli artisti del brano in corso e dei successivi (il più presente prima) e gli album da cui vengono: il Mac li
    /// confronta coi gusti di chi guarda per metterla in ordine (`RoomCloseness`).
    var artisti: [Artista] = []
    var album: [String] = []

    var id: String { codice }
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

/// Quello che una lettura ha trovato, prima di scrivere: ogni raccolta è una riga da scegliere.
struct AnteprimaImportazione: Hashable {
    enum Tipo: Hashable { case playlist, preferiti, album, artisti }
    struct Voce: Identifiable, Hashable {
        var id: String
        var tipo: Tipo
        var nome: String
        /// Brani, album o artisti, secondo il tipo.
        var quanti: Int
        var copertina: URL?
        /// Perché non si può portare (detto in chiaro); `nil` se si può.
        var bloccata: String?
    }
    var voci: [Voce]
    var avvisi: [String] = []
    /// Le righe che si possono scegliere.
    var sceglibili: [Voce] { voci.filter { $0.bloccata == nil } }
}

/// I servizi di musica da cui si importa entrando con il proprio account.
enum ServizioMusica: String, CaseIterable, Identifiable, Hashable {
    case spotify, youtube, apple
    var id: String { rawValue }
    var nome: String {
        switch self {
        case .spotify: "Spotify"
        case .youtube: "YouTube Music"
        case .apple: "Apple Music"
        }
    }
    /// Cosa si porta da lì, detto in breve.
    var cosa: String {
        switch self {
        case .spotify: "Playlists, liked songs, albums and artists"
        case .youtube: "Playlists and liked music"
        case .apple: "Playlists in your library"
        }
    }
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
    /// Le playlist pubbliche (anche degli altri) per pezzo del nome o della descrizione, le più seguite prima.
    /// Con meno di 2 caratteri l'elenco è vuoto.
    func cercaPlaylist(_ testo: String) async throws -> [Raccolta]
    /// Le playlist pubbliche più seguite degli altri, con almeno un brano (la fila sulla Home).
    func playlistPopolari() async throws -> [Raccolta]
    func crea(nome: String) async throws -> Raccolta
    /// Con la descrizione già dentro: una richiesta sola (l'import).
    func crea(nome: String, descrizione: String?) async throws -> Raccolta
    /// Nome, descrizione, visibilità, collaborativa: quello che cambia nella raccolta passata.
    func salva(_ raccolta: Raccolta) async throws
    func impostaCopertina(_ id: String, file: URL?) async throws -> URL?
    func elimina(_ id: String) async throws
    func aggiungi(_ brani: [Track], a id: String) async throws
    func togli(voci: [String], da id: String) async throws
    func sposta(voce: String, dopo: String?, in id: String) async throws
    func preferiti() async throws -> [Track]
    func imposta(preferito: Bool, _ brano: Track) async throws
    /// Tanti cuori insieme (un import): l'ultimo dell'elenco diventa il più recente.
    func importa(preferiti brani: [Track]) async throws
    /// Tanti album salvati e artisti seguiti insieme (un import): l'ultimo di ogni elenco diventa il più recente.
    func importa(album: [Album], artisti: [Artist]) async throws
    func albumSalvati() async throws -> [Album]
    func artistiSeguiti() async throws -> [Artist]
    func imposta(salvato: Bool, _ album: Album) async throws
    func imposta(seguito: Bool, _ artista: Artist) async throws
    /// Gli amici che possono cambiare i brani di una mia playlist a più mani: entrano quelli nuovi, escono gli altri.
    func imposta(collaboratori: [Persona], in id: String) async throws

    // Le copie sull'apparecchio, subito e senza rete: solo per mostrare, mai per decidere cosa scrivere sul server.
    /// Le mie playlist come all'ultima lettura.
    func copiaPlaylist() -> [Raccolta]?
    /// Una playlist come all'ultima lettura, se la si è già vista.
    func copia(playlist id: String) -> Raccolta?
    /// Cuori, album salvati e artisti seguiti come all'ultima lettura.
    func copiaGusti() -> (preferiti: [Track], album: [Album], artisti: [Artist])?
}

extension ServizioLibreria {
    /// Di base niente copie (i dati di prova stanno già in memoria).
    func copiaPlaylist() -> [Raccolta]? { nil }
    func copia(playlist id: String) -> Raccolta? { nil }
    func copiaGusti() -> (preferiti: [Track], album: [Album], artisti: [Artist])? { nil }

    /// Di base uno alla volta, nell'ordine dell'elenco.
    func importa(preferiti brani: [Track]) async throws {
        for brano in brani {
            try Task.checkCancellation()
            try await imposta(preferito: true, brano)
        }
    }

    func importa(album: [Album], artisti: [Artist]) async throws {
        for disco in album {
            try Task.checkCancellation()
            try await imposta(salvato: true, disco)
        }
        for artista in artisti {
            try Task.checkCancellation()
            try await imposta(seguito: true, artista)
        }
    }

    /// Di base crea e poi salva la descrizione.
    func crea(nome: String, descrizione: String?) async throws -> Raccolta {
        var nuova = try await crea(nome: nome)
        if let descrizione, !descrizione.isEmpty {
            nuova.descrizione = descrizione
            try? await salva(nuova)
        }
        return nuova
    }
}

/// Un passo del salvataggio del profilo già arrivato al server: il resto del profilo, o un'immagine (caricata o tolta).
enum PassoSalvataggio: Hashable { case profilo, foto, banner, sfondo }

@MainActor extension ServizioSociale {
    func salva(_ modifica: ModificaProfilo) async throws -> Profilo { try await salva(modifica, passo: { _ in }) }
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
    /// L'anteprima ricca di un link del profilo di quella persona (YouTube, Spotify, SoundCloud), o nulla se non ce n'è.
    func anteprimaLegame(handle: String, url: URL) async -> AnteprimaLegame?
    /// Salva il profilo: prima il resto (una richiesta, tutto o niente), poi le immagini una alla volta. Non è un passo
    /// solo: dopo ogni passo riuscito `passo` lo dice, così se uno dopo fallisce chi chiama sa cosa è già salvato (e non
    /// lo rimanda).
    func salva(_ modifica: ModificaProfilo, passo: (PassoSalvataggio) -> Void) async throws -> Profilo
    func riservatezza() async throws -> Riservatezza
    func salva(_ riservatezza: Riservatezza) async throws
    /// Lo stato scritto col suo orario di scadenza; nil lo toglie. Si salva da solo: un salvataggio del resto del profilo
    /// non lo tocca, così la scadenza non riparte.
    func imposta(stato: StatoScritto?) async throws
    /// La nota veloce: dura 24 ore da adesso (la scadenza la mette il server); nil o vuota la toglie.
    func imposta(nota: String?) async throws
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
    /// Entra con Google nel foglio d'accesso del sistema; torna quando il foglio si chiude.
    func entraConGoogle() async throws
    /// Il primo @nome di chi è entrato con Google o Discord: sostituisce quello provvisorio, e non conta fra i cambi.
    func scegliHandle(_ handle: String) async throws
    /// Collega Google o Discord all'account aperto: si apre il browser e si torna qui quando è fatto.
    func collega(_ esterno: AccountEsterno) async throws
    /// Scollega Google o Discord; non si può se è l'ultimo modo per entrare.
    func scollega(_ esterno: AccountEsterno) async throws
    func esci() async
    /// Cancella l'account e tutto quello che contiene.
    func elimina() async throws
    func handleLibero(_ handle: String) async -> EsitoHandle
}

@MainActor protocol ServizioJam {
    var stato: StatoJam? { get }
    /// Un comando che la stanza non accetta (o che non è partito perché non l'accetterebbe), detto in parole semplici.
    /// La barra del lettore lo mostra per qualche secondo.
    var rifiuto: String? { get }
    func apri() async throws
    /// Apre una stanza col suo titolo, la sua riga e, se pubblica, nei consigliati (con qualsiasi sostegno: senza,
    /// «supporters_only»).
    func apri(annuncio: AnnuncioStanza) async throws
    /// Cambia titolo, riga e pubblica della stanza che ospito.
    func imposta(annuncio: AnnuncioStanza) async throws
    /// Le stanze pubbliche degli altri (al massimo 20, più persone prima, poi le più nuove), con la loro musica. Una
    /// richiesta: la chiede `Scoperta.caricaStanze`, al massimo ogni 30 secondi.
    func stanzePubbliche() async throws -> [StanzaPubblica]
    func entra(codice: String) async throws
    func esci() async
    func aggiungi(_ brani: [Track]) async throws
    func togli(voce: String) async throws
    func imposta(ospitiAggiungono: Bool, ospitiControllano: Bool) async throws
    /// Solo gli amici di chi ospita aggiungono brani (solo chi ospita lo cambia).
    func imposta(soloAmiciAggiungono: Bool) async throws
    func invita(_ persone: [String]) async throws
    /// «Invite to jam»: la jam in cui sono (o una mia, che si apre adesso) e l'invito a quella persona. Non si aggiunge
    /// niente e non cambia la musica: cosa suonare e chi aggiunge brani lo decide chi ospita. Lei entra solo se accetta.
    func invitaInJam(_ persona: Persona) async throws
}

@MainActor protocol ServizioImpostazioni {
    func sorgenti() async -> [VoceSorgente]
    func imposta(sorgente id: String, accesa: Bool) async
    func ordina(sorgenti ids: [String]) async
    func imposta(sorgente id: String, bloccaPubblicita: Bool) async
    func imposta(sorgente id: String, accessoFatto: Bool) async
    /// Legge file esportati o un link pubblico e porta playlist e preferiti nella libreria.
    func importa(file: [URL], link: String?, avanzamento: @escaping @MainActor (Double, String) -> Void) async throws -> EsitoImportazione
    /// Legge file esportati, un link o l'account collegato e dice cosa c'è, senza scrivere niente.
    func anteprimaImportazione(file: [URL], link: String?) async throws -> AnteprimaImportazione
    /// Porta nella libreria solo le righe scelte dell'ultima anteprima.
    func importa(scelte: Set<String>, avanzamento: @escaping @MainActor (Double, String) -> Void) async throws -> EsitoImportazione
    /// Collega l'account di un servizio di musica per importare da lì: si entra nella pagina vera del servizio
    /// (Spotify, YouTube Music) o si dà il permesso di sistema (Apple Music). Nessuna credenziale passa dall'app.
    func collega(musica: ServizioMusica) async throws
    /// Esce dall'account del servizio, per questa importazione e per le prossime.
    func scollega(musica: ServizioMusica) async
    /// Vero se da quel servizio si può già leggere la libreria.
    func collegato(_ musica: ServizioMusica) -> Bool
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
    var gusti: any ServizioGusti = ProvaGusti()
    /// Chi segue chi, le reazioni ai brani, le novità e il registro delle playlist (`ServiziRete.swift`).
    var rete: any ServizioRete = ProvaRete()
    /// «Year in music» condiviso sul profilo (`ServiziRiepilogo.swift`).
    var riepilogo: any ServizioRiepilogo = ProvaRiepilogo()
}
