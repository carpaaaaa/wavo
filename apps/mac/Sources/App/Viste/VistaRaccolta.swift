#if os(macOS)
import AppKit
#else
import UIKit
#endif
import PlayerCore
import PlayerModels
import SwiftUI

/// La pagina di una playlist o di un album: in alto la figura, il titolo e i comandi, sotto i brani.
struct VistaRaccolta: View {
    let tipo: Raccolta.Tipo
    let id: String

    @Environment(AppModel.self) private var app
    @Environment(Aspetto.self) private var aspetto
    @Environment(\.colorScheme) private var schema
    @Environment(\.accessibilityReduceMotion) private var fermo

    @State private var raccolta: Raccolta?
    /// Le voci come si vedono: mentre si trascina una riga cambiano posto qui, prima che nella libreria.
    @State private var voci: [VoceRaccolta] = []
    @State private var mancante: String?
    @State private var filtro = ""
    @State private var trascino = Trascinamento()
    @State private var chiediElimina = false
    /// I brani o il registro di chi ha lavorato alla playlist (solo per le playlist a più mani).
    @State private var scheda: SchedaPlaylist = Prova.valore("PROVA_REGISTRO") != nil ? .attivita : .brani
    /// Per un album: se sta nella libreria.
    @State private var salvato = false
    /// I brani consigliati in fondo a una mia playlist, quelli già mostrati (il ricaricamento non li ripete) e se se ne cercano.
    @State private var consigliati: [Track] = []
    @State private var consigliatiVisti: Set<String> = []
    @State private var cercoConsigli = false
    /// La ricerca in corso è un «Refresh»: solo allora le righe di prima si velano (dopo un «+» restano piene).
    @State private var ricaricoConsigli = false
    @State private var richiestaConsigli = 0
    /// Le righe scelte insieme (⌘-clic, ⇧-clic) per un'azione sola.
    @State private var selezione = SelezioneBrani()
    /// Quanti brani consigliati si mostrano.
    private static let quantiConsigliati = 5

    private var scaffale: Scaffale { .comune }
    private var libreria: any ServizioLibreria { app.servizi.libreria }
    private var brani: [Track] { voci.map(\.brano) }
    private var suonaDaQui: Bool { voci.contains { $0.brano.key == app.lettore.corrente?.key } }

