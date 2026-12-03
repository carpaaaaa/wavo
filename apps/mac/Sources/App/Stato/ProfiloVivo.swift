import Foundation
import PlayerCloud
import PlayerModels

// Il profilo vivo: lo stato scritto con l'emoji, la nota veloce di 24 ore, cosa sta ascoltando una persona e la stanza
// che ospita. Tutto in un pezzo solo (`Vivo`) che sta su `Profilo`, `Persona` e `AmicoInAscolto`, così le viste lo
// leggono sempre allo stesso modo e i servizi lo riempiono in un punto.

/// Lo stato scritto: un'emoji, poche parole e, a volte, l'ora in cui sparisce da solo.
struct StatoScritto: Hashable {
    /// Quanti caratteri può avere il testo (il limite del server).
    static let massimo = 60

    var emoji = ""
    var testo = ""
    /// Quando sparisce; nullo se resta finché non lo si toglie.
    var scade: Date?

    var vuoto: Bool { emoji.isEmpty && testo.trimmingCharacters(in: .whitespaces).isEmpty }

    /// Vero finché ha qualcosa da dire e non è scaduto. Si controlla anche qui: le copie tenute in memoria non aspettano il server.
    func attivo(_ ora: Date = Date()) -> Bool { !vuoto && (scade.map { $0 > ora } ?? true) }
}

/// La nota veloce sopra la foto: dura 24 ore e la vedono gli amici.
struct NotaVeloce: Hashable {
    static let massimo = 60

    var testo: String
    var scade: Date?

    func attiva(_ ora: Date = Date()) -> Bool {
        !testo.trimmingCharacters(in: .whitespaces).isEmpty && (scade.map { $0 > ora } ?? true)
    }
}

/// Cosa ascolta una persona, con quanto serve per muovere la barra senza richiamare il server: dov'era e quando l'ha detto.
struct AscoltoVivo: Hashable {
    var brano: Track
    var suona: Bool
    /// Dov'era, in secondi, all'istante `aggiornato`.
    var posizione: Double
    var aggiornato: Date

    var durata: Double { brano.duration ?? 0 }

    /// Dov'è arrivato adesso: la posizione di allora più il tempo passato, solo se suona, mai oltre la fine.
    func posizioneOra(_ ora: Date = Date()) -> Double {
        guard suona else { return posizione }
        let avanti = max(0, ora.timeIntervalSince(aggiornato))
        let tanto = posizione + avanti
        return durata > 0 ? min(tanto, durata) : tanto
    }

    /// Arrivato in fondo al brano: da lì in poi non c'è più niente da muovere (si aspetta il prossimo controllo).
    func finito(_ ora: Date = Date()) -> Bool { suona && durata > 0 && posizioneOra(ora) >= durata }

    /// Cosa dire sopra il brano: «Listening now», «Paused» o, se è passato tanto, «Last played» col quando.
    func etichetta(_ ora: Date = Date()) -> String {
        if suona { return "Listening now" }
        let fa = ora.timeIntervalSince(aggiornato)
        if fa < 30 * 60 { return "Paused" }
        let formato = RelativeDateTimeFormatter()
        formato.locale = Locale(identifier: "en_US")
        formato.unitsStyle = .full
        return "Last played " + formato.localizedString(for: aggiornato, relativeTo: ora)
    }
}

/// Tutto il «vivo» di una persona.
struct Vivo: Hashable {
    var stato: StatoScritto?
    var nota: NotaVeloce?
    /// Cosa ascolta, se lo condivide (per gli amici).
    var ascolto: AscoltoVivo?
    /// Il codice della stanza che ospita adesso, se ne ospita una (per gli amici che condividono).
    var stanza: String?
    /// Solo sul mio profilo: vero se condivido quello che ascolto (condivisione accesa e niente sessione privata).
    /// Se no la scheda dell'ascolto non compare nemmeno per me: quello che non vedono gli altri non lo mostro come «live».
    var condivide = true
    /// Vero se adesso posso seguire la sua sessione («Listen along»): lo dice il server, secondo le sue scelte.
    var puoiAscoltare = false

    /// Lo stato di adesso: nullo se non c'è o è scaduto.
    func statoAttivo(_ ora: Date = Date()) -> StatoScritto? { stato.flatMap { $0.attivo(ora) ? $0 : nil } }
    func notaAttiva(_ ora: Date = Date()) -> NotaVeloce? { nota.flatMap { $0.attiva(ora) ? $0 : nil } }
}

// MARK: - Dal server

extension Converti {
    static func stato(_ s: ProfileStatus?) -> StatoScritto? {
        guard let s, s.isActive() else { return nil }
        let stato = StatoScritto(emoji: s.emoji ?? "", testo: s.text, scade: s.expiresAt?.date)
        return stato.vuoto ? nil : stato
    }

    static func nota(_ n: ProfileNote?) -> NotaVeloce? {
        guard let n, n.isActive() else { return nil }
        return NotaVeloce(testo: n.text, scade: n.expiresAt?.date)
    }

    static func ascolto(_ a: NowPlaying?) -> AscoltoVivo? {
        a.map { AscoltoVivo(brano: $0.track, suona: $0.playing, posizione: Double($0.positionMs) / 1000, aggiornato: $0.updatedAt.date) }
    }

    static func vivo(status: ProfileStatus?, note: ProfileNote?, ascolto: NowPlaying? = nil, stanza: JamHint? = nil) -> Vivo {
        Vivo(stato: stato(status), nota: nota(note), ascolto: Self.ascolto(ascolto), stanza: stanza?.code)
    }

    static func vivo(_ voce: ActivityEntry) -> Vivo {
        vivo(status: voce.status, note: voce.note, ascolto: voce.nowPlaying)
    }
}

// MARK: - Il profilo aperto segue gli amici che ascoltano

extension Profilo {
    /// Il profilo di un amico che sta aperto si rinfresca col controllo periodico già in corso (`app.amici`): nessuna
    /// richiesta in più. Se l'amico non compare più fra chi ascolta ha smesso di condividere: l'ascolto sparisce.
    mutating func aggiorna(da amici: [AmicoInAscolto]) {
        guard amicizia == .amico else { return }
        let suo = amici.first { $0.id == id }
        vivo.ascolto = suo?.vivo.ascolto
        ascolta = suo?.brano
        suona = suo?.suona ?? false
        // stato e nota arrivano con le stesse voci; se la voce non c'è si tengono quelli che c'erano
        if let suo {
            vivo.stato = suo.vivo.stato
            vivo.nota = suo.vivo.nota
        }
    }
}
