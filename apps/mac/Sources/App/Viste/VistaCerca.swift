import PlayerModels
import SwiftUI

/// La ricerca: segue quello che si scrive nel campo in alto. Brani, album, artisti, playlist pubbliche e persone,
/// ognuno solo se c'è.
struct VistaCerca: View {
    @Environment(AppModel.self) private var app

    @Environment(\.accessibilityReduceMotion) private var fermo

    // Si parte dall'ultima ricerca fatta: tornando indietro da un album i risultati sono già lì.
    @State private var risultati: RisultatiRicerca? = Scaffale.comune.ultimaRicerca?.risultati
    /// Le righe scelte insieme (⌘-clic, ⇧-clic) per un'azione sola.
    @State private var selezione = SelezioneBrani()
    /// Il testo a cui appartengono i risultati in pagina.
    @State private var cercato = Scaffale.comune.ultimaRicerca?.testo ?? ""
    @State private var inCorso = false
    @State private var tuttiIBrani = false
    @State private var largo: CGFloat = 1156

    private var testo: String { app.ricerca.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        Group {
            if testo.isEmpty {
                RigaSola("Search for a song, an album, an artist or a playlist. Use @ to find friends")
            } else if let risultati {
                if risultati.vuoti {
                    RigaSola("No results for “\(cercato)”")
                } else {
                    pagina(risultati)
                }
            } else {
                inArrivo
            }
        }
        // mentre arriva la ricerca nuova, quella di prima resta lì, attenuata
        .opacity(inCorso && risultati != nil ? 0.45 : 1)
        .animation(Tema.breve, value: inCorso)
        .task(id: testo) { await cerca(testo) }
        .task { await Scaffale.comune.prepara(app) }
    }

    /// Aspetta che si smetta di scrivere, poi cerca. Se nel frattempo il testo cambia, questa ricerca si ferma da sola.
    private func cerca(_ testo: String) async {
        guard !testo.isEmpty else {
            risultati = nil
            inCorso = false
            return
        }
        // gli stessi risultati di prima: niente da chiedere di nuovo
        if testo == cercato, risultati != nil {
            inCorso = false
            return
        }
        inCorso = true
        do {
            try await Task.sleep(for: .milliseconds(260))
            // la musica dal catalogo e le playlist pubbliche dalla libreria, insieme (sul thread principale, come i
            // servizi); se il catalogo non risponde restano le playlist. Una ricerca superata ferma anche le playlist.
            let liste = Task { await playlistPubbliche(testo) }
            let nuovi = await withTaskCancellationHandler {
                var trovati = (try? await app.servizi.catalogo.cerca(testo)) ?? RisultatiRicerca()
                trovati.playlist = await liste.value
                return trovati
            } onCancel: {
                liste.cancel()
            }
            try Task.checkCancellation()
            if testo != cercato { tuttiIBrani = false }
            risultati = nuovi
            cercato = testo
            inCorso = false
            Scaffale.comune.ultimaRicerca = (testo, nuovi)
        } catch is CancellationError {
            // la ricerca nuova è già partita: decide lei
        } catch {
            risultati = RisultatiRicerca()
            cercato = testo
            inCorso = false
        }
    }

    /// Con la chiocciola si cercano solo persone; una libreria che non risponde vale nessuna playlist.
    private func playlistPubbliche(_ testo: String) async -> [Raccolta] {
        guard !testo.hasPrefix("@") else { return [] }
        return (try? await app.servizi.libreria.cercaPlaylist(testo)) ?? []
    }

