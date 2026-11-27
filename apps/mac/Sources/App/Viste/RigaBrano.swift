import AppKit
import PlayerModels
import SwiftUI

/// Un brano in una lista. Due clic lo fanno partire, con la lista intorno come coda; il tasto destro apre il menu.
///
/// La riga sporge di 10 punti a destra e a sinistra del contenuto: così numeri, copertine e durate stanno
/// sulla stessa linea dei titoli della pagina, e il fondo che compare passando sopra ha aria intorno.
/// Chi la usa mette le righe in una colonna con `.padding(.horizontal, -RigaBrano.sporgenza)`.
struct RigaBrano: View {
    static let sporgenza: CGFloat = 10

    let brano: Track
    /// La lista intorno: diventa la coda quando il brano parte.
    var coda: [Track] = []
    /// Il numero davanti. Senza numero, il tasto per ascoltare compare sopra la copertina.
    var numero: Int? = nil
    var copertina = true
    var artista = true
    var album = true
    /// La colonna «aggiunto da», nelle playlist fatte in più persone.
    var colonnaPersona = false
    var persona: Persona? = nil
    var quando: Date? = nil
    /// Dentro una playlist mia: toglie il brano.
    var togli: (() -> Void)? = nil

    @Environment(AppModel.self) private var app
    @Environment(Aspetto.self) private var aspetto
    @Environment(\.colorScheme) private var schema
    @State private var sopra = false
    @State private var sopraAlbum = false

    private var inCorso: Bool { app.lettore.corrente?.key == brano.key }
    private var piace: Bool { app.lettore.preferiti.contains(brano.key) }
    private var accento: Color { aspetto.accentoTesto(schema) }

