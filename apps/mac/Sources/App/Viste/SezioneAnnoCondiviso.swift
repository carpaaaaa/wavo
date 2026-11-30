import PlayerCloud
import SwiftUI

/// La «Copertina» sul profilo (carpa, 30 novembre: strada A): il Year in music che la persona ha condiviso, la scheda
/// vera in piccolo nella colonna accanto alla scheda del profilo, con tre righe a lato. Premendola si apre intera.
/// Non c'è niente se la persona non l'ha condivisa, o se l'ha condivisa solo con gli amici e io non lo sono.
struct SezioneAnnoCondiviso: View {
    let profilo: Profilo
    let scheda: Recap

    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var schema
    @State private var aperta = false
    @State private var sopra = false

    /// La scheda vera è 1080 per 1440: qui alta 248 punti.
    private let scala: CGFloat = 0.172

    /// La scheda da mostrare sul profilo: la mia, o quella dell'altro se la posso vedere. La legge la pagina del profilo
    /// (un `.task` su una vista vuota non parte).
    static func leggi(_ profilo: Profilo, _ app: AppModel) async -> Recap? {
        profilo.amicizia == .io ? (try? await app.servizi.riepilogo.mio()) ?? nil : await app.servizi.riepilogo.di(handle: profilo.handle)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TitoloSezione(RiepilogoCondiviso.titoloSezione(scheda))
            HStack(alignment: .top, spacing: 20) {
                Button { aperta = true } label: { miniatura(scheda) }
                    .buttonStyle(Premuto())
                    .onHover { sopra = $0 }
                    .accessibilityLabel("\(RiepilogoCondiviso.titoloSezione(scheda)), open the card")
                lato(scheda)
            }
        }
        .sheet(isPresented: $aperta) {
            SchedaAnnoAperta(scheda: scheda, nome: profilo.nome, mia: profilo.amicizia == .io) { aperta = false }
        }
    }

    private func miniatura(_ scheda: Recap) -> some View {
        SchedaAnno(dati: RiepilogoCondiviso.dati(scheda), stile: schema == .dark ? .scuro : .chiaro, accento: app.aspetto.accentoHex)
            .frame(width: SchedaAnno.larghezza, height: SchedaAnno.altezza)
            .scaleEffect(scala, anchor: .topLeading)
            .frame(width: SchedaAnno.larghezza * scala, height: SchedaAnno.altezza * scala, alignment: .topLeading)
            // angoli: la scheda vera ha i pannelli a raggio 44 a 64 dal bordo; ridotta, 14 fuori sta bene attorno
            .clipShape(.rect(cornerRadius: 14, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Tema.filo) }
            .offset(y: sopra ? -3 : 0)
            .animation(Tema.breve, value: sopra)
            .accessibilityElement(children: .ignore)
    }

    /// Tre righe a lato: tipo, primo artista, prima canzone (quelle che ci sono).
    private func lato(_ scheda: Recap) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if let tipo = scheda.listener.flatMap({ RiepilogoCondiviso.tipi[$0] }) { riga(tipo.titolo, tipo.frase) }
            if let artista = scheda.topArtists?.first { riga(artista, "Top artist") }
            if let canzone = scheda.topSongs?.first { riga(canzone.title, canzone.artist.isEmpty ? "Top song" : "Top song, \(canzone.artist)") }
            if profilo.amicizia == .io {
                Pillola(titolo: "Edit", quieta: true) { app.vai(.annoInMusica) }
                    .padding(.top, 2)
            }
        }
        .padding(.top, 4)
        .frame(maxWidth: 280, alignment: .leading)
    }

    private func riga(_ sopra: String, _ sotto: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(sopra).carattere(15, .grassetto, stretto: -0.01).foregroundStyle(Tema.inchiostro).lineLimit(1)
            Text(sotto).carattere(12.5).foregroundStyle(Tema.inchiostro2).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

}

/// La scheda intera, aperta dal profilo.
struct SchedaAnnoAperta: View {
    let scheda: Recap
    let nome: String
    let mia: Bool
    let chiudi: () -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var schema
    private let scala: CGFloat = 0.42

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Text(mia ? "Your \(RiepilogoCondiviso.titoloSezione(scheda))" : "\(nome), \(RiepilogoCondiviso.titoloSezione(scheda))")
                    .carattere(17, .grassetto, stretto: -0.01).foregroundStyle(Tema.inchiostro).lineLimit(1)
                Spacer(minLength: 12)
                PulsanteIcona(nome: "xmark", etichetta: "Close", misura: 13, lato: 30) { chiudi() }
                    .keyboardShortcut(.cancelAction)
            }
            SchedaAnno(dati: RiepilogoCondiviso.dati(scheda), stile: schema == .dark ? .scuro : .chiaro, accento: app.aspetto.accentoHex)
                .frame(width: SchedaAnno.larghezza, height: SchedaAnno.altezza)
                .scaleEffect(scala, anchor: .topLeading)
                .frame(width: SchedaAnno.larghezza * scala, height: SchedaAnno.altezza * scala, alignment: .topLeading)
                .clipShape(.rect(cornerRadius: 22, style: .continuous))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(AnnoTesti.parlato(RiepilogoCondiviso.dati(scheda)))
        }
        .padding(20)
        .frame(width: SchedaAnno.larghezza * scala + 40)
        .background(Tema.fondo)
    }
}
