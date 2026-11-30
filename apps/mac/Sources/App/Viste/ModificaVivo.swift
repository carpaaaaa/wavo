import PlayerCloud
import PlayerModels
import SwiftUI

// La nota veloce nel foglio per modificare il profilo (scheda Note): una riga che dura 24 ore. Quello che si cambia si
// vede subito sulla scheda a sinistra. Lo stato scritto con l'emoji non c'è più (carpa, 30 novembre): il server lo
// conserva, l'app non lo mostra e non lo scrive.

struct ModificaVivo: View {
    @Binding var vivo: Vivo

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Note").carattere(13, .semi).foregroundStyle(Tema.inchiostro)
                Text("A line above your photo that friends see for 24 hours, then it disappears.")
                    .carattere(12).foregroundStyle(Tema.inchiostro2).fixedSize(horizontal: false, vertical: true)
            }
            Campo(titolo: "A short note", testo: Binding(get: { vivo.nota?.testo ?? "" }, set: { scriviNota($0) }))
            let n = vivo.nota?.testo.count ?? 0
            Text("\(n) of \(NotaVeloce.massimo)").carattere(11.5).monospacedDigit()
                .foregroundStyle(n >= NotaVeloce.massimo ? Tema.inchiostro : Tema.inchiostro3)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.trailing, 6).padding(.top, -6)
        }
    }

    private func scriviNota(_ testo: String) {
        let pulito = String(testo.replacingOccurrences(of: "\n", with: " ").prefix(NotaVeloce.massimo))
        if pulito.trimmingCharacters(in: .whitespaces).isEmpty {
            vivo.nota = nil
        } else {
            // scrivere ricomincia le 24 ore solo quando si salva: qui basta che l'anteprima la mostri
            vivo.nota = NotaVeloce(testo: pulito, scade: vivo.nota?.scade ?? Date().addingTimeInterval(ProfileNote.lifetime))
        }
    }

    // MARK: Salvataggio

    /// Salva la nota solo se è cambiata: un salvataggio del resto del profilo non rimette a correre le sue 24 ore.
    /// Vero se ha scritto qualcosa. Lo stato scritto non si tocca più.
    @MainActor
    static func salva(da prima: Vivo, a dopo: Vivo, servizio: any ServizioSociale) async throws -> Bool {
        guard prima.notaAttiva()?.testo != dopo.notaAttiva()?.testo else { return false }
        try await servizio.imposta(nota: dopo.notaAttiva()?.testo)
        return true
    }
}
