import PlayerModels
import SwiftUI

// Le reazioni ai brani: il segno piatto, il piccolo contatore, il selettore in fila e il pulsante sulla riga di un
// amico che suona. Leggero: niente coriandoli, niente animazioni lunghe.

/// Il segno di una reazione: un simbolo pieno, piatto, del suo colore.
struct SegnoReazione: View {
    let reazione: Reazione
    var misura: CGFloat = 12.5
    @Environment(Aspetto.self) private var aspetto
    @Environment(\.colorScheme) private var schema

    var body: some View {
        Image(systemName: reazione.simbolo)
            .font(.system(size: misura, weight: .semibold))
            .foregroundStyle(reazione.colore(accento: aspetto.accentoTesto(schema)))
            .accessibilityHidden(true)
    }
}

/// Un contatore piccolo: il segno e, se serve, quante volte. Raggio pieno: la chip è alta 22, il segno sta a 4 dal bordo.
struct ChipReazione: View {
    let reazione: Reazione
    var quante: Int?

    var body: some View {
        HStack(spacing: 4) {
            SegnoReazione(reazione: reazione, misura: 11)
            if let quante { Text("\(quante)").carattere(11.5, .grassetto).monospacedDigit().foregroundStyle(Tema.inchiostro2) }
        }
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background(Tema.inchiostro.opacity(0.08), in: .capsule)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(reazione.nome)" + (quante.map { ", \($0)" } ?? ""))
    }
}

/// Le reazioni arrivate al brano che sto ascoltando, accanto al titolo nella barra del lettore. Niente se nessuno ha reagito.
struct ReazioniRicevuteChip: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let rete = app.servizi.rete
        // una reazione vale per il brano a cui è arrivata: cambiato brano, spariscono (il prossimo controllo le rilegge)
        if rete.disponibile, let ricevute = rete.ricevute,
           ricevute.brano == "*" || ricevute.brano == app.lettore.corrente?.key {
            // una pillola sola, stretta: i primi segni uno accanto all'altro e il totale; il dettaglio sta nel suggerimento
            HStack(spacing: 3) {
                ForEach(ricevute.ordinate.prefix(3)) { voce in SegnoReazione(reazione: voce.reazione, misura: 11) }
                Text("\(ricevute.totale)").carattere(11.5, .grassetto).monospacedDigit().foregroundStyle(Tema.inchiostro2).padding(.leading, 2)
            }
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(Tema.inchiostro.opacity(0.08), in: .capsule)
            .fixedSize()
            .help(ricevute.ordinate.map { "\($0.quante) \($0.reazione.nome)" }.joined(separator: ", "))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Reactions to this song: " + ricevute.ordinate.map { "\($0.quante) \($0.reazione.nome)" }.joined(separator: ", "))
        }
    }
}

/// I sette segni in fila su una pillola: sceglierne uno reagisce, premere quello dato lo toglie.
struct SelettoreReazioni: View {
    let scelta: Reazione?
    let alScegliere: (Reazione?) -> Void

    @State private var sopra: Reazione?

