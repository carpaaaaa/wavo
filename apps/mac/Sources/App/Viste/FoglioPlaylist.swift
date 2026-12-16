#if os(macOS)
import AppKit
#else
import UIKit
#endif
import PlayerModels
import SwiftUI
import UniformTypeIdentifiers

/// Il foglio per fare una playlist nuova o cambiarne una: copertina, nome, descrizione, chi la vede.
struct FoglioPlaylist: View {
    /// `nil` per crearne una nuova.
    let id: String?
    /// I brani con cui nasce una playlist nuova (dal selettore «Add to playlist»).
    var brani: [Track] = []

    @Environment(AppModel.self) private var app
    @Environment(Aspetto.self) private var aspetto
    @Environment(\.colorScheme) private var schema

    @State private var originale: Raccolta?
    @State private var nome = ""
    @State private var descrizione = ""
    @State private var visibilita: Raccolta.Visibilita = .privata
    @State private var collaborativa = false
    /// Gli amici fra cui scegliere chi può cambiare i brani, e quelli scelti (per id).
    @State private var amici: [Persona] = []
    @State private var scelti: Set<String> = []
    @State private var sceltiPrima: Set<String> = []
    /// La figura che si vede nel riquadro: quella di prima o il file appena scelto.
    @State private var figura: URL?
    @State private var nuovoFile: URL?
    @State private var figuraTolta = false
    @State private var sopraFigura = false
    @State private var fileSopra = false
    @State private var salvando = false
    /// La playlist nuova già creata da un Save andato male a metà: riprovando si usa questa, non se ne fa un'altra.
    @State private var creata: Raccolta?
    @State private var braniMessi = false
    @State private var errore: String?
    @FocusState private var scrivo: Bool

