import SwiftUI

/// Le note veloci degli amici, in una fila sopra la lista: un fumetto sopra ogni foto, come le note di Instagram. Per
/// prima la mia (o il segno per scriverne una), poi gli amici che ne hanno una ancora valida. Le note sparite non ci sono:
/// si controlla anche qui, non solo sul server.
struct StrisciaNote: View {
    let amici: [Persona]

    @Environment(AppModel.self) private var app
    @State private var apertaLaMia = false

    var body: some View {
        let mia = app.profilo?.vivo.notaAttiva()
        let loro = amici.filter { $0.vivo.notaAttiva() != nil }
        // senza amici e senza una mia nota non c'è niente da mostrare: il segno per scriverla sta sul profilo
        if app.profilo != nil, !(amici.isEmpty && mia == nil) {
            VStack(alignment: .leading, spacing: 8) {
                TitoloSezione("Notes")
                ScrollView(.horizontal) {
                    HStack(alignment: .bottom, spacing: 12) {
                        persona(etichetta: "You", nome: app.profilo?.nome ?? "", foto: app.profilo?.foto, colore: app.profilo?.tinta ?? app.aspetto.accentoHex,
                                nota: mia?.testo, segno: mia == nil) { apertaLaMia = true }
                            .popover(isPresented: $apertaLaMia, arrowEdge: .bottom) {
                                NotaRapida(attuale: mia?.testo ?? "") { apertaLaMia = false }
                            }
                        ForEach(loro) { amico in
                            persona(etichetta: amico.nome, nome: amico.nome, foto: amico.foto, colore: amico.colore,
                                    nota: amico.vivo.notaAttiva()?.testo, segno: false) { app.vai(.persona(amico.handle)) }
                        }
                    }
                    .padding(.top, 2)
                }
                .scrollIndicators(.never)
            }
            // solo nelle prove: `PROVA_VIVO_APERTO=nota` disegna il riquadro per scrivere la nota sotto la fila (il vero è una
            // finestra a parte, che gli scatti fuori schermo non prendono)
            .overlay(alignment: .topLeading) {
                if Prova.valore("PROVA_VIVO_APERTO") == "nota" {
                    NotaRapida(attuale: mia?.testo ?? "") {}
                        .background(Tema.fondo, in: .rect(cornerRadius: 14, style: .continuous))
                        .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Tema.filo) }
                        .offset(x: 10, y: 196)
                }
            }
        }
    }

    /// Una persona della fila: il fumetto, la foto, il nome. Premendola si apre il suo profilo (la mia, la nota).
    private func persona(etichetta: String, nome: String, foto: URL?, colore: UInt32, nota: String?, segno: Bool, azione: @escaping () -> Void) -> some View {
        Button(action: azione) {
            VStack(spacing: 2) {
                FumettoNota(testo: nota ?? "Add a note", larghezza: 132, righe: 3, segno: segno, fondo: Tema.piano)
                Avatar(url: foto, nome: nome, lato: 52, colore: Color(hex: colore))
                Text(etichetta).carattere(11.5, .semi).foregroundStyle(Tema.inchiostro2).lineLimit(1)
                    .padding(.top, 4)
            }
            .frame(width: 132)
            .contentShape(.rect)
        }
        .buttonStyle(Premuto())
        .accessibilityLabel(segno ? "Add a note" : "\(etichetta): \(nota ?? "")")
    }
}
