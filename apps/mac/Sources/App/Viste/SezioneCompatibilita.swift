import PlayerModels
import SwiftUI

/// La compatibilità con un'altra persona, sul suo profilo: una percentuale, una frase, gli artisti e la canzone che
/// avete in comune. Compare solo se l'altra persona condivide i suoi gusti con te (è un'amica o un amico, e ha acceso
/// «Share my taste») e se io ho ascoltato abbastanza da avere i miei: senza uno dei due non si mostra niente.
struct SezioneCompatibilita: View {
    let profilo: Profilo

    @Environment(AppModel.self) private var app
    @Environment(Aspetto.self) private var aspetto
    @Environment(\.colorScheme) private var schema

    var body: some View {
        // i miei gusti li legge la pagina del profilo (`PaginaProfilo`), quelli di questa persona sono già nel profilo
        if let confronto = app.gusti.confronto(con: profilo.gusti, brani: profilo.inni) { tessera(confronto) }
    }

    private func tessera(_ c: ConfrontoGusti) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 18) {
                    Text("\(c.percento)%").carattere(38, .extra, stretto: -0.03).monospacedDigit()
                        .foregroundStyle(aspetto.accentoTesto(schema))
                        .frame(minWidth: 96, alignment: .leading)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Taste match").carattere(15, .grassetto).foregroundStyle(Tema.inchiostro)
                        Text(c.frase).carattere(13).foregroundStyle(Tema.inchiostro2).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                if !c.artisti.isEmpty {
                    FlussoParole(spazio: 6, interlinea: 6) {
                        ForEach(c.artisti.prefix(6), id: \.self) { nome in
                            Text(nome).carattere(12.5, .semi).foregroundStyle(Tema.inchiostro)
                                .padding(.horizontal, 12).frame(height: 28)
                                .background(Tema.fondo, in: .capsule)
                        }
                    }
                }
                if c.brano != nil {
                    Text("You both know").carattere(12.5, .semi).foregroundStyle(Tema.inchiostro2)
                }
            }
            .padding(.top, 18).padding(.horizontal, 18).padding(.bottom, c.brano == nil ? 18 : 10)
            if let brano = c.brano { rigaBrano(brano) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tema.piano, in: .rect(cornerRadius: Tema.raggio, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Taste match \(c.percento) percent. \(c.frase)")
    }

    /// La canzone in comune. Angoli concentrici: la tessera ha raggio 18, la riga sta a 6 dal bordo con raggio 12, la
    /// copertina a 5 dalla riga con raggio 7.
    private func rigaBrano(_ brano: Track) -> some View {
        let questa = app.lettore.corrente == brano
        return HStack(spacing: 10) {
            Copertina(url: brano.artwork, raggio: 7).frame(width: 36, height: 36)
            DueRighe(sopra: brano.title, sotto: brano.artistLine).frame(maxWidth: .infinity, alignment: .leading)
            Button {
                if questa { app.lettore.alterna() } else { app.lettore.suona(brano) }
            } label: {
                Icona(questa && app.lettore.suona ? "pause.fill" : "play.fill", misura: 10, peso: .semibold)
                    .foregroundStyle(Tema.fondo)
                    .offset(x: questa && app.lettore.suona ? 0 : 0.5)
                    .frame(width: 28, height: 28)
                    .background(Tema.inchiostro, in: .circle)
                    .contentShape(.circle)
            }
            .buttonStyle(Premuto())
            .accessibilityLabel(questa && app.lettore.suona ? "Pause" : "Play \(brano.title)")
        }
        .padding(5).padding(.trailing, 5)
        .background(Tema.fondo, in: .rect(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 6).padding(.bottom, 6)
    }
}

/// Una piccola percentuale di compatibilità, per gli elenchi: quieta, sul fondo della pagina dentro a una tessera.
struct PercentualeGusti: View {
    let percento: Int

    var body: some View {
        Text("\(percento)%").carattere(11.5, .grassetto).monospacedDigit()
            .foregroundStyle(Tema.inchiostro)
            .padding(.horizontal, 8).frame(height: 22)
            .background(Tema.fondo, in: .capsule)
            .accessibilityLabel("\(percento) percent taste match")
            .help("Taste match")
    }
}