    var body: some View {
        // la pillola è alta 38 e i bottoni 34 a 2 dal bordo: raggio pieno fuori, 17 dentro
        HStack(spacing: 0) {
            ForEach(Reazione.allCases) { reazione in
                Button { alScegliere(scelta == reazione ? nil : reazione) } label: {
                    SegnoReazione(reazione: reazione, misura: 15)
                        .frame(width: 34, height: 34)
                        .background(scelta == reazione ? Tema.inchiostro.opacity(0.12) : (sopra == reazione ? Tema.inchiostro.opacity(0.06) : .clear), in: .circle)
                        .contentShape(.circle)
                }
                .buttonStyle(Premuto())
                .onHover { dentro in if dentro { sopra = reazione } else if sopra == reazione { sopra = nil } }
                .help(scelta == reazione ? "Remove \(reazione.nome)" : reazione.nome)
                .accessibilityLabel(reazione.nome)
                .accessibilityAddTraits(scelta == reazione ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Tema.fondo, in: .capsule)
        .overlay { Capsule().strokeBorder(Tema.filo) }
    }
}

/// Il pulsante sulla riga di un amico che suona: mostra la mia reazione (o un segno vuoto) e, premuto, apre il selettore
/// al suo posto, verso sinistra, sopra la riga. Si chiude scegliendo, premendolo di nuovo o uscendone col puntatore.
/// Non compare se il server non conosce le reazioni o se quella persona le ha spente.
struct PulsanteReazione: View {
    let amico: Persona
    let brano: Track
    var lato: CGFloat = 30
    /// Con le reazioni spente lascia il posto vuoto (le colonne di un elenco restano allineate); falso dove sta da solo.
    var riservaPosto = true

    @Environment(AppModel.self) private var app
    @State private var aperto: Bool
    @State private var avviso: String?
    @State private var chiusura: Task<Void, Never>?

    init(amico: Persona, brano: Track, lato: CGFloat = 30, riservaPosto: Bool = true) {
        self.amico = amico
        self.brano = brano
        self.lato = lato
        self.riservaPosto = riservaPosto
        // solo nelle prove: `PROVA_SELETTORE=<handle>` tiene aperto il selettore di quella persona
        _aperto = State(initialValue: Prova.valore("PROVA_SELETTORE") == amico.handle)
    }

    var body: some View {
        let rete = app.servizi.rete
        if rete.disponibile, rete.puoReagire(a: amico.id) {
            let mia = rete.reazione(di: amico.id, brano: brano.key)
            Button { withAnimation(Tema.breve) { aperto.toggle() } } label: {
                Group {
                    if let mia { SegnoReazione(reazione: mia, misura: 13) } else { Icona("face.smiling", misura: 14, peso: .regular).foregroundStyle(Tema.inchiostro2) }
                }
                .frame(width: lato, height: lato)
                .background(Tema.inchiostro.opacity(mia == nil ? 0.06 : 0.1), in: .circle)
                .contentShape(.circle)
            }
            .buttonStyle(Premuto())
            .opacity(aperto ? 0 : 1)
            .frame(width: lato, height: lato)
            .overlay(alignment: .trailing) {
                if aperto {
                    SelettoreReazioni(scelta: mia) { scelta in
                        withAnimation(Tema.breve) { aperto = false }
                        Task {
                            do {
                                try await rete.reagisci(a: amico, brano: brano, con: scelta)
                            } catch {
                                withAnimation(Tema.breve) { avviso = error.localizedDescription }
                                try? await Task.sleep(for: .seconds(3.5))
                                withAnimation(Tema.breve) { avviso = nil }
                            }
                        }
                    }
                    .fixedSize()
                    .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .trailing)))
                    .onHover { dentro in
                        chiusura?.cancel()
                        if !dentro {
                            chiusura = Task {
                                try? await Task.sleep(for: .milliseconds(450))
                                if !Task.isCancelled { withAnimation(Tema.breve) { aperto = false } }
                            }
                        }
                    }
                } else if let avviso {
                    // il rifiuto del server, detto in una riga sopra il pulsante: sparisce da solo
                    Text(avviso).carattere(11.5, .semi).foregroundStyle(Tema.inchiostro)
                        .padding(.horizontal, 12).frame(height: 30)
                        .background(Tema.fondo, in: .capsule)
                        .overlay { Capsule().strokeBorder(Tema.filo) }
                        .fixedSize()
                        .transition(.opacity)
                }
            }
            .zIndex(aperto ? 2 : 0)
            .help(mia.map { "You reacted: \($0.nome)" } ?? "React to this song")
            .accessibilityLabel(mia.map { "Your reaction: \($0.nome). Change" } ?? "React to \(amico.nome)'s song")
        } else if rete.disponibile, riservaPosto {
            // chi ha spento le reazioni lascia il posto vuoto: le colonne delle righe restano allineate
            Color.clear.frame(width: lato, height: lato).accessibilityHidden(true)
        }
    }
}
