import PlayerModels
import SwiftUI

// Il registro di una playlist a più mani: chi ha aggiunto, tolto o spostato brani, chi è entrato o uscito. Sta in una
// scheda accanto ai brani, solo per il proprietario e i collaboratori.

enum SchedaPlaylist: Hashable { case brani, attivita }

extension Raccolta {
    /// La pagina ha un registro: una playlist a più mani che vedo da dentro (mia, o di cui sono collaboratore).
    func haRegistro(io: String?) -> Bool {
        guard tipo == .playlist, collaborativa || !collaboratori.isEmpty else { return false }
        return mia || collaboratori.contains { $0.id == io }
    }
}

/// L'interruttore fra i brani e il registro, sopra l'elenco. Non c'è dove il registro non c'è.
struct SelettoreRegistro: View {
    let raccolta: Raccolta
    @Binding var scheda: SchedaPlaylist

    @Environment(AppModel.self) private var app

    var body: some View {
        if raccolta.haRegistro(io: app.servizi.account.account?.id), app.servizi.rete.disponibile {
            HStack {
                SegmentiPiano(voci: [(SchedaPlaylist.brani, "Songs"), (.attivita, "Activity")], scelta: $scheda)
                    .frame(width: 220)
                Spacer(minLength: 0)
            }
        }
    }
}

/// Le righe del registro, dalla più recente: foto, frase, quando.
struct RegistroPlaylist: View {
    let id: String

    @Environment(AppModel.self) private var app
    @State private var voci: [VoceAttivita] = []
    @State private var dopo: String?
    @State private var finito = false
    @State private var errore: String?
    @State private var inCorso = false

    var body: some View {
        VStack(spacing: 2) {
            ForEach(voci) { voce in riga(voce) }
            if dopo != nil {
                Color.clear.frame(height: 1).onAppear { Task { await carica() } }
            }
            if finito, voci.isEmpty, errore == nil {
                Text("Nothing yet. What you and your collaborators add, remove and move shows up here.")
                    .carattere(13).foregroundStyle(Tema.inchiostro2).multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity).padding(.top, 60)
            }
            if let errore { RigaAvviso(errore, centrato: true).padding(.top, 30) }
        }
        .task { await carica() }
    }

    private func riga(_ voce: VoceAttivita) -> some View {
        HStack(spacing: 12) {
            Button {
                if let handle = voce.persona?.handle { app.vai(.persona(handle)) }
            } label: {
                Avatar(url: voce.persona?.foto, nome: voce.persona?.nome ?? "?", lato: 34, colore: Color(hex: voce.persona?.colore ?? app.aspetto.accentoHex))
            }
            .buttonStyle(.plain)
            .disabled(voce.persona == nil)
            VStack(alignment: .leading, spacing: 1) {
                Text(voce.frase).carattere(13, .semi).foregroundStyle(Tema.inchiostro).lineLimit(1)
                if let dettaglio = voce.dettaglio {
                    Text(dettaglio).carattere(12).foregroundStyle(Tema.inchiostro2).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(voce.quando.comeFa).carattere(12).foregroundStyle(Tema.inchiostro3)
        }
        .padding(.horizontal, 8)
        .frame(height: 52)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(voce.frase), \(voce.quando.comeFa)")
    }

    private func carica() async {
        guard !inCorso, !finito else { return }
        inCorso = true
        defer { inCorso = false }
        do {
            let pagina = try await app.servizi.rete.attivita(playlist: id, dopo: dopo)
            voci += pagina.voci.filter { nuova in !voci.contains { $0.id == nuova.id } }
            dopo = pagina.dopo
            if pagina.dopo == nil { finito = true }
            errore = nil
        } catch {
            errore = error.localizedDescription
            dopo = nil
            finito = true
        }
    }
}
