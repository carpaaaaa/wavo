import PlayerModels
import PlayerWeb
import SwiftUI

/// Le altre versioni del brano che suona solo come anteprima: quelle che ha il sito, anche caricate da altri. Si sceglie
/// quella giusta e suona intera; la scelta si ricorda per quel brano. Si può sempre riaprire e cambiarla: quella che
/// suona adesso ha la spunta.
struct PannelloVersioni: View {
    @Environment(AppModel.self) private var app

    /// Nullo mentre si cerca.
    @State private var versioni: [WebVersion]?
    @State private var nonRiuscita = false
    /// La versione appena scelta, finché parte.
    @State private var inCorso: String?

    private static let altoRiga: CGFloat = 48
    private static let righeInVista: CGFloat = 5.5

    var body: some View {
        let lettore = app.lettore
        Lastra(raggio: 22, galleggia: true) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Other versions").carattere(14, .grassetto).foregroundStyle(Tema.inchiostro)
                    .padding(.horizontal, 4).padding(.bottom, 6)
                contenuto(lettore)
            }
            .padding(12)
            .frame(width: 340)
        }
        .task(id: lettore.corrente?.key) { await cerca(lettore) }
        // quando il brano suona intero il pannello ha fatto il suo
        .onChange(of: lettore.puoCercareVersioni) { _, ancora in if !ancora { app.pannello = nil } }
        // quando suona intera la versione appena scelta, anche (e si riapre quando si vuole)
        .onChange(of: partita(lettore)) { _, si in if si { app.pannello = nil } }
    }

    @ViewBuilder private func contenuto(_ lettore: Lettore) -> some View {
        if nonRiuscita {
            nota("Can't look for versions right now")
        } else if let versioni {
            if versioni.isEmpty {
                nota("No other versions found")
            } else {
                let alto = CGFloat(versioni.count) * Self.altoRiga
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(versioni) { versione in
                            RigaVersione(versione: versione, inCorso: inCorso == versione.id,
                                         suona: inCorso == nil && lettore.videoCorrente == versione.id) {
                                scegli(versione, lettore)
                            }
                        }
                    }
                }
                .scrollIndicators(.never)
                .frame(height: min(alto, Self.righeInVista * Self.altoRiga))
                // chi le ha caricate non è per forza chi ha fatto il brano: lo si dice dove si sceglie
                if versioni.contains(where: { !$0.isOfficial }) {
                    Text("Uploads by other people can differ from the original")
                        .carattere(12).foregroundStyle(Tema.inchiostro2)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 4).padding(.top, 8)
                }
            }
        } else {
            Rotella(colore: Tema.inchiostro3, lato: 18)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 26)
        }
    }

    /// Vero quando la versione appena scelta suona, intera.
    private func partita(_ lettore: Lettore) -> Bool {
        guard let inCorso else { return false }
        return lettore.videoCorrente == inCorso && lettore.suona && !lettore.inCaricamento && !lettore.soloAnteprima
    }

    private func scegli(_ versione: WebVersion, _ lettore: Lettore) {
        // è già quella che suona: niente da rifare
        if versione.id == lettore.videoCorrente, !lettore.soloAnteprima {
            app.pannello = nil
            return
        }
        inCorso = versione.id
        lettore.suonaVersione(versione)
    }

    private func nota(_ testo: String) -> some View {
        Text(testo).carattere(13).foregroundStyle(Tema.inchiostro2)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
    }

    private func cerca(_ lettore: Lettore) async {
        versioni = nil
        nonRiuscita = false
        inCorso = nil
        guard let trovate = await lettore.cercaVersioni() else {
            if !Task.isCancelled { nonRiuscita = true }
            return
        }
        guard !Task.isCancelled else { return }
        versioni = trovate
    }
}

/// Una versione: la copertina, il titolo come lo scrive il sito e sotto chi l'ha caricata.
private struct RigaVersione: View {
    let versione: WebVersion
    let inCorso: Bool
    /// Vero per quella che suona adesso: ha la spunta.
    let suona: Bool
    let scegli: () -> Void

    @Environment(Aspetto.self) private var aspetto
    @Environment(\.colorScheme) private var schema

    @State private var sopra = false

    var body: some View {
        Button(action: scegli) {
            HStack(spacing: 10) {
                // angoli concentrici: il riquadro ha raggio 10 e la copertina sta a 4 dal bordo
                CopertinaViva(url: versione.artwork, raggio: 6)
                    .frame(width: 36, height: 36)
                DueRighe(sopra: versione.title, sotto: sotto)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if inCorso {
                    Rotella(colore: Tema.inchiostro2, lato: 14)
                } else if suona {
                    Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(aspetto.accentoTesto(schema))
                }
            }
            .padding(4)
            .frame(height: 48)
            .background(sopra ? Tema.piano : .clear, in: .rect(cornerRadius: 10, style: .continuous))
            .contentShape(.rect(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { sopra = $0 }
        .accessibilityLabel("\(versione.title), \(versione.artistLine)")
    }

    /// Chi l'ha caricata, e la durata se il sito la dice.
    private var sotto: String {
        guard let ms = versione.durationMs else { return versione.artistLine }
        let secondi = ms / 1000
        return "\(versione.artistLine), \(secondi / 60):" + String(format: "%02d", secondi % 60)
    }
}
