#if os(macOS)
import AppKit
#else
import UIKit
#endif
import PlayerModels
import SwiftUI

// Più brani scelti insieme in una lista, per fare una cosa sola su tutti: ⌘-clic ne aggiunge o ne toglie uno, ⇧-clic
// prende tutti quelli fra l'ultimo scelto e questo. Il clic semplice (e Esc) lascia la scelta. Col destro su una riga
// scelta il menu vale per tutte: ascoltarle, metterle in coda, in una playlist, il cuore, toglierle dalla playlist.
// Col destro su una riga non scelta il menu resta quello del brano solo.

/// Le righe scelte di una lista. Ogni lista ha la sua: si perde cambiando pagina.
@MainActor @Observable
final class SelezioneBrani {
    /// Una riga: `id` distingue anche la stessa canzone messa due volte in una playlist.
    struct Voce: Hashable {
        let id: String
        let brano: Track
    }

    /// Le righe della lista nell'ordine in cui si vedono. Le rimette la lista a ogni disegno: non fa ridisegnare niente.
    @ObservationIgnored var elenco: [Voce] = []
    /// Toglie dalla playlist le righe con questi id, se la lista lo permette (una playlist mia).
    @ObservationIgnored var togli: (([String]) -> Void)?
    private(set) var scelti: Set<String> = []
    /// Da dove parte il ⇧-clic: l'ultima riga toccata col ⌘ o col ⇧.
    @ObservationIgnored private var ancora: String?
    /// L'ultimo clic contato: lo stesso clic può arrivare due volte (dal nome del disco e dalla riga), conta una volta.
    @ObservationIgnored private var ultimoEvento: TimeInterval?

    /// Vero se il clic di adesso sceglie (⌘ o ⇧) invece di fare la cosa solita (aprire il disco, far partire il brano).
    static var conTasti: Bool { !NSEvent.modifierFlags.intersection([.command, .shift]).isEmpty }

    func contiene(_ id: String) -> Bool { scelti.contains(id) }

    /// Le righe scelte che ci sono ancora, nell'ordine della lista.
    var voci: [Voce] { elenco.filter { scelti.contains($0.id) } }
    var brani: [Track] { voci.map(\.brano) }
    /// Vero se il menu di questa riga vale per più brani.
    func vale(per id: String) -> Bool { scelti.contains(id) && voci.count > 1 }

    /// ⌘-clic: la riga entra o esce dalla scelta.
    func alterna(_ id: String) {
        if scelti.contains(id) { scelti.remove(id) } else { scelti.insert(id) }
        ancora = id
    }

    /// ⇧-clic: tutte le righe fra l'ancora e questa (comprese). Senza ancora, solo questa.
    func estendi(a id: String) {
        guard let ancora, let da = elenco.firstIndex(where: { $0.id == ancora }), let a = elenco.firstIndex(where: { $0.id == id }) else {
            scelti = [id]
            self.ancora = id
            return
        }
        scelti = Set(elenco[min(da, a)...max(da, a)].map(\.id))
    }

    func svuota() {
        guard !scelti.isEmpty else { return }
        scelti = []
        ancora = nil
    }

    /// Il clic arrivato su una riga: ⌘ e ⇧ cambiano la scelta, il clic semplice la lascia.
    func clic(_ id: String) {
        #if os(macOS)
        if let evento = NSApp.currentEvent?.timestamp {
            if evento == ultimoEvento { return }
            ultimoEvento = evento
        }
        #endif
        let tasti = NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if tasti.contains(.shift) { estendi(a: id) }
        else if tasti.contains(.command) { alterna(id) }
        else { svuota() }
    }
}

extension View {
    /// Le righe di questa lista si possono scegliere in tante: la scelta passa alle righe e Esc la lascia.
    /// `elenco` sono le righe come si vedono (filtrate, nell'ordine della pagina).
    func sceltaMultipla(_ selezione: SelezioneBrani, _ elenco: [SelezioneBrani.Voce],
                        togli: (([String]) -> Void)? = nil) -> some View {
        selezione.elenco = elenco
        selezione.togli = togli
        return environment(selezione)
            // solo nelle prove: `PROVA_SCELTI=2,3,5` sceglie quelle righe (contate da 1), come dopo tre ⌘-clic
            .onAppear {
                guard let prova = Prova.valore("PROVA_SCELTI") else { return }
                for posto in prova.split(separator: ",").compactMap({ Int($0) }) where elenco.indices.contains(posto - 1) {
                    selezione.alterna(elenco[posto - 1].id)
                }
            }
            .background {
                if !selezione.scelti.isEmpty {
                    Button("Deselect") { selezione.svuota() }
                        .keyboardShortcut(.cancelAction)
                        .opacity(0)
                        .frame(width: 0, height: 0)
                        .accessibilityHidden(true)
                }
            }
    }
}

/// Il menu di più brani scelti insieme: le stesse voci del brano solo, per tutti (vedi `MenuBrano`).
struct MenuBrani: View {
    let selezione: SelezioneBrani

    @Environment(AppModel.self) private var app

    var body: some View {
        let brani = selezione.brani
        let scaffale = Scaffale.comune
        let liste = scaffale.modificabili(io: app.servizi.account.account?.id)
        let piacciono = brani.allSatisfy { app.lettore.preferiti.contains($0.key) }
        Button("Play \(brani.count) songs") { scaffale.suona(brani, in: app) }
        // dopo quello in corso, nell'ordine della lista: messi uno dopo l'altro a partire dall'ultimo
        Button("Play next") { for brano in brani.reversed() { app.lettore.riproduciDopo(brano) } }
        // in coda escono nell'ordine in cui si aggiungono
        Button("Add to queue") { for brano in brani { app.lettore.accoda(brano) } }
        Menu("Add to playlist") {
            ForEach(liste) { lista in
                // quelli che ci sono già non entrano una seconda volta; se ci sono tutti la playlist è segnata
                let nuovi = brani.filter { !scaffale.contiene($0, in: lista) }
                if nuovi.isEmpty {
                    Button {} label: { Label(lista.titolo, systemImage: "checkmark") }
                        .disabled(true)
                } else {
                    Button(lista.titolo) { scaffale.aggiungi(nuovi, a: lista.id, in: app) }
                }
            }
            if !liste.isEmpty { Divider() }
            Button("New playlist…") { app.foglio = .nuovaPlaylistCon(brani) }
        }
        Divider()
        Button(piacciono ? "Unlike" : "Like") {
            // il cuore va a tutti: a quelli che non l'hanno, o via da tutti se ce l'hanno già tutti
            for brano in brani where app.lettore.preferiti.contains(brano.key) == piacciono {
                scaffale.alternaPreferito(brano, in: app)
            }
        }
        if let togli = selezione.togli {
            Divider()
            Button("Remove from playlist", role: .destructive) {
                let ids = selezione.voci.map(\.id)
                selezione.svuota()
                togli(ids)
            }
        }
    }
}