    var body: some View {
        HStack(spacing: 12) {
            if let numero {
                segno(numero).frame(width: 24, alignment: .leading)
            }
            if copertina {
                Copertina(url: brano.artwork?.ridotta(a: 250), raggio: 8)
                    .frame(width: 40, height: 40)
                    .overlay { if numero == nil, sopra { tastoSullaCopertina } }
            }
            HStack(spacing: 8) {
                if numero == nil, inCorso { Barre(attive: app.lettore.suona, colore: accento) }
                VStack(alignment: .leading, spacing: 1) {
                    Text(brano.title).carattere(13, .semi).foregroundStyle(inCorso ? accento : Tema.inchiostro).lineLimit(1)
                    if artista {
                        Text(brano.artistLine).carattere(12).foregroundStyle(Tema.inchiostro2).lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if album {
                disco.frame(maxWidth: .infinity, alignment: .leading)
            }
            if colonnaPersona {
                chi.frame(width: 128, alignment: .leading)
            }
            cuore
            Text((brano.duration ?? 0).comeTempo)
                .carattere(12).monospacedDigit()
                .foregroundStyle(Tema.inchiostro2)
                .frame(width: 38, alignment: .trailing)
        }
        .padding(.horizontal, Self.sporgenza)
        .frame(height: copertina ? 52 : 44)
        .background(sopra ? Tema.piano : .clear, in: .rect(cornerRadius: 10, style: .continuous))
        .contentShape(.rect)
        .onHover { sopra = $0 }
        .onTapGesture(count: 2) { suona() }
        .contextMenu { menu }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(brano.title), \(brano.artistLine)")
        .accessibilityAction(named: "Play") { suona() }
    }

    // MARK: Pezzi

    /// Davanti alla riga: il numero, le barrette se è il brano in corso, il tasto per ascoltare passando sopra.
    @ViewBuilder private func segno(_ numero: Int) -> some View {
        if sopra {
            Button { ascoltaOFerma() } label: {
                Icona(inCorso && app.lettore.suona ? "pause.fill" : "play.fill", misura: 12)
                    .foregroundStyle(Tema.inchiostro)
                    .frame(width: 24, height: 28, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(inCorso && app.lettore.suona ? "Pause" : "Play")
        } else if inCorso {
            Barre(attive: app.lettore.suona, colore: accento)
        } else {
            Text("\(numero)").carattere(12).monospacedDigit().foregroundStyle(Tema.inchiostro3)
        }
    }

    private var tastoSullaCopertina: some View {
        Button { ascoltaOFerma() } label: {
            Icona(inCorso && app.lettore.suona ? "pause.fill" : "play.fill", misura: 10, peso: .bold)
                .foregroundStyle(Tema.fondo)
                .offset(x: inCorso && app.lettore.suona ? 0 : 0.5)
                .frame(width: 26, height: 26)
                .background(Tema.inchiostro, in: .circle)
                .frame(width: 40, height: 40)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(inCorso && app.lettore.suona ? "Pause" : "Play")
    }

    @ViewBuilder private var disco: some View {
        if let disco = brano.album {
            Button {
                if let id = disco.id { app.vai(.album(id)) }
            } label: {
                Text(disco.title).carattere(12)
                    .foregroundStyle(sopraAlbum ? Tema.inchiostro : Tema.inchiostro2)
                    .underline(sopraAlbum)
                    .lineLimit(1)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(disco.id == nil)
            .onHover { sopraAlbum = $0 && disco.id != nil }
            .accessibilityLabel("Go to album \(disco.title)")
        }
    }

    @ViewBuilder private var chi: some View {
        if let persona {
            HStack(spacing: 7) {
                Avatar(url: persona.foto, nome: persona.nome, lato: 20, colore: Color(hex: persona.colore))
                Text(persona.nome).carattere(12).foregroundStyle(Tema.inchiostro2).lineLimit(1)
            }
            .help(aggiunta(persona))
            .accessibilityElement()
            .accessibilityLabel(aggiunta(persona))
        }
    }

    private var cuore: some View {
        PulsanteIcona(nome: piace ? "heart.fill" : "heart", etichetta: piace ? "Unlike" : "Like",
                      misura: 13, colore: piace ? accento : Tema.inchiostro2) {
            Scaffale.comune.alternaPreferito(brano, in: app)
        }
        // si vede passando sopra, o sempre se il cuore c'è già; il posto resta suo, così le colonne non si spostano
        .opacity(piace || sopra ? 1 : 0)
    }

    @ViewBuilder private var menu: some View {
        Button("Play") { suona() }
        Button("Play next") { app.lettore.riproduciDopo(brano) }
        Button("Add to queue") { app.lettore.accoda(brano) }
        Menu("Add to playlist") {
            ForEach(Scaffale.comune.mie) { lista in
                Button(lista.titolo) { Scaffale.comune.aggiungi([brano], a: lista.id, in: app) }
            }
        }
        .disabled(Scaffale.comune.mie.isEmpty)
        Divider()
        Button(piace ? "Unlike" : "Like") { Scaffale.comune.alternaPreferito(brano, in: app) }
        Divider()
        Button("Go to album") {
            if let id = brano.album?.id { app.vai(.album(id)) }
        }
        .disabled(brano.album?.id == nil)
        Button("Go to artist") {
            if let id = brano.artists.first?.id { app.vai(.artista(id)) }
        }
        .disabled(brano.artists.first?.id == nil)
        if let togli {
            Divider()
            Button("Remove from playlist", role: .destructive, action: togli)
        }
    }

    // MARK: Azioni

    private func suona() {
        app.lettore.suona(brano, coda: coda)
    }

    private func ascoltaOFerma() {
        if inCorso { app.lettore.alterna() } else { suona() }
    }

    private func aggiunta(_ persona: Persona) -> String {
        guard let quando else { return "Added by \(persona.nome)" }
        let giorno = quando.formatted(.dateTime.day().month(.wide).locale(Locale(identifier: "en_US")))
        return "Added by \(persona.nome) on \(giorno)"
    }
}

/// Quello che si porta in giro trascinando un brano: copertina, titolo e artista su una tessera piccola.
struct BranoInMano: View {
    let brano: Track

    var body: some View {
        HStack(spacing: 10) {
            Copertina(url: brano.artwork?.ridotta(a: 250), raggio: 6).frame(width: 36, height: 36)
            DueRighe(sopra: brano.title, sotto: brano.artistLine)
            Spacer(minLength: 0)
        }
        .padding(4)
        .frame(width: 260)
        .background(Tema.piano, in: .rect(cornerRadius: 10, style: .continuous))
    }
}

/// Quale riga si sta trascinando, per chi riordina una lista.
///
/// Il sistema non avvisa quando un trascinamento finisce fuori dalla lista, e la riga resterebbe segnata per sempre:
/// lo si capisce dal tasto del mouse, che torna su.
@MainActor @Observable
final class Trascinamento {
    private(set) var inMano: String?
    @ObservationIgnored private var giro = 0

    func comincia(_ nome: String) {
        inMano = nome
        giro += 1
        let questo = giro
        Task {
            // il tempo che il trascinamento parta davvero
            try? await Task.sleep(for: .milliseconds(300))
            while NSEvent.pressedMouseButtons & 1 != 0 {
                try? await Task.sleep(for: .milliseconds(100))
            }
            // un attimo dopo il rilascio: prima tocca alla riga che lo riceve
            try? await Task.sleep(for: .milliseconds(150))
            if giro == questo { inMano = nil }
        }
    }

    /// Nella coda il nome di una riga cambia quando scavalca un suo doppione.
    func rinomina(_ nome: String) {
        if inMano != nil { inMano = nome }
    }

    func finisci() {
        inMano = nil
    }
}

/// Il posto di una riga che deve ancora arrivare: le stesse forme, ferme, sul piano.
struct RigaInArrivo: View {
    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Tema.piano).frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 7) {
                Capsule().fill(Tema.piano).frame(width: 180, height: 9)
                Capsule().fill(Tema.piano).frame(width: 110, height: 8)
            }
            Spacer()
        }
        .padding(.horizontal, RigaBrano.sporgenza)
        .frame(height: 52)
        .accessibilityHidden(true)
    }
}
