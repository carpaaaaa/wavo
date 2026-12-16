import AppKit
import PlayerCore
import PlayerModels
import SwiftUI

/// Il punto d'avvio. Di norma parte l'app; con la variabile `SCATTO` disegna invece la finestra fuori dallo
/// schermo, la salva come immagine ed esce: serve a controllare l'aspetto senza aprire niente sul Mac di chi lavora.
@main
enum Avvio {
    static func main() {
        // Che copia è: «ufficiale» (quella da scaricare, con gli aggiornamenti accesi) o «sviluppo». Lo chiede
        // Scripts/rilascio.sh prima di firmare: una copia uscita senza aggiornamenti non si potrebbe più aggiornare.
        if CommandLine.arguments.contains("--ufficiale") {
            print(Aggiornamenti.attivi ? "ufficiale" : "sviluppo")
            exit(0)
        }
        // Le immagini (foto, banner, copertine) restano sul Mac: il server le manda con la cache di un anno, ma la cache
        // di serie è piccola e le riscaricherebbe. 64 MB in memoria, 512 MB su disco: meno richieste, meno costi.
        URLCache.shared = URLCache(memoryCapacity: 64 * 1024 * 1024, diskCapacity: 512 * 1024 * 1024)
        #if DEBUG
        // prova dell'importazione senza finestre: legge il file, confronta col catalogo, scrive il resoconto
        if let file = ProcessInfo.processInfo.environment["PROVA_IMPORTA_FILE"] { Importazione.provaSenzaFinestre(file: file) }
        // prova del ritaglio senza finestre: ritaglia e ruota un'immagine asimmetrica e rilegge i byte salvati
        if let resoconto = ProcessInfo.processInfo.environment["PROVA_RITAGLIO_TEST"] { ProvaRitaglio.esegui(resoconto) }
        // prova della coda senza finestre: la stessa canzone due volte non fa girare in tondo
        if let resoconto = ProcessInfo.processInfo.environment["PROVA_CODA"] { ProvaCoda.esegui(resoconto) }
        #endif
        if let percorso = ProcessInfo.processInfo.environment["SCATTO"] {
            Scatto.esegui(percorso: percorso)
        } else {
            // i ritagli rimasti dall'altra volta (caricati o lasciati a metà): solo l'app vera, mai le catture e le prove
            CartellaRitagli.svuota()
            PlayerApp.main()
        }
    }
}

struct PlayerApp: App {
    @State private var app = AppModel()
    private let aggiornamenti = Aggiornamenti.comune

    init() {
        // gli aggiornamenti (solo nella copia da scaricare): il controllo di ogni giorno parte da qui
        aggiornamenti.avvia()
    }

    var body: some Scene {
        WindowGroup {
            Finestra()
                // l'accento scelto anche per i controlli di sistema, fogli compresi
                .tintaAccento()
                .environment(app)
                .environment(app.aspetto)
                .preferredColorScheme(app.aspetto.schema)
                .frame(minWidth: 1080, minHeight: 680)
                // col server: le classifiche per la Home, il controllo del server e la sessione salvata; senza,
                // il mondo di prova
                .task { if Server.scelto { await Server.comune.avvia(app) } else { await Dimostrazione.carica(in: app) } }
                // le ruote dei temi dei membri, disegnate fuori dal thread principale prima che serva la prima
                .task { TelaTemi.preparaRuote() }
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
            #if UFFICIALE
            // nel menu dell'app, sotto «About», come nelle app del Mac con Sparkle
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { aggiornamenti.cerca() }
                    .disabled(!aggiornamenti.puoCercare)
            }
            #endif
            CommandMenu("Playback") {
                Button(app.lettore.suona ? "Pause" : "Play") { app.lettore.alterna() }
                    .keyboardShortcut(.space, modifiers: [])
                Button("Next") { app.lettore.avanti() }.keyboardShortcut(.rightArrow, modifiers: .command)
                Button("Previous") { app.lettore.indietro() }.keyboardShortcut(.leftArrow, modifiers: .command)
                Divider()
                // in una jam la stanza continua sempre coi consigliati: l'interruttore da soli lì non conta
                Toggle("Autoplay", isOn: Binding(get: { app.lettore.continua }, set: { app.lettore.continua = $0 }))
                    .disabled(app.servizi.jam.stato != nil)
                Button("Lyrics") { if app.lettore.haBrano { app.testoAperto.toggle() } }.keyboardShortcut("l", modifiers: .command)
                // il selettore accanto al cuore, nella barra del lettore
                Button("Add to Playlist…") { Scaffale.comune.sceltaNellaBarra.toggle() }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
                    .disabled(app.lettore.corrente == nil)
            }
        }
    }
}