    var body: some View {
        Group {
            if let mancante {
                RigaSola(mancante)
            } else {
                ScrollView {
                    if let raccolta {
                        VStack(alignment: .leading, spacing: 0) {
                            intestazione(raccolta)
                            comandi(raccolta).padding(.top, 22)
                            SelettoreRegistro(raccolta: raccolta, scheda: $scheda).padding(.top, 14)
                            if scheda == .attivita, raccolta.haRegistro(io: app.servizi.account.account?.id) {
                                RegistroPlaylist(id: id).padding(.top, 10)
                            } else {
                                elenco(raccolta).padding(.top, 14)
                                consigli
                            }
                        }
                        .padding(.horizontal, Tema.margine)
                        .padding(.top, 14)
                        .padding(.bottom, Tema.sottoLettore)
                        .transition(.opacity)
                    }
                }
                .scrollIndicators(.never)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // una playlist si rilegge quando la libreria cambia; un album resta quello
        .task(id: tipo == .playlist ? scaffale.versione : 0) { await leggi() }
        .alert("Delete “\(raccolta?.titolo ?? "")”?", isPresented: $chiediElimina) {
            Button("Delete", role: .destructive) { elimina() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The playlist disappears from your library and can't be recovered.")
        }
    }

    // MARK: Intestazione

    private func intestazione(_ raccolta: Raccolta) -> some View {
        Intestazione(tipo: tipo == .album ? "Album" : "Playlist", titolo: raccolta.titolo) {
            CopertinaViva(url: raccolta.figura?.ridotta(a: 500), raggio: 14)
        } sotto: {
            firma(raccolta)
            if !raccolta.descrizione.isEmpty {
                Text(raccolta.descrizione)
                    .carattere(13)
                    .foregroundStyle(Tema.inchiostro2)
                    .lineLimit(3)
                    .frame(maxWidth: 520, alignment: .leading)
                    .padding(.top, 8)
            }
            if tipo == .playlist {
                gettoni(raccolta).padding(.top, 14)
            }
        }
    }

    /// Di chi è: l'artista per un album, chi l'ha fatta per la playlist di un altro. Le mie non lo dicono.
    @ViewBuilder private func firma(_ raccolta: Raccolta) -> some View {
        if tipo == .album {
            let artista = raccolta.artistaID
                ?? (voci.first { $0.brano.artistLine == raccolta.sottotitolo }?.brano.artists.first ?? voci.first?.brano.artists.first)?.id
            Button {
                if let id = artista { app.vai(.artista(id)) }
            } label: {
                Text(raccolta.sottotitolo).carattere(15, .semi).foregroundStyle(Tema.inchiostro).lineLimit(1).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(artista == nil)
            .padding(.top, 6)
            .accessibilityLabel("Go to \(raccolta.sottotitolo)")
        } else if !raccolta.mia {
            // chi l'ha fatta; i servizi di prova non lo dicono e allora vale il primo collaboratore
            let autore = raccolta.proprietario ?? raccolta.collaboratori.first
            Button {
                if let handle = autore?.handle { app.vai(.persona(handle)) }
            } label: {
                HStack(spacing: 8) {
                    Avatar(url: autore?.foto, nome: raccolta.sottotitolo, lato: 22, colore: Color(hex: autore?.colore ?? aspetto.accentoHex))
                    Text(raccolta.sottotitolo).carattere(15, .semi).foregroundStyle(Tema.inchiostro).lineLimit(1)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(autore == nil)
            .padding(.top, 8)
            .accessibilityLabel("Go to \(raccolta.sottotitolo)'s profile")
        }
    }

    @ViewBuilder private func gettoni(_ raccolta: Raccolta) -> some View {
        HStack(spacing: 8) {
            if raccolta.mia {
                Menu {
                    ForEach(Raccolta.Visibilita.allCases, id: \.self) { livello in
                        Button { cambia { $0.visibilita = livello } } label: { Label(livello.nome, systemImage: livello.icona) }
                    }
                } label: {
                    Gettone(icona: raccolta.visibilita.icona, testo: raccolta.visibilita.nome, freccia: true)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("Who can see it: \(raccolta.visibilita.nome)")
                // chi la segue, per chi l'ha fatta: al passaggio, senza un'altra riga in pagina
                .help(Self.seguaci(raccolta.visibilita == .pubblica ? raccolta.seguaci : nil) ?? "")

                Button { cambia { $0.collaborativa.toggle() } } label: {
                    Gettone(icona: "person.2", testo: "Collaborative", acceso: raccolta.collaborativa)
                }
                .buttonStyle(Premuto())
                .accessibilityLabel("Collaborative")
                .accessibilityValue(raccolta.collaborativa ? "Yes" : "No")

                if raccolta.collaborativa, !raccolta.collaboratori.isEmpty {
                    HStack(spacing: -7) {
                        ForEach(raccolta.collaboratori.prefix(5)) { persona in
                            Avatar(url: persona.foto, nome: persona.nome, lato: 28, colore: Color(hex: persona.colore))
                                .help(persona.nome)
                        }
                    }
                    .accessibilityElement()
                    .accessibilityLabel("With " + raccolta.collaboratori.map(\.nome).joined(separator: ", "))
                }

                Button { app.foglio = .modificaPlaylist(id) } label: { Gettone(icona: "photo", testo: "Cover") }
                    .buttonStyle(Premuto())
            } else {
                // quante persone la seguono sta nel tasto stesso: è lì che si decide se seguirla
                Button {
                    cambia {
                        $0.seguita.toggle()
                        // il numero si muove subito; quello vero torna alla prossima lettura
                        if let seguaci = $0.seguaci { $0.seguaci = max(0, seguaci + ($0.seguita ? 1 : -1)) }
                    }
                } label: {
                    Gettone(icona: raccolta.seguita ? "checkmark" : "plus", testo: raccolta.seguita ? "Following" : "Follow",
                            numero: Self.numero(raccolta.seguaci))
                }
                .buttonStyle(Premuto())
                .accessibilityLabel(raccolta.seguita ? "Following" : "Follow")
                .accessibilityValue(Self.seguaci(raccolta.seguaci) ?? "")
            }
        }
    }

    // MARK: Comandi

    private func comandi(_ raccolta: Raccolta) -> some View {
        HStack(spacing: 4) {
            // senza brani non c'è niente da far partire
            Group {
                PulsanteAscolta(suona: suonaDaQui && app.lettore.suona) {
                    if suonaDaQui { app.lettore.alterna() } else { scaffale.suona(brani, in: app) }
                }
                .padding(.trailing, 8)
                PulsanteIcona(nome: "shuffle", etichetta: "Shuffle", misura: 15, lato: 36) { scaffale.suona(brani, casuale: true, in: app) }
            }
            .disabled(voci.isEmpty)
            .opacity(voci.isEmpty ? 0.4 : 1)
            if tipo == .album {
                PulsanteIcona(nome: salvato ? "checkmark.circle" : "plus.circle",
                              etichetta: salvato ? "Remove from library" : "Add to library", misura: 15, lato: 36,
                              colore: salvato ? aspetto.accentoTesto(schema) : Tema.inchiostro2) { salva(raccolta) }
            }
            Menu {
                if raccolta.mia {
                    Button("Edit") { app.foglio = .modificaPlaylist(id) }
                }
                Button("Copy link") { copiaLink() }
                if raccolta.mia {
                    Divider()
                    Button("Delete", role: .destructive) { chiediElimina = true }
                }
            } label: {
                Icona("ellipsis", misura: 15).foregroundStyle(Tema.inchiostro2).frame(width: 36, height: 36).contentShape(.rect)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("More")
            .help("More")

            Spacer(minLength: 12)
            // cercare dentro serve solo quando la lista è lunga
            if voci.count > 30 {
                HStack(spacing: 8) {
                    Icona("magnifyingglass", misura: 12).foregroundStyle(Tema.inchiostro3)
                    TextField(tipo == .album ? "Search in album" : "Search in playlist", text: $filtro)
                        .textFieldStyle(.plain)
                        .carattere(12)
                        .foregroundStyle(Tema.inchiostro)
                    if !filtro.isEmpty {
                        PulsanteIcona(nome: "xmark", etichetta: "Clear", misura: 9, lato: 20) { filtro = "" }
                    }
                }
                .padding(.leading, 12).padding(.trailing, filtro.isEmpty ? 12 : 6)
                // fino a 220, ma si stringe dove la riga non ci sta: largo fisso, sull'iPhone allargava tutta la pagina
                // e i margini laterali si dimezzavano
                .frame(maxWidth: 220).frame(height: 32)
                .background(Tema.piano, in: .capsule)
                .layoutPriority(1)
            }
        }
    }

    // MARK: Brani

    @ViewBuilder private func elenco(_ raccolta: Raccolta) -> some View {
        // la colonna «aggiunto da» dice qualcosa solo se i brani li hanno messi persone diverse
        let persone = tipo == .playlist && (raccolta.collaborativa || Set(voci.compactMap { $0.aggiuntoDa?.id }).count > 1)
        let cercato = filtro.trimmingCharacters(in: .whitespaces)
        let righe = Array(voci.enumerated()).filter { cercato.isEmpty || corrisponde($0.element.brano, cercato) }
        // si riordina solo una playlist mia, e non mentre è filtrata: i posti non sarebbero quelli veri
        let riordina = raccolta.mia && cercato.isEmpty

        if voci.isEmpty {
            Text(raccolta.mia ? "Still empty. Search for a song and add it from its menu" : "Nothing here yet")
                .carattere(13).foregroundStyle(Tema.inchiostro2)
                .frame(maxWidth: .infinity)
                .padding(.top, 70)
        } else if righe.isEmpty {
            Text("Nothing matching “\(cercato)”")
                .carattere(13).foregroundStyle(Tema.inchiostro2)
                .frame(maxWidth: .infinity)
                .padding(.top, 70)
        } else {
            LazyVStack(spacing: 2) {
                ForEach(righe, id: \.element.id) { posto, voce in
                    let riga = RigaBrano(brano: voce.brano, coda: brani, numero: posto + 1, copertina: tipo == .playlist,
                                         artista: tipo == .playlist || voce.brano.artistLine != raccolta.sottotitolo,
                                         album: tipo == .playlist, colonnaPersona: persone, persona: voce.aggiuntoDa,
                                         quando: voce.aggiuntoIl, togli: raccolta.mia ? { togli(voce) } : nil, idRiga: voce.id)
                    if riordina {
                        riga
                            .opacity(trascino.inMano == voce.id ? 0.4 : 1)
                            .onDrag {
                                trascino.comincia(voce.id)
                                // quello che viaggia è il nome del brano: lasciato in un campo di testo ha senso
                                return NSItemProvider(object: "\(voce.brano.title), \(voce.brano.artistLine)" as NSString)
                            } preview: {
                                BranoInMano(brano: voce.brano)
                            }
                            .onDrop(of: [.plainText], delegate: SpostaVoce(bersaglio: voce.id, voci: $voci, trascino: trascino, fermo: fermo) { mossa in
                                sposta(mossa)
                            })
                    } else {
                        riga
                    }
                }
            }
            .padding(.horizontal, -RigaBrano.sporgenza)
            .sceltaMultipla(selezione, righe.map { SelezioneBrani.Voce(id: $0.element.id, brano: $0.element.brano) },
                            togli: raccolta.mia ? { togli(voci: $0) } : nil)
        }
    }

    // MARK: Consigliati

    /// I consigli ci sono per le mie playlist con almeno un brano da cui partire.
    private var puoAvereConsigli: Bool {
        tipo == .playlist && raccolta?.mia == true && !voci.isEmpty && app.lettore.trovaAltri != nil
    }

    /// In fondo a una mia playlist: cinque brani da aggiungere, scelti su quello che c'è dentro. «Refresh» ne cerca altri
    /// cinque; il «+» aggiunge un brano e un altro prende il suo posto. Ascoltarne uno fa partire anche gli altri e poi i
    /// brani consigliati a partire da lì, senza fine (la riproduzione automatica di sempre).
    @ViewBuilder private var consigli: some View {
        if puoAvereConsigli, !consigliati.isEmpty || cercoConsigli {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        TitoloSezione("Recommended")
                        Text("Songs to add, picked from what's in this playlist").carattere(12).foregroundStyle(Tema.inchiostro2)
                    }
                    Pillola(titolo: "Refresh", quieta: true) { Task { await cercaConsigli(nuovi: true) } }
                        .disabled(cercoConsigli)
                }
                if consigliati.isEmpty {
                    Text("Looking for songs")
                        .carattere(13).foregroundStyle(Tema.inchiostro2)
                        .padding(.top, 18).padding(.bottom, 8)
                } else {
                    LazyVStack(spacing: 2) {
                        ForEach(consigliati) { brano in
                            RigaBrano(brano: brano, coda: consigliati, aggiungiQui: { aggiungiConsigliato(brano) })
                        }
                    }
                    .padding(.horizontal, -RigaBrano.sporgenza)
                    // durante «Refresh» le righe di prima restano, velate, finché arrivano le nuove
                    .opacity(ricaricoConsigli ? 0.45 : 1)
                    .animation(Tema.breve, value: ricaricoConsigli)
                }
            }
            .padding(.top, 36)
        }
    }

    /// Cerca i brani consigliati, a partire da un brano della playlist scelto a caso. `nuovi` li cambia tutti (il
    /// ricaricamento); se no si tengono quelli che ci sono ancora e si completano fino a cinque. Non si ripete mai un
    /// brano che è già nella playlist o che si è già visto qui.
    private func cercaConsigli(nuovi: Bool) async {
        guard puoAvereConsigli, let trova = app.lettore.trovaAltri, let seme = voci.randomElement()?.brano else { return }
        richiestaConsigli += 1
        let mia = richiestaConsigli
        let inPlaylist = Set(voci.map { SongIdentity.key($0.brano) })
        let prima = consigliati.filter { !inPlaylist.contains(SongIdentity.key($0)) }
        let tengo = nuovi ? [] : prima
        if tengo.count >= Self.quantiConsigliati {
            consigliati = Array(tengo.prefix(Self.quantiConsigliati))
            cercoConsigli = false
            ricaricoConsigli = false
            return
        }
        // Le righe di prima non si tolgono mentre si cerca: la sezione è in fondo alla pagina, e accorciarla faceva
        // scattare la pagina in su (sull'iPhone, a ogni «Refresh», si doveva riscendere).
        cercoConsigli = true
        ricaricoConsigli = nuovi
        var evitare = inPlaylist.union(consigliatiVisti)
        evitare.formUnion(tengo.map { SongIdentity.key($0) })
        let trovati = await trova(seme, evitare, [], Self.quantiConsigliati - tengo.count)
        // nel frattempo può essere partita un'altra ricerca, o la playlist può essere cambiata: vale solo l'ultima
        guard mia == richiestaConsigli else { return }
        var visti = Set<String>()
        // se ne arrivano meno di cinque (o nessuno), quelli di prima completano il conto: la sezione non si accorcia
        let riserva = nuovi ? prima : []
        let tutti = (tengo + trovati + riserva).filter { visti.insert(SongIdentity.key($0)).inserted }
        withAnimation(Tema.breve) { consigliati = Array(tutti.prefix(Self.quantiConsigliati)) }
        consigliatiVisti.formUnion(trovati.map { SongIdentity.key($0) })
        cercoConsigli = false
        ricaricoConsigli = false
    }

    /// Il «+»: il brano entra nella playlist, sparisce dai consigliati e un altro prende il suo posto.
    private func aggiungiConsigliato(_ brano: Track) {
        withAnimation(Tema.breve) { consigliati.removeAll { $0.key == brano.key } }
        scaffale.aggiungi([brano], a: id, in: app)
    }

    private func corrisponde(_ brano: Track, _ cercato: String) -> Bool {
        brano.title.localizedStandardContains(cercato) || brano.artistLine.localizedStandardContains(cercato)
            || (brano.album?.title.localizedStandardContains(cercato) ?? false)
    }

    // MARK: Azioni

    private func leggi() async {
        Tempi.segna("playlist: apertura")
        // subito quello che c'è già (la copia sull'apparecchio, o la playlist già letta con la libreria): la rete aggiorna dopo
        if raccolta == nil, tipo == .playlist,
           let gia = libreria.copia(playlist: id) ?? scaffale.playlist.first(where: { $0.id == id && !$0.voci.isEmpty }) {
            raccolta = gia
            voci = gia.voci
            mancante = nil
            Tempi.segna("playlist: visibile dalla copia (\(gia.voci.count) brani)")
        }
        // le playlist della libreria (per «Add to playlist» e i cuori) si leggono intanto: la pagina non le aspetta più
        async let scaffalePronto: Void = scaffale.prepara(app)
        do {
            let letta = try await (tipo == .album ? app.servizi.catalogo.album(id) : libreria.playlist(id))
            // la versione del server prende il posto di quella in pagina solo se è cambiata (le righe non si muovono per
            // niente) e se qui non si è già tolto o spostato qualcosa: la scrittura di quella modifica fa rileggere dopo
            let modificataQui = raccolta != nil && voci != raccolta?.voci
            if letta != raccolta, !modificataQui {
                withAnimation(raccolta == nil ? Tema.breve : nil) {
                    raccolta = letta
                    voci = letta.voci
                    mancante = nil
                }
            }
            Tempi.segna("playlist: visibile dalla rete (\(letta.voci.count) brani)")
            if tipo == .album {
                salvato = ((try? await libreria.albumSalvati()) ?? []).contains { $0.id == id }
            }
            // in fondo a una mia playlist, cinque brani da aggiungere: se ne mancano (la prima volta, o dopo averne aggiunto uno) si cercano
            if puoAvereConsigli { Task { await cercaConsigli(nuovi: false) } }
        } catch is CancellationError {
        } catch {
            // senza rete con la copia già in pagina: resta quella
            if raccolta == nil { mancante = (error as? Avviso)?.testo ?? "Can't open this page" }
        }
        await scaffalePronto
    }

    /// Cambia qualcosa della playlist: subito in pagina, poi nella libreria.
    /// Il numero nel tasto «Follow»: «1,284», «12K» da diecimila in su, niente finché non la segue nessuno.
    static func numero(_ seguaci: Int?) -> String? {
        guard let seguaci, seguaci > 0 else { return nil }
        let inglese = Locale(identifier: "en_US")
        return seguaci < 10_000 ? seguaci.formatted(.number.locale(inglese)) : seguaci.formatted(.number.notation(.compactName).locale(inglese))
    }

    /// «1,284 followers», per il passaggio del puntatore e per VoiceOver.
    static func seguaci(_ seguaci: Int?) -> String? {
        numero(seguaci).map { "\($0) \(seguaci == 1 ? "follower" : "followers")" }
    }

    private func cambia(_ modifica: (inout Raccolta) -> Void) {
        guard var nuova = raccolta else { return }
        modifica(&nuova)
        withAnimation(Tema.breve) { raccolta = nuova }
        Task {
            try? await libreria.salva(nuova)
            await scaffale.cambiata(app)
        }
    }

    private func togli(_ voce: VoceRaccolta) {
        togli(voci: [voce.id])
    }

    /// Toglie dalla playlist più voci insieme (dal menu di più brani scelti).
    private func togli(voci ids: [String]) {
        let via = Set(ids)
        withAnimation(.molla(fermo: fermo)) { voci.removeAll { via.contains($0.id) } }
        Task {
            try? await libreria.togli(voci: ids, da: id)
            await scaffale.cambiata(app)
        }
    }

    /// Salva il posto nuovo di una riga appena spostata: sta dopo quella che ha sopra.
    private func sposta(_ voce: String) {
        guard let posto = voci.firstIndex(where: { $0.id == voce }) else { return }
        let dopo = posto > 0 ? voci[posto - 1].id : nil
        Task { try? await libreria.sposta(voce: voce, dopo: dopo, in: id) }
    }

    private func salva(_ raccolta: Raccolta) {
        let artista = raccolta.artistaID ?? voci.first?.brano.artists.first?.id
        let disco = Album(id: raccolta.id, title: raccolta.titolo, artists: [ArtistRef(name: raccolta.sottotitolo, id: artista)],
                          artwork: raccolta.copertina)
        salvato.toggle()
        let ora = salvato
        Task {
            try? await libreria.imposta(salvato: ora, disco)
            await scaffale.cambiata(app)
        }
    }

    private func elimina() {
        Task {
            try? await libreria.elimina(id)
            await scaffale.cambiata(app)
            if app.puoIndietro { app.indietro() } else { app.vai(.libreria) }
        }
    }

    private func copiaLink() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("\(Marchio.schema)://\(tipo == .album ? "album" : "playlist")/\(id)", forType: .string)
    }
}

/// Sposta le righe mentre se ne trascina una: quella in mano prende il posto di quella su cui passa.
struct SpostaVoce: DropDelegate {
    let bersaglio: String
    @Binding var voci: [VoceRaccolta]
    let trascino: Trascinamento
    let fermo: Bool
    /// Chiamata a ogni passo, con la riga che si è mossa: ogni passo è già un ordine valido da salvare.
    let mossa: (String) -> Void

    func validateDrop(info: DropInfo) -> Bool { trascino.inMano != nil }

    func dropEntered(info: DropInfo) {
        guard let inMano = trascino.inMano, inMano != bersaglio,
              let da = voci.firstIndex(where: { $0.id == inMano }),
              let a = voci.firstIndex(where: { $0.id == bersaglio }) else { return }
        withAnimation(.molla(fermo: fermo)) {
            voci.move(fromOffsets: IndexSet(integer: da), toOffset: a > da ? a + 1 : a)
        }
        mossa(inMano)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        trascino.finisci()
        return true
    }
}