    private static let limite = 300
    private var nomePulito: String { nome.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(id == nil ? "New playlist" : "Edit playlist")
                .carattere(21, .grassetto, stretto: -0.02)
                .foregroundStyle(Tema.inchiostro)

            HStack(alignment: .top, spacing: 16) {
                riquadroFigura
                VStack(spacing: 10) {
                    TextField("Name", text: $nome)
                        .textFieldStyle(.plain)
                        .carattere(13, .semi)
                        .foregroundStyle(Tema.inchiostro)
                        .focused($scrivo)
                        .padding(.horizontal, 12)
                        .frame(height: 38)
                        .background(Tema.piano, in: .rect(cornerRadius: 10, style: .continuous))
                        .accessibilityLabel("Name")
                    campoDescrizione
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Who can see it").carattere(13, .semi).foregroundStyle(Tema.inchiostro)
                    Segmenti(voci: Raccolta.Visibilita.allCases.map { ($0, $0.nome) }, scelta: $visibilita)
                    Text(visibilita.spiegazione).carattere(12).foregroundStyle(Tema.inchiostro2)
                }
                Rectangle().fill(Tema.filo).frame(height: 1)
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Collaborative").carattere(13, .semi).foregroundStyle(Tema.inchiostro)
                        Text("Friends you choose can add, remove and move songs").carattere(12).foregroundStyle(Tema.inchiostro2)
                    }
                    Spacer(minLength: 0)
                    Toggle("Collaborative", isOn: $collaborativa.animation(Tema.molla))
                        .labelsHidden().toggleStyle(.switch).controlSize(.small).tint(aspetto.accentoTesto(schema))
                }
                if collaborativa { sceltaAmici }
            }
            .padding(16)
            .background(Tema.piano, in: .rect(cornerRadius: Tema.raggio, style: .continuous))

            #if os(iOS)
            // sull'iPhone l'avviso sopra e i due tasti larghi sotto, uno accanto all'altro
            if let errore { Text(errore).carattere(13).foregroundStyle(Tema.inchiostro2) }
            #endif
            HStack(spacing: 8) {
                #if os(macOS)
                if let errore {
                    Text(errore).carattere(12).foregroundStyle(Tema.inchiostro2).lineLimit(2)
                }
                #endif
                SpazioMac()
                TastoFoglio(titolo: "Cancel", quieta: true) { app.foglio = nil }
                    .keyboardShortcut(.cancelAction)
                TastoFoglio(titolo: "Save") { Task { await salva() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(nomePulito.isEmpty || salvando)
                    .opacity(nomePulito.isEmpty ? 0.45 : 1)
            }
            .padding(.top, 2)
        }
        .padding(24)
        .larghezzaMac(520)
        .background(Tema.fondo)
        .foglioDelTelefono()
        .task { await leggi() }
    }

    // MARK: Pezzi

    /// Chi può cambiare i brani: gli amici, uno per uno.
    private var sceltaAmici: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(scelti.isEmpty ? "Who can edit" : scelti.count == 1 ? "1 friend can edit" : "\(scelti.count) friends can edit")
                    .carattere(12, .semi).foregroundStyle(Tema.inchiostro3)
                Spacer()
                if !amici.isEmpty {
                    let tutti = amici.allSatisfy { scelti.contains($0.id) }
                    PulsanteParole(titolo: tutti ? "Select none" : "Select all") {
                        withAnimation(Tema.breve) { scelti = tutti ? [] : Set(amici.prefix(50).map(\.id)) }
                    }
                }
            }
            if amici.isEmpty {
                Text("Add friends first, then choose them here.").carattere(12.5).foregroundStyle(Tema.inchiostro2)
                    .padding(.vertical, 6)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(amici) { amico in rigaAmico(amico) }
                    }
                }
                .scrollIndicators(.automatic)
                .frame(maxHeight: 184)
                .fixedSize(horizontal: false, vertical: amici.count <= 4)
            }
        }
        .transition(.opacity)
    }

    private func rigaAmico(_ amico: Persona) -> some View {
        let scelto = scelti.contains(amico.id)
        return Button {
            withAnimation(Tema.breve) {
                if scelto { scelti.remove(amico.id) } else if scelti.count < 50 { scelti.insert(amico.id) }
            }
        } label: {
            HStack(spacing: 10) {
                CaselloScelta(acceso: scelto)
                Avatar(url: amico.foto, nome: amico.nome, lato: 28, colore: Color(hex: amico.colore))
                Text(amico.nome).carattere(13, .semi).foregroundStyle(Tema.inchiostro).lineLimit(1)
                Text("@" + amico.handle).carattere(12).foregroundStyle(Tema.inchiostro3).lineLimit(1)
                Spacer(minLength: 0)
            }
            .frame(height: 40)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(amico.nome), @\(amico.handle)")
        .accessibilityValue(scelto ? "Can edit" : "Can't edit")
        .accessibilityAddTraits(.isButton)
    }

    /// La descrizione: più righe, col conto dei caratteri nell'angolo.
    private var campoDescrizione: some View {
        TextField("Description, if you like", text: $descrizione, axis: .vertical)
            .textFieldStyle(.plain)
            .lineLimit(3, reservesSpace: true)
            .carattere(13)
            .foregroundStyle(Tema.inchiostro)
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .frame(height: 84)
            .background(Tema.piano, in: .rect(cornerRadius: 10, style: .continuous))
            .overlay(alignment: .bottomTrailing) {
                Text("\(descrizione.count)/\(Self.limite)")
                    .carattere(10.5).monospacedDigit()
                    .foregroundStyle(Tema.inchiostro3)
                    .padding(.trailing, 10).padding(.bottom, 8)
                    .accessibilityLabel("\(descrizione.count) of \(Self.limite) characters")
            }
            .onChange(of: descrizione) { _, nuova in
                if nuova.count > Self.limite { descrizione = String(nuova.prefix(Self.limite)) }
            }
            .accessibilityLabel("Description")
    }

    /// Il riquadro della copertina: si preme per scegliere un'immagine, o ce la si lascia cadere sopra.
    private var riquadroFigura: some View {
        Button { scegli() } label: {
            ZStack {
                if let figura {
                    CopertinaViva(url: figura.ridotta(a: 500))
                } else {
                    Tema.piano.clipShape(.rect(cornerRadius: Tema.raggioCopertina, style: .continuous))
                    VStack(spacing: 6) {
                        Icona("photo", misura: 15).foregroundStyle(Tema.inchiostro2)
                        Text("Cover").carattere(12, .semi).foregroundStyle(Tema.inchiostro2)
                    }
                }
            }
            .frame(width: 132, height: 132)
            .overlay {
                if fileSopra {
                    RoundedRectangle(cornerRadius: Tema.raggioCopertina, style: .continuous)
                        .strokeBorder(aspetto.accentoTesto(schema), lineWidth: 2)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(Premuto())
        .overlay(alignment: .topTrailing) {
            if figura != nil, sopraFigura {
                // a 6 dal bordo di una figura di raggio 12: tondo, sta nell'angolo senza toccarlo
                Button { togliFigura() } label: {
                    Icona("xmark", misura: 9, peso: .bold)
                        .foregroundStyle(Tema.inchiostro)
                        .frame(width: 22, height: 22)
                        .background(Tema.fondo, in: .circle)
                        .contentShape(.circle)
                }
                .buttonStyle(Premuto())
                .padding(6)
                .accessibilityLabel("Remove cover")
                .help("Remove cover")
            }
        }
        .onHover { sopraFigura = $0 }
        .dropDestination(for: URL.self) { indirizzi, _ in
            guard let file = indirizzi.first(where: Self.immagine) else { return false }
            metti(file)
            return true
        } isTargeted: { fileSopra = $0 }
        .accessibilityLabel(figura == nil ? "Choose a cover" : "Change cover")
        .help("Choose an image, animated ones too, or drag it here")
    }

    private static func immagine(_ url: URL) -> Bool {
        url.isFileURL && (UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) ?? false)
    }

    // MARK: Azioni

    private func leggi() async {
        let amiciLetti = (try? await app.servizi.sociale.amici()) ?? []
        guard let id else {
            amici = amiciLetti
            scrivo = true
            return
        }
        guard let letta = try? await app.servizi.libreria.playlist(id) else { amici = amiciLetti; return }
        // chi collabora già resta nell'elenco anche se non è più fra gli amici, così lo si può togliere
        let altri = letta.collaboratori.filter { collaboratore in !amiciLetti.contains { $0.id == collaboratore.id } }
        amici = altri + amiciLetti
        scelti = Set(letta.collaboratori.map(\.id))
        sceltiPrima = scelti
        originale = letta
        nome = letta.titolo
        descrizione = letta.descrizione
        visibilita = letta.visibilita
        collaborativa = letta.collaborativa
        figura = letta.figura
    }

    private func scegli() {
        #if os(macOS)
        let pannello = NSOpenPanel()
        pannello.allowedContentTypes = [.image]
        pannello.allowsMultipleSelection = false
        pannello.canChooseDirectories = false
        pannello.prompt = "Choose"
        pannello.message = "Choose an image for the cover"
        if pannello.runModal() == .OK, let file = pannello.url { metti(file) }
        #else
        SceltaFoto.comune.chiedi { metti($0) }
        #endif
    }

    private func metti(_ file: URL) {
        Indirizzi.scelto(file)
        withAnimation(Tema.breve) {
            figura = file
            nuovoFile = file
            figuraTolta = false
        }
    }

    private func togliFigura() {
        withAnimation(Tema.breve) {
            nuovoFile = nil
            figuraTolta = true
            // senza immagine scelta torna la copertina del primo brano, se c'è
            figura = originale?.voci.first?.brano.artwork
        }
    }

    private func salva() async {
        guard !nomePulito.isEmpty, !salvando else { return }
        salvando = true
        defer { salvando = false }
        let libreria = app.servizi.libreria
        do {
            var raccolta: Raccolta
            if let originale { raccolta = originale } else if let creata { raccolta = creata } else {
                raccolta = try await libreria.crea(nome: nomePulito)
                creata = raccolta
            }
            if originale == nil, !brani.isEmpty, !braniMessi {
                try await libreria.aggiungi(brani, a: raccolta.id)
                braniMessi = true
            }
            raccolta.titolo = nomePulito
            raccolta.descrizione = descrizione.trimmingCharacters(in: .whitespacesAndNewlines)
            raccolta.visibilita = visibilita
            raccolta.collaborativa = collaborativa
            try await libreria.salva(raccolta)
            // chi può cambiare i brani: solo se la scelta è cambiata (una playlist nuova parte senza nessuno)
            if collaborativa, scelti != sceltiPrima {
                try await libreria.imposta(collaboratori: amici.filter { scelti.contains($0.id) }, in: raccolta.id)
            }
            if let nuovoFile {
                _ = try await libreria.impostaCopertina(raccolta.id, file: nuovoFile)
            } else if figuraTolta {
                _ = try await libreria.impostaCopertina(raccolta.id, file: nil)
            }
            await Scaffale.comune.cambiata(app)
            app.foglio = nil
            // una playlist nuova si apre subito: è lì che si riempie
            if id == nil { app.vai(.playlist(raccolta.id)) }
        } catch {
            errore = (error as? Avviso)?.testo ?? "Couldn't save. Try again"
        }
    }
}
