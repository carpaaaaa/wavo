import AppKit
import SwiftUI

/// Il punto d'avvio. Di norma parte l'app; con la variabile `SCATTO` disegna invece la finestra fuori dallo
/// schermo, la salva come immagine ed esce: serve a controllare l'aspetto senza aprire niente sul Mac di chi lavora.
@main
enum Avvio {
    static func main() {
        #if DEBUG
        // prova dell'importazione senza finestre: legge il file, confronta col catalogo, scrive il resoconto
        if let file = ProcessInfo.processInfo.environment["PROVA_IMPORTA_FILE"] { Importazione.provaSenzaFinestre(file: file) }
        #endif
        if let percorso = ProcessInfo.processInfo.environment["SCATTO"] {
            Scatto.esegui(percorso: percorso)
        } else {
            PlayerApp.main()
        }
    }
}

struct PlayerApp: App {
    @State private var app = AppModel()

    var body: some Scene {
        WindowGroup {
            Finestra()
                .environment(app)
                .environment(app.aspetto)
                .preferredColorScheme(app.aspetto.schema)
                .frame(minWidth: 1080, minHeight: 680)
                // col server: le classifiche per la Home, il controllo del server e la sessione salvata; senza,
                // il mondo di prova
                .task { if Server.scelto { await Server.comune.avvia(app) } else { await Dimostrazione.carica(in: app) } }
                // il ritorno dal browser dopo Discord: `<schema>://accesso?ticket=…` o `<schema>://discord?ticket=…`
                .onOpenURL { Server.comune.apri($0) }
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
        }
        // gli indirizzi dell'app arrivano alla finestra che c'è, senza aprirne un'altra
        .handlesExternalEvents(matching: ["*"])
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 800)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("Playback") {
                Button(app.lettore.suona ? "Pause" : "Play") { app.lettore.alterna() }
                    .keyboardShortcut(.space, modifiers: [])
                Button("Next") { app.lettore.avanti() }.keyboardShortcut(.rightArrow, modifiers: .command)
                Button("Previous") { app.lettore.indietro() }.keyboardShortcut(.leftArrow, modifiers: .command)
                Divider()
                Button("Lyrics") { if app.lettore.haBrano { app.testoAperto.toggle() } }.keyboardShortcut("l", modifiers: .command)
            }
        }
    }
}

/// Disegna la finestra fuori dallo schermo e la salva. Variabili: `SCATTO` (dove salvare), `SCATTO_TEMA`
/// (`chiaro`, `scuro`), `SCATTO_MISURA` (`1280x800`), `SCATTO_RICERCA` (il testo nel campo di ricerca) e
/// `SCATTO_VISTA`: `home`, `testo`, `suono`, `profilo`, `cerca`, `libreria`, `amici`, `classifica`, `impostazioni`,
/// `playlist:<id>`, `album:<id>`, `artista:<id>`, `persona:<handle>`, `pannello:coda`, `pannello:jam`, `accesso`,
/// e per i fogli (disegnati da soli, al centro) `foglio:modificaProfilo`, `foglio:importa`, `foglio:nuovaPlaylist`,
/// `foglio:playlist:<id>`.
@MainActor
enum Scatto {
    static func esegui(percorso: String) {
        let ambiente = ProcessInfo.processInfo.environment
        let applicazione = NSApplication.shared
        applicazione.setActivationPolicy(.accessory)

        let modello = AppModel()
        let scuro = ambiente["SCATTO_TEMA"] != "chiaro"
        let misura = (ambiente["SCATTO_MISURA"] ?? "1280x800").split(separator: "x").compactMap { Double($0) }
        let riquadro = NSRect(x: -30000, y: -30000, width: misura.first ?? 1280, height: misura.last ?? 800)

        let finestra = NSWindow(contentRect: riquadro, styleMask: [.borderless], backing: .buffered, defer: false)
        finestra.appearance = NSAppearance(named: scuro ? .darkAqua : .aqua)
        finestra.ignoresMouseEvents = true
        let vista = ambiente["SCATTO_VISTA"] ?? "home"
        let parti = vista.split(separator: ":", maxSplits: 1).map(String.init)
        let argomento = parti.count > 1 ? parti[1] : ""
        finestra.contentView = NSHostingView(rootView: Group {
            if parti[0] == "foglio" {
                // un foglio vero è una finestra a parte: qui lo si disegna da solo, al centro
                ZStack {
                    Tema.fondo
                    Group {
                        if argomento == "modificaProfilo" { FoglioModificaProfilo() }
                        else if argomento == "importa" { FoglioImporta() }
                        else if argomento == "nuovaPlaylist" { FoglioPlaylist(id: nil) }
                        else { FoglioPlaylist(id: argomento.split(separator: ":").last.map(String.init)) }
                    }
                    .background(Tema.fondo, in: .rect(cornerRadius: 16))
                    .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(Tema.filo) }
                }
            } else if parti[0] == "accesso" {
                VistaAccesso()
            } else {
                Finestra()
            }
        }
        .environment(modello)
        .environment(modello.aspetto)
        .environment(\.colorScheme, scuro ? .dark : .light))
        finestra.orderFrontRegardless()