/// Disegna la finestra fuori dallo schermo e la salva. Variabili: `SCATTO` (dove salvare), `SCATTO_TEMA`
/// (`chiaro`, `scuro`), `SCATTO_MISURA` (`1280x800`), `SCATTO_RICERCA` (il testo nel campo di ricerca) e
/// `SCATTO_VISTA`: `home`, `testo`, `suono`, `profilo`, `cerca`, `libreria`, `amici`, `classifica`, `stanze` (Rooms), `impostazioni`,
/// `stazioni` (la pagina Radio), `playlist:<id>`, `album:<id>`, `artista:<id>`, `persona:<handle>`, `anno` (Year in music: `PROVA_PERIODO=year|last30Days|allTime`,
/// `PROVA_GIORNI=<n>` da quanti giorni comincia il libro di prova, `SCATTO_ANNO_PNG=<file>` scrive anche la scheda da 1080x1440), `pannello:coda`, `pannello:jam`, `accesso`, `sceltaHandle`,
/// e per i fogli (disegnati da soli, al centro) `foglio:modificaProfilo`, `foglio:importa`, `foglio:nuovaPlaylist`, `foglio:badge`,
/// `foglio:badge:<handle>`, `foglio:seguaci`, `foglio:seguiti`,
/// `foglio:playlist:<id>`; `genere:<id>:<nome>` la pagina di un genere. Per la Home: `PROVA_NUOVO=1` è chi comincia adesso
/// (niente cronologia), `SCATTO_PAUSA=<secondi>` aspetta più a lungo la rete, e una misura alta (`SCATTO_MISURA=1280x2700`)
/// la mostra tutta in un colpo solo. `PROVA_ACCENTO=RRGGBB` disegna con un altro accento, senza salvarlo nelle preferenze.
/// «Add to playlist» (Viste/AggiungiBrano.swift): `PROVA_SCELTA_PLAYLIST=barra` disegna aperto il selettore della barra,
/// `PROVA_GIA_IN=<id playlist>` mette prima il brano che suona in quella playlist (le playlist di prova hanno per id il
/// nome, per esempio `buonumore`), `PROVA_SOPRA=<n>|<testo>` fa come se il puntatore fosse sopra una riga (il posto, da 1)
/// o un brano (un pezzo del titolo).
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
                        // le liste di chi mi segue e di chi seguo (src: Viste/VistaRete.swift)
                        else if argomento == "seguaci" || argomento == "seguiti" {
                            FoglioSeguaci(handle: modello.servizi.account.account?.handle ?? "carpa", nome: "carpa",
                                          elenco: argomento == "seguaci" ? .seguaci : .seguiti, mio: true)
                        }
                        else if argomento == "nuovaPlaylist" { FoglioPlaylist(id: nil) }
                        // «Share your year in music» (Viste/FoglioCondividiAnno.swift); `condividiAnno:aggiorna` con la scheda di prova già condivisa
                        else if argomento == "condividiAnno" || argomento == "condividiAnno:aggiorna" {
                            FoglioCondividiAnno(prima: argomento.hasSuffix(":aggiorna") ? ProvaRiepilogo.esempio : nil)
                        }
                        // la finestra dei badge: «badge» il mio profilo, «badge:<handle>» quello di un altro
                        else if argomento == "badge" || argomento.hasPrefix("badge:") {
                            FoglioBadge(handle: argomento.split(separator: ":").dropFirst().first.map(String.init))
                        }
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
        .tintaAccento()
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
            #if DEBUG
            // `PROVA_DIVENTA_MEMBRO=<secondi>`: dopo quei secondi il mio profilo di prova diventa membro e torna nell'app,
            // come fa `Server.rileggiDiritto` col server vero (con `PROVA_SENZA_BADGE=1` si parte da non membro)
            if let dopo = Double(ambiente["PROVA_DIVENTA_MEMBRO"] ?? "") {
                Task {
                    try? await Task.sleep(for: .seconds(dopo))
                    await MondoProva.comune.diventaMembro()
                    modello.profilo = try? await modello.servizi.sociale.profilo(handle: nil)
                }
            }
            #endif
            // `SCATTO_BRANO` sceglie quale brano delle classifiche far partire (di serie il primo)
            let posto = Int(ambiente["SCATTO_BRANO"] ?? "") ?? 0
            let partenza = Date()
            // `SCATTO_CERCA=<testo>` fa partire un brano trovato cercando nel catalogo vero (`SCATTO_CERCA_POSTO` sceglie
            // quale risultato): serve a vedere da quale sorgente suona una canzone precisa
            var trovati: [Track] = []
            var diagnosi: [String] = []
            if let testo = ambiente["SCATTO_CERCA"], vero {
                trovati = (try? await modello.nucleo.catalogo.searchTracks(testo, limit: 8)) ?? []
                let scelta = Int(ambiente["SCATTO_CERCA_POSTO"] ?? "") ?? 0
                if trovati.indices.contains(scelta) {
                    #if DEBUG
                    if ambiente["SCATTO_DIAGNOSI"] == "1" { diagnosi = await modello.lettore.diagnosi(trovati[scelta]) }
                    #endif
                    modello.lettore.suona(trovati[scelta])
                }
            } else if let id = ambiente["SCATTO_WV"], vero {
                // `SCATTO_WV=<id>`: suona un brano caricato su Wavo (chiave `wv:<id>`) dal server di `SERVER`, con dietro i
                // brani della prova: a fine brano si vede il passaggio dal motore dei file al lettore web
                let brano = Track(key: "wv:" + id, title: "Hosted", artists: [ArtistRef(name: "Wavo")])
                modello.lettore.suona(brano, coda: [brano] + modello.perTe)
            } else if modello.perTe.indices.contains(posto) {
                modello.lettore.suona(modello.perTe[posto], coda: modello.perTe)
            }
            #if DEBUG
            // `PROVA_INSIEME=giuli`: come se si stesse seguendo la sessione di quell'amico. Dopo il brano di prova, che
            // altrimenti varrebbe come «ascolto per conto mio» e farebbe smettere subito
            if let handle = ambiente["PROVA_INSIEME"], let persona = MondoProva.comune.persona(handle) {
                try? await modello.insieme.inizia(con: persona)
            }
            #endif
            if vero {
                // quanto ci vuole perché il brano si senta: il primo istante in cui la posizione supera due decimi
                let attesa = Double(ambiente["SCATTO_ATTESA"] ?? "") ?? 14
                var primoSuono: Double?
                // la pagina del testo: quando cambia fra «con testo» e «senza testo» (si vede se salta)
                var cambiTesto: [[String: Any]] = []
                // i brani che si sono susseguiti, con quando sono partiti (per vedere che la coda va avanti da sola)
                var sequenza: [[String: Any]] = []
                var ultimoBrano = ""
                // `SCATTO_FINE=<secondi>`: dopo il primo suono si salta a quei secondi dalla fine, per far finire il brano da solo
                // senza aspettare tre minuti; `campioni` dice la posizione ogni secondo (un riavvio si vede come un salto indietro)
                var saltato = false
                var campioni: [[String: Any]] = []
                var ultimoCampione = Date.distantPast
                var ultimo = ""
                while Date().timeIntervalSince(partenza) < attesa {
                    if let c = modello.lettore.corrente, c.key != ultimoBrano {
                        ultimoBrano = c.key
                        sequenza.append(["a": (Date().timeIntervalSince(partenza) * 10).rounded() / 10, "titolo": c.title, "artista": c.artistLine,
                                         "automatico": modello.lettore.automatici.contains(c.key), "inCoda": modello.lettore.coda.count])
                    }
                    if let fine = Double(ambiente["SCATTO_FINE"] ?? ""), !saltato, !modello.lettore.inCaricamento,
                       modello.lettore.posizioneOra() > 3, modello.lettore.durata > fine + 20 {
                        saltato = true
                        modello.lettore.cerca(a: modello.lettore.durata - fine)
                    }
                    if Date().timeIntervalSince(ultimoCampione) >= 1 {
                        ultimoCampione = Date()
                        campioni.append(["a": (Date().timeIntervalSince(partenza) * 10).rounded() / 10,
                                         "pos": (modello.lettore.posizioneOra() * 10).rounded() / 10, "brano": modello.lettore.corrente?.title ?? ""])
                    }
                    let stato = "\(modello.lettore.senzaTesto)/\(modello.lettore.righe.count)/\(modello.lettore.testoSemplice != nil)"
                    if stato != ultimo {
                        ultimo = stato
                        cambiTesto.append(["a": (Date().timeIntervalSince(partenza) * 10).rounded() / 10, "senzaTesto": modello.lettore.senzaTesto,
                                           "righe": modello.lettore.righe.count, "semplice": modello.lettore.testoSemplice != nil])
                    }
                    if primoSuono == nil, !modello.lettore.inCaricamento, modello.lettore.posizioneOra() > 0.2 {
                        primoSuono = Date().timeIntervalSince(partenza) - modello.lettore.posizioneOra()
                    }
                    try? await Task.sleep(for: .milliseconds(50))
                }
                // `SCATTO_VERSIONE=<posto>`: si cercano le altre versioni del brano e si suona quella scelta (0 è la prima)
                var versioniTrovate: [String] = []
                var dopoLaScelta: [String: Any] = [:]
                if let posto = Int(ambiente["SCATTO_VERSIONE"] ?? ""), modello.lettore.puoCercareVersioni {
                    let trovate = await modello.lettore.cercaVersioni() ?? []
                    versioniTrovate = trovate.map { "\($0.isOfficial ? "ufficiale" : "upload") | \($0.title) | \($0.artistLine) | \($0.durationMs ?? 0) ms | \($0.videoID)" }
                    if trovate.indices.contains(posto) {
                        modello.lettore.suonaVersione(trovate[posto])
                        try? await Task.sleep(for: .seconds(14))
                        let d = modello.lettore
                        dopoLaScelta = ["brano": d.corrente?.title ?? "", "sorgente": d.sorgenteCorrente ?? "", "anteprima": d.soloAnteprima, "avviso": d.avviso ?? "",
                                        "suona": d.suona, "posizione": d.posizioneOra(), "durata": d.durata]
                    }
                }
                let l = modello.lettore
                let fatti: [String: Any] = ["versioni": versioniTrovate, "dopoLaScelta": dopoLaScelta,"brano": l.corrente?.title ?? "", "artista": l.corrente?.artistLine ?? "", "suona": l.suona,
                                            "inCaricamento": l.inCaricamento, "posizione": l.posizioneOra(), "durata": l.durata,
                                            "avviso": l.avviso ?? "", "righeTesto": l.righe.count, "paroleVere": l.paroleVere,
                                            "sorgente": l.sorgenteCorrente ?? "", "anteprima": l.soloAnteprima,
                                            "secondiAlPrimoSuono": primoSuono ?? -1, "cambiTesto": cambiTesto,
                                            "diagnosi": diagnosi, "sequenza": sequenza, "campioni": campioni,
                                            "trovatiNelCatalogo": trovati.map { "\($0.title) | \($0.artistLine) | \($0.album?.title ?? "") | \($0.key)" }]
                try? JSONSerialization.data(withJSONObject: fatti, options: [.prettyPrinted, .sortedKeys])
                    .write(to: URL(fileURLWithPath: percorso + ".json"))
            }
            // `SCATTO_INFINITA=<n>`: da un brano si preme «avanti» n volte, e si scrive cosa è suonato. La coda deve
            // andare avanti da sola con brani nuovi, mai due volte la stessa canzone.
            if let giri = Int(ambiente["SCATTO_INFINITA"] ?? ""), !vero {
                var titoli: [String] = [], identita: [String] = [], doppioni: [String] = [], fermi = 0
                @MainActor func nota() {
                    guard let c = modello.lettore.corrente else { return }
                    let i = SongIdentity.key(c)
                    if identita.contains(i) { doppioni.append("\(c.title) | \(c.artistLine)") }
                    identita.append(i); titoli.append("\(c.title) | \(c.artistLine)" + (modello.lettore.automatici.contains(c.key) ? " [auto]" : ""))
                }
                nota()
                for _ in 0..<giri {
                    let prima = modello.lettore.corrente?.key
                    modello.lettore.avanti()
                    var tentativi = 0
                    while modello.lettore.corrente?.key == prima, tentativi < 400 { try? await Task.sleep(for: .milliseconds(50)); tentativi += 1 }
                    if modello.lettore.corrente?.key == prima { fermi += 1; break }
                    nota()
                }
                let fatti: [String: Any] = ["richiesti": giri, "suonati": titoli.count, "doppioni": doppioni, "fermatoSenzaBrani": fermi, "titoli": titoli,
                                            "automaticiInCoda": modello.lettore.automatici.count]
                try? JSONSerialization.data(withJSONObject: fatti, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: percorso + ".json"))
            }
            // seguendo qualcuno il punto è il suo: un salto qui varrebbe «ascolto per conto mio» (`PROVA_INSIEME`)
            if !vero, modello.insieme.con == nil { modello.lettore.cerca(a: 4.6) }
            #if DEBUG
            // `PROVA_GIA_IN=<id>`: il brano che suona sta già in quella playlist (il selettore lo segna con la spunta)
            if let id = ambiente["PROVA_GIA_IN"], let brano = modello.lettore.corrente {
                try? await modello.servizi.libreria.aggiungi([brano], a: id)
                await Scaffale.comune.cambiata(modello)
            }
            #endif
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
            case "stanze": modello.vai(.stanze)
            case "stazioni": modello.vai(.stazioni)
            case "impostazioni": modello.vai(.impostazioni)
            case "playlist": modello.vai(.playlist(argomento))
            case "album": modello.vai(.album(argomento))
            case "artista": modello.vai(.artista(argomento))
            case "persona": modello.vai(.persona(argomento))
            case "anno": modello.vai(.annoInMusica)
            // la radio del brano che suona negli scatti; con `PROVA_RADIO=1` come da «Play radio», e accanto allo scatto
            // un .json con la coda di quando lo scatto è fatto
            case "radio":
                if let brano = modello.lettore.corrente {
                    if ambiente["PROVA_RADIO"] != nil { modello.suonaRadio(brano) } else { modello.vai(.radio(brano)) }
                }
            case "genere":
                // `genere:<id>:<nome>`, per esempio `genere:132:Pop`
                let pezzi = argomento.split(separator: ":", maxSplits: 1).map(String.init)
                if let id = pezzi.first.flatMap({ Int($0) }) { modello.vai(.genere(Genre(id: id, name: pezzi.count > 1 ? pezzi[1] : "Genre"))) }
            case "pannello":
                modello.pannello = switch argomento { case "jam": .jam; case "versioni": .versioni; default: .coda }
                #if DEBUG
                // `pannello:versioni` mostra un brano che suona solo l'anteprima (con `PROVA_VERSIONI=1` le versioni sono finte)
                if argomento == "versioni" { modello.lettore.provaAnteprima() }
                #endif
            case "sceltaHandle":
                // la pagina del primo @nome, come la vede chi è appena entrato con Google o Discord
                if let prova = modello.servizi.account as? ProvaAccount { prova.account?.scegliHandle = true; prova.account?.handle = "user_k3m9x2qp7a4b" }
            default: break
            }
            // il tempo di scaricare le copertine e di finire i movimenti
            // `SCATTO_PAUSA` allunga l'attesa (la Home chiede tutto alla rete: ci mette qualche secondo in più)
            try? await Task.sleep(for: .seconds(Double(ambiente["SCATTO_PAUSA"] ?? "") ?? 4))
            if ambiente["PROVA_RADIO"] != nil {
                let coda = modello.lettore.coda
                let fatti: [String: Any] = ["corrente": modello.lettore.corrente?.title ?? "", "inCoda": coda.count,
                                            "automatici": modello.lettore.automatici.count,
                                            "titoli": coda.map { "\($0.title) | \($0.artistLine)" }]
                try? JSONSerialization.data(withJSONObject: fatti, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: percorso + ".json"))
            }
            if let contenuto = finestra.contentView, let immagine = contenuto.bitmapImageRepForCachingDisplay(in: contenuto.bounds) {
                contenuto.cacheDisplay(in: contenuto.bounds, to: immagine)
                try? immagine.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: percorso))
            }
            exit(0)
        }
        applicazione.run()
    }
}