    private func pagina(_ risultati: RisultatiRicerca) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                if !risultati.brani.isEmpty { brani(risultati.brani) }
                if !risultati.album.isEmpty { album(risultati.album) }
                if !risultati.artisti.isEmpty { artisti(risultati.artisti) }
                if !risultati.playlist.isEmpty { playlist(risultati.playlist) }
                if !risultati.persone.isEmpty { persone(risultati.persone) }
            }
            .misuraLarghezza($largo)
            .padding(.horizontal, Tema.margine)
            .padding(.top, 8)
            .padding(.bottom, Tema.sottoLettore)
        }
        .scrollIndicators(.never)
    }

    private func brani(_ brani: [Track]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            TitoloConAzione(titolo: "Songs", azione: brani.count > 6 ? (tuttiIBrani ? "Show less" : "Show all") : nil) {
                withAnimation(.molla(fermo: fermo)) { tuttiIBrani.toggle() }
            }
            let visti = tuttiIBrani ? brani : Array(brani.prefix(6))
            VStack(spacing: 2) {
                ForEach(visti) { brano in
                    // senza coda: dopo il brano scelto parte la sua radio (canzoni simili), non il resto dei risultati
                    RigaBrano(brano: brano)
                }
            }
            .padding(.horizontal, -RigaBrano.sporgenza)
            .sceltaMultipla(selezione, visti.map { SelezioneBrani.Voce(id: $0.key, brano: $0) })
        }
    }

    private func album(_ album: [Album]) -> some View {
        let colonne = Griglia.schede(largo)
        return VStack(alignment: .leading, spacing: 14) {
            TitoloSezione("Albums")
            LazyVGrid(columns: colonne, spacing: 18) {
                // una fila sola: la ricerca resta corta
                ForEach(album.prefix(colonne.count)) { disco in
                    SchedaRaccolta(figura: disco.artwork, sopra: disco.title, sotto: disco.artistLine,
                                   suona: { Scaffale.comune.suona(album: disco.id, in: app) }) {
                        app.vai(.album(disco.id))
                    }
                }
            }
        }
    }

    private func artisti(_ artisti: [Artist]) -> some View {
        let colonne = Griglia.tondi(largo)
        return VStack(alignment: .leading, spacing: 14) {
            TitoloSezione("Artists")
            LazyVGrid(columns: colonne, spacing: 18) {
                ForEach(artisti.prefix(colonne.count)) { artista in
                    SchedaRaccolta(figura: artista.image, sopra: artista.name, tonda: true) { app.vai(.artista(artista.id)) }
                }
            }
        }
    }

    /// Le playlist pubbliche, anche degli altri: copertina, nome e chi l'ha fatta, come le schede degli album. Si
    /// aprono sulla loro pagina, dove si vede quante persone le seguono e si seguono.
    private func playlist(_ liste: [Raccolta]) -> some View {
        let colonne = Griglia.schede(largo)
        return VStack(alignment: .leading, spacing: 14) {
            TitoloSezione("Playlists")
            LazyVGrid(columns: colonne, spacing: 18) {
                ForEach(liste.prefix(colonne.count)) { lista in
                    SchedaRaccolta(figura: lista.copertina, sopra: lista.titolo, sotto: lista.sottotitolo,
                                   suona: { Scaffale.comune.suona(playlist: lista.id, in: app) }) {
                        app.vai(.playlist(lista.id))
                    }
                }
            }
        }
    }

    private func persone(_ persone: [Persona]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            TitoloSezione("People")
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(persone) { persona in
                    TesseraPersona(persona: persona) { app.vai(.persona(persona.handle)) }
                }
            }
        }
    }

    /// La prima ricerca non ha niente da lasciare in pagina: al suo posto le forme di quello che arriverà.
    private var inArrivo: some View {
        VStack(alignment: .leading, spacing: 8) {
            Capsule().fill(Tema.piano).frame(width: 74, height: 16).padding(.vertical, 5)
            VStack(spacing: 2) {
                ForEach(0..<6, id: \.self) { _ in RigaInArrivo() }
            }
            .padding(.horizontal, -RigaBrano.sporgenza)
        }
        .padding(.horizontal, Tema.margine)
        .padding(.top, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .accessibilityHidden(true)
    }
}

/// Una persona fra i risultati: foto, nome, handle e a che punto è l'amicizia. Tonda come la foto che contiene.
struct TesseraPersona: View {
    let persona: Persona
    let apri: () -> Void

    @Environment(Aspetto.self) private var aspetto
    @State private var sopra = false

    var body: some View {
        Button(action: apri) {
            HStack(spacing: 11) {
                Avatar(url: persona.foto, nome: persona.nome, lato: 46, colore: Color(hex: persona.colore))
                DueRighe(sopra: persona.nome, sotto: "@" + persona.handle)
                Spacer(minLength: 4)
                if let stato {
                    Text(stato.testo)
                        .carattere(11, .grassetto)
                        .foregroundStyle(stato.pieno ? aspetto.sopraAccento : Tema.inchiostro2)
                        .padding(.horizontal, 11)
                        .frame(height: 26)
                        .background(stato.pieno ? aspetto.accento : Tema.fondo, in: .capsule)
                        // a 15 dal bordo, come sopra e sotto: resta concentrica alla tessera
                        .padding(.trailing, 10)
                }
            }
            .padding(5)
            .background(Tema.piano.opacity(sopra ? 1 : 0.86), in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(Premuto())
        .onHover { sopra = $0 }
        .accessibilityLabel("\(persona.nome), @\(persona.handle)" + (stato.map { ", \($0.testo)" } ?? ""))
    }

    /// Solo lo stato: le azioni sull'amicizia stanno nella pagina della persona.
    private var stato: (testo: String, pieno: Bool)? {
        switch persona.amicizia {
        case .nessuno: ("Add friend", true)
        case .richiestaInviata: ("Request sent", false)
        case .richiestaRicevuta: ("Respond", true)
        case .amico: ("Friends", false)
        case .io: nil
        }
    }
}