        Task {
            // negli scatti niente motore: il tempo scorre per finta e non suona niente.
            // Con `SCATTO_MOTORE=1` invece parte il motore vero, in silenzio, e accanto all'immagine si scrive
            // un file .json con quello che è successo: serve a provare che un brano parte davvero.
            let vero = ambiente["SCATTO_MOTORE"] == "1"
            modello.lettore.perFinta = !vero
            modello.lettore.inSilenzio = vero
            // Con `SCATTO_SERVER=1` (e `SERVER` con l'indirizzo) i dati sono quelli veri: la prova del server crea
            // gli account, fa ogni passo e scrive accanto all'immagine un .json con quello che è tornato.
            // Senza, il mondo di prova di sempre.
            if Server.scelto { await ProvaServer.esegui(modello, percorso: percorso, vista: parti[0]) } else { await Dimostrazione.carica(in: modello) }
            // `SCATTO_BRANO` sceglie quale brano delle classifiche far partire (di serie il primo)
            let posto = Int(ambiente["SCATTO_BRANO"] ?? "") ?? 0
            let partenza = Date()
            if modello.perTe.indices.contains(posto) { modello.lettore.suona(modello.perTe[posto], coda: modello.perTe) }
            if vero {
                // quanto ci vuole perché il brano si senta: il primo istante in cui la posizione supera due decimi
                let attesa = Double(ambiente["SCATTO_ATTESA"] ?? "") ?? 14
                var primoSuono: Double?
                while Date().timeIntervalSince(partenza) < attesa {
                    if primoSuono == nil, !modello.lettore.inCaricamento, modello.lettore.posizioneOra() > 0.2 {
                        primoSuono = Date().timeIntervalSince(partenza) - modello.lettore.posizioneOra()
                    }
                    try? await Task.sleep(for: .milliseconds(50))
                }
                let l = modello.lettore
                let fatti: [String: Any] = ["brano": l.corrente?.title ?? "", "artista": l.corrente?.artistLine ?? "", "suona": l.suona,
                                            "inCaricamento": l.inCaricamento, "posizione": l.posizioneOra(), "durata": l.durata,
                                            "avviso": l.avviso ?? "", "righeTesto": l.righe.count, "paroleVere": l.paroleVere,
                                            "sorgente": l.sorgenteCorrente ?? "", "anteprima": l.soloAnteprima,
                                            "secondiAlPrimoSuono": primoSuono ?? -1]
                try? JSONSerialization.data(withJSONObject: fatti, options: [.prettyPrinted, .sortedKeys])
                    .write(to: URL(fileURLWithPath: percorso + ".json"))
            }
            if !vero { modello.lettore.cerca(a: 4.6) }
            if let ricerca = ambiente["SCATTO_RICERCA"] { modello.ricerca = ricerca }
            // col server `playlist:prova` e `persona:prova` sono la playlist e l'amico appena creati dalla prova
            let argomento = Server.scelto ? ProvaServer.creato(argomento) : argomento
            switch parti[0] {
            case "testo": modello.testoAperto = true
            case "suono":
                modello.vai(.suono)
                if let curva = modello.suono.curve.first(where: { $0.id == "electronic" }) { modello.suono.applica(curva) }
            case "profilo": modello.vai(.profilo)
            case "cerca": modello.vai(.cerca)
            case "libreria": modello.vai(.libreria)
            case "amici": modello.vai(.amici)
            case "classifica": modello.vai(.classifica)
            case "impostazioni": modello.vai(.impostazioni)
            case "playlist": modello.vai(.playlist(argomento))
            case "album": modello.vai(.album(argomento))
            case "artista": modello.vai(.artista(argomento))
            case "persona": modello.vai(.persona(argomento))
            case "pannello": modello.pannello = argomento == "jam" ? .jam : .coda
            default: break
            }
            // il tempo di scaricare le copertine e di finire i movimenti
            try? await Task.sleep(for: .seconds(4))
            if let contenuto = finestra.contentView, let immagine = contenuto.bitmapImageRepForCachingDisplay(in: contenuto.bounds) {
                contenuto.cacheDisplay(in: contenuto.bounds, to: immagine)
                try? immagine.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: percorso))
            }
            exit(0)
        }
        applicazione.run()
    }
}
