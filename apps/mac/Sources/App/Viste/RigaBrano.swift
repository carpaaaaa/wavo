#if os(macOS)
import AppKit
#else
import UIKit
#endif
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
    /// Per i brani consigliati in fondo a una playlist: il tasto «+» che li aggiunge a quella playlist.
    var aggiungiQui: (() -> Void)? = nil
    /// Chi è questa riga nella scelta di più brani (`SelezioneBrani`): di base il brano, in una playlist la voce, che
    /// distingue anche la stessa canzone messa due volte.
    var idRiga: String? = nil

    @Environment(AppModel.self) private var app
    @Environment(SelezioneBrani.self) private var selezione: SelezioneBrani?
    @Environment(Aspetto.self) private var aspetto
    @Environment(\.colorScheme) private var schema
    @State private var sopra = false
    @State private var sopraAlbum = false
    /// Il selettore «Add to playlist» aperto da questa riga.
    @State private var sceltaAperta = false

    private var inCorso: Bool { app.lettore.corrente?.key == brano.key }
    private var piace: Bool { app.lettore.preferiti.contains(brano.key) }
    private var accento: Color { aspetto.accentoTesto(schema) }
    private var chi: String { idRiga ?? brano.key }
    private var scelta: Bool { selezione?.contiene(chi) ?? false }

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
            // su iPhone le colonne di album e di chi l'ha aggiunto lascerebbero al titolo poche lettere
            if album, !Piattaforma.telefono {
                disco.frame(maxWidth: .infinity, alignment: .leading)
            }
            if colonnaPersona, !Piattaforma.telefono {
                aggiuntoDa.frame(width: 128, alignment: .leading)
            }
            azioni
            Text((brano.duration ?? 0).comeTempo)
                .carattere(12).monospacedDigit()
                .foregroundStyle(Tema.inchiostro2)
                .frame(width: 38, alignment: .trailing)
        }
        .padding(.horizontal, Self.sporgenza)
        .frame(height: copertina ? 52 : 44)
        .background(scelta ? Tema.scelta : sopra ? Tema.piano : .clear, in: .rect(cornerRadius: 10, style: .continuous))
        .contentShape(.rect)
        .onHover { sopra = $0 }
        .sopraInProva(brano, posto: numero ?? coda.firstIndex(of: brano).map { $0 + 1 }, $sopra)
        .tocchi(suona: { if selezione == nil || !SelezioneBrani.conTasti { suona() } }, scegli: { selezione?.clic(chi) })
        .contextMenu {
            if let selezione, selezione.vale(per: chi) {
                MenuBrani(selezione: selezione)
            } else {
                MenuBrano(brano: brano, suona: suona, togli: togli)
            }
        }
        .accessibilityAddTraits(scelta ? .isSelected : [])
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(brano.title), \(brano.artistLine)")
        .accessibilityAction(named: "Play") { suona() }
        // i tasti che compaiono passando sopra, anche per chi non usa il puntatore
        .accessibilityAction(named: "Add to queue") { app.lettore.accoda(brano) }
        .accessibilityAction(named: "Play next") { app.lettore.riproduciDopo(brano) }
        .accessibilityAction(named: "Add to playlist") { sceltaAperta = true }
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
                // con ⌘ o ⇧ il clic sul nome del disco sceglie la riga, non porta via dalla pagina
                if let selezione, SelezioneBrani.conTasti { selezione.clic(chi); return }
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

    @ViewBuilder private var aggiuntoDa: some View {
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

    /// In coda, in una playlist, il cuore. Si vedono passando sopra (il cuore anche sempre, se c'è già); il posto resta
    /// loro, così le colonne non si spostano quando compaiono.
    private var azioni: some View {
        HStack(spacing: 0) {
            #if os(iOS)
            // su iPhone non si passa sopra con il puntatore: coda e playlist stanno nel menu della pressione lunga,
            // e il cuore si vede solo se il brano piace (vuoto non occupa posto)
            if piace {
                PulsanteIcona(nome: "heart.fill", etichetta: "Unlike", misura: 13, colore: accento) {
                    Scaffale.comune.alternaPreferito(brano, in: app)
                }
            }
            #else
            PulsanteCoda(brano: brano, visibile: sopra)
            PulsantePlaylist(brano: brano, aperto: $sceltaAperta, visibile: sopra)
            PulsanteIcona(nome: piace ? "heart.fill" : "heart", etichetta: piace ? "Unlike" : "Like",
                          misura: 13, colore: piace ? accento : Tema.inchiostro2) {
                Scaffale.comune.alternaPreferito(brano, in: app)
            }
            .opacity(piace || sopra ? 1 : 0)
            #endif
            // il «+» dei consigliati sta sempre in vista: è il motivo per cui la riga è lì
            if let aggiungiQui {
                PulsanteIcona(nome: "plus", etichetta: "Add to this playlist", misura: 14, colore: Tema.inchiostro, azione: aggiungiQui)
            }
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

private extension View {
    /// Come si fa partire una riga. Sul Mac col doppio clic (con ⌘ o ⇧ sceglie, non fa partire), e il clic semplice
    /// lascia la scelta di più righe; su iPhone basta un tocco, come in ogni elenco del telefono.
    @ViewBuilder func tocchi(suona: @escaping () -> Void, scegli: @escaping () -> Void) -> some View {
        #if os(iOS)
        onTapGesture(perform: suona)
        #else
        onTapGesture(count: 2, perform: suona)
            .simultaneousGesture(TapGesture().onEnded(scegli))
        #endif
    }
}
