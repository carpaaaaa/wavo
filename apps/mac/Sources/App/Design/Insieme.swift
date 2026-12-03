import SwiftUI

// Le due pillole nella barra del lettore, a destra prima delle icone, per «Listen along»:
// - chi sto seguendo («With Ben», con la croce per smettere), o la frase quando la sua sessione è finita;
// - chi sta seguendo me («3 listening», con le prime foto): premuta, l'elenco «Listening to you».
// La pillola è alta 22 (raggio 11) e le foto 16 a 3 dal bordo: raggio 8, concentriche.

/// Chi sto seguendo adesso, o la frase della sessione appena finita (sparisce da sola dopo un po', o premendola).
struct InsiemeChip: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let insieme = app.insieme
        if let persona = insieme.con {
            // con poco posto nella barra resta la foto con la croce: il nome è nel suggerimento
            ViewThatFits(in: .horizontal) {
                pillola(persona, conNome: true)
                pillola(persona, conNome: false)
            }
            .help("You're listening along with \(persona.nome). Pick a song or skip to listen on your own.")
        } else if let avviso = insieme.avviso {
            Button { insieme.avviso = nil } label: {
                Text(avviso).carattere(11.5, .medio).foregroundStyle(Tema.inchiostro2).lineLimit(1)
                    .padding(.horizontal, 9)
                    .frame(height: 22)
                    .background(Tema.inchiostro.opacity(0.08), in: .capsule)
            }
            .buttonStyle(Premuto())
            .frame(maxWidth: 240, alignment: .leading)
            .task(id: avviso) {
                try? await Task.sleep(for: .seconds(8))
                if insieme.avviso == avviso { insieme.avviso = nil }
            }
        }
    }

    private func pillola(_ persona: Persona, conNome: Bool) -> some View {
        HStack(spacing: 6) {
            Avatar(url: persona.foto, nome: persona.nome, lato: 16, colore: Color(hex: persona.colore))
            if conNome {
                Text("With \(persona.nome)").carattere(11.5, .grassetto).foregroundStyle(Tema.inchiostro2).lineLimit(1)
            }
            Button { app.insieme.smetti() } label: {
                Icona("xmark", misura: 7.5, peso: .bold).foregroundStyle(Tema.inchiostro3)
                    .frame(width: 16, height: 16)
                    .contentShape(.circle)
            }
            .buttonStyle(Premuto())
            .help("Stop listening along")
            .accessibilityLabel("Stop listening along with \(persona.nome)")
        }
        .padding(.leading, 3).padding(.trailing, 4)
        .frame(height: 22)
        .background(Tema.inchiostro.opacity(0.08), in: .capsule)
        .fixedSize()
    }
}

/// Chi sta seguendo la mia sessione: le prime tre foto e quanti sono. Premuta, l'elenco.
struct AscoltatoriChip: View {
    @Environment(AppModel.self) private var app
    @State private var aperto = false

    var body: some View {
        let gente = app.servizi.rete.ascoltatori
        if gente.quanti > 0 {
            Button { aperto.toggle() } label: {
                // con poco posto nella barra (il titolo del brano viene prima): senza la parola, poi solo il numero
                ViewThatFits(in: .horizontal) {
                    pillola(foto: 3, testo: "\(gente.quanti) listening", gente: gente)
                    pillola(foto: 3, testo: "\(gente.quanti)", gente: gente)
                    pillola(foto: 1, testo: "\(gente.quanti)", gente: gente)
                    // nella finestra più stretta non c'è posto: torna allargandola
                    Color.clear.frame(width: 0, height: 22)
                }
            }
            .buttonStyle(Premuto())
            .help(gente.quanti == 1 ? "1 person is listening along with you" : "\(gente.quanti) people are listening along with you")
            .accessibilityLabel(gente.quanti == 1 ? "1 person is listening along with you" : "\(gente.quanti) people are listening along with you")
            .popover(isPresented: $aperto, arrowEdge: .top) { ElencoAscoltatori(gente: gente) { aperto = false } }
        }
    }

    private func pillola(foto: Int, testo: String, gente: Ascoltatori) -> some View {
        HStack(spacing: 6) {
            HStack(spacing: -5) {
                ForEach(gente.persone.prefix(foto)) { persona in
                    Avatar(url: persona.foto, nome: persona.nome, lato: 16, colore: Color(hex: persona.colore))
                        .overlay { Circle().strokeBorder(Tema.fondo, lineWidth: 1.5) }
                }
            }
            Text(testo).carattere(11.5, .grassetto).monospacedDigit().foregroundStyle(Tema.inchiostro2).lineLimit(1)
        }
        .padding(.leading, 3).padding(.trailing, 9)
        .frame(height: 22)
        .background(Tema.inchiostro.opacity(0.08), in: .capsule)
        .contentShape(.capsule)
        .fixedSize()
    }
}

/// «Listening to you»: chi sta seguendo la mia sessione, dal primo arrivato. Una riga apre il suo profilo.
private struct ElencoAscoltatori: View {
    let gente: Ascoltatori
    let chiudi: () -> Void

    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Listening to you").carattere(13, .semi).foregroundStyle(Tema.inchiostro)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(gente.persone) { persona in
                    Button {
                        chiudi()
                        app.vai(.persona(persona.handle))
                    } label: {
                        HStack(spacing: 10) {
                            Avatar(url: persona.foto, nome: persona.nome, lato: 28, colore: Color(hex: persona.colore))
                            DueRighe(sopra: persona.nome, sotto: "@\(persona.handle)")
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 4)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(persona.nome), @\(persona.handle)")
                }
            }
            if gente.quanti > gente.persone.count {
                Text("and \(gente.quanti - gente.persone.count) more").carattere(12).foregroundStyle(Tema.inchiostro2)
            }
        }
        .padding(16)
        .frame(width: 260, alignment: .leading)
    }
}
