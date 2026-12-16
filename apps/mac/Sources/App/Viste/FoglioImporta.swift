#if os(macOS)
import AppKit
#else
import UIKit
#endif
import PlayerModels
import SwiftUI
import UniformTypeIdentifiers

/// Portare qui la musica da un altro servizio: si entra con l'account (Spotify, YouTube Music, Apple Music), si
/// guarda cosa c'è e si sceglie cosa portare, si aspetta, si legge com'è andata. File esportati e link restano come
/// altra strada, chiusi sotto.
struct FoglioImporta: View {
    private enum Passo { case scelta, lettura, anteprima, corsa, esito }

    @Environment(AppModel.self) private var app
    @Environment(Aspetto.self) private var aspetto
    @Environment(\.colorScheme) private var schema

    @State private var passo: Passo = .scelta
    @State private var file: [URL] = []
    @State private var link = ""
    @State private var sopraZona = false
    @State private var voceInCorso = ""
    @State private var rivedi = false
    @State private var avviso: String?
    @State private var lavoro: Task<Void, Never>?
    @State private var anteprima: AnteprimaImportazione?
    @State private var scelte: Set<String> = []
    // gli account: quelli collegati, quello che si sta collegando, la strada dei file aperta o chiusa
    @State private var collegati: Set<ServizioMusica> = []
    @State private var inCorso: ServizioMusica?
    @State private var avvisoAccount: String?
    @State private var collegamento: Task<Void, Never>?
    @State private var altriModi = false

    /// L'importazione vera sta nell'app, non qui: chiudere il foglio non la ferma.
    private var importo: ImportoInCorso? { app.importo }
    private var avanzamento: Double { importo?.quota ?? 0 }
    private var esito: EsitoImportazione? {
        get { importo?.esito }
        nonmutating set { importo?.esito = newValue }
    }
    /// Il passo che si vede: con un'importazione in corso o finita vale lei, anche a foglio appena riaperto.
    private var passoVisto: Passo {
        switch importo?.fase {
        case .corsa?: .corsa
        case .finito?: .esito
        default: passo
        }
    }

    /// Cosa si può portare da ogni servizio.
    private let accettati: [(String, String)] = [
        ("Spotify", "Your data export, a CSV file, or a public playlist link"),
        ("Apple Music", "The library XML file, from File, Library, Export Library"),
        ("YouTube Music", "The Takeout archive"),
        ("Deezer", "A public playlist or profile link"),
        ("Others", "A CSV or text file, one song per line"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch passoVisto {
            case .scelta: scelta
            case .lettura: lettura
            case .anteprima: if let anteprima { elenco(anteprima) }
            case .corsa: corsa
            case .esito: if let esito { resoconto(esito) }
            }
        }
        .padding(24)
        .larghezzaMac(620)
        .background(Tema.fondo)
        .foglioDelTelefono()
        .onAppear {
            // l'importazione scrive nella libreria di questa app
            Importazione.app = app
            collegati = Set(ServizioMusica.allCases.filter { app.servizi.impostazioni.collegato($0) })
            // per provare il foglio in uno stato preciso; con `PROVA_IMPORTA_DA=<file>[:<file>…]` su file veri.
            // `scelta` si ferma sull'elenco, `avanzamento` ed `esito` portano tutto (o tutto meno le righe di
            // `PROVA_IMPORTA_TOGLI=<nome>[,<nome>…]`); `account` mostra la prima schermata con Spotify collegato e
            // YouTube Music che aspetta l'accesso, `altri` con la strada dei file aperta.
            if let prova = Prova.valore("PROVA_IMPORTA") {
                if prova == "account" { collegati = [.spotify]; inCorso = .youtube; return }
                if prova == "altri" { altriModi = true; return }
                if let da = Prova.valore("PROVA_IMPORTA_DA") {
                    file = da.split(separator: ":").map { URL(fileURLWithPath: String($0)) }
                } else {
                    link = Importazione.linkDiProva
                }
                if prova == "esito" { rivedi = true }
                let togli = Set((Prova.valore("PROVA_IMPORTA_TOGLI") ?? "").split(separator: ",").map(String.init))
                leggi(poi: prova == "scelta" ? nil : { voci in
                    scelte = Set(voci.filter { !togli.contains($0.nome) }.map(\.id))
                    avvia(fermaA: prova == "avanzamento" ? 0.6 : nil)
                })
            }
        }
        // chi chiude il foglio ferma la lettura e il collegamento, ma non l'importazione: va avanti, con la barra in basso.
        // Il resoconto, una volta visto, si toglie.
        .onDisappear {
            lavoro?.cancel(); collegamento?.cancel()
            if let fase = app.importo?.fase, fase != .corsa { app.importo = nil }
        }
        .onChange(of: app.importo?.fase) { riportaErrore() }
        .onAppear { riportaErrore() }
    }

    private func titolo(_ testo: String, _ sotto: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(testo).carattere(21, .grassetto, stretto: -0.02).foregroundStyle(Tema.inchiostro)
            Text(sotto).carattere(13).foregroundStyle(Tema.inchiostro2).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: 1. Scelta

    private var scelta: some View {
        VStack(alignment: .leading, spacing: 18) {
            titolo("Import", "Sign in where your music is, then pick what to bring. Each song is looked up in the catalog, one by one.")
            account
            if let avvisoAccount { RigaAvviso(avvisoAccount) }
            altri
            if let avviso { RigaAvviso(avviso) }
            HStack(spacing: 8) {
                SpazioMac()
                TastoFoglio(titolo: "Cancel", quieta: true) { app.foglio = nil }
                TastoFoglio(titolo: "Continue") { leggi() }
                    .disabled(!puoLeggere)
                    .opacity(puoLeggere ? 1 : 0.45)
            }
        }
    }

    /// Gli account: una riga per servizio. Si entra nella pagina vera del servizio (o si dà il permesso del Mac),
    /// Wavo legge solo playlist e preferiti.
    private var account: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(ServizioMusica.allCases.enumerated()), id: \.element) { posto, servizio in
                if posto > 0 { Rectangle().fill(Tema.filo).frame(height: 1).padding(.vertical, 14) }
                rigaAccount(servizio)
            }
        }
        .padding(16)
        .background(Tema.piano, in: .rect(cornerRadius: Tema.raggio, style: .continuous))
    }

    private func rigaAccount(_ servizio: ServizioMusica) -> some View {
        let collegato = collegati.contains(servizio)
        let aspetta = inCorso == servizio
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(servizio.nome).carattere(13, .semi).foregroundStyle(Tema.inchiostro)
                Text(collegato ? "Connected. Your library will be in the list." : aspetta ? attesa(servizio) : servizio.cosa)
                    .carattere(12).foregroundStyle(Tema.inchiostro2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if collegato {
                PulsanteParole(titolo: "Disconnect") { scollega(servizio) }
                Icona("checkmark", misura: 12).foregroundStyle(aspetto.accentoTesto(schema)).accessibilityLabel("Connected")
            } else if aspetta {
                PulsanteParole(titolo: "Cancel") { fermaCollegamento() }
                ProgressView().controlSize(.small).accessibilityLabel("Waiting for sign-in")
            } else {
                // sul piano la pillola quieta sparirebbe: la capsula sta sul fondo, come «Choose files»
                Button { collega(servizio) } label: {
                    Text("Connect").carattere(12.5, .grassetto).foregroundStyle(Tema.inchiostro)
                        .padding(.horizontal, 16).frame(height: 32)
                        .background(Tema.fondo, in: .capsule)
                        .contentShape(.capsule)
                }
                .buttonStyle(Premuto())
                .disabled(inCorso != nil)
                .opacity(inCorso != nil ? 0.45 : 1)
                .accessibilityLabel("Connect \(servizio.nome)")
            }
        }
        .animation(Tema.breve, value: collegato)
        .animation(Tema.breve, value: aspetta)
    }

    /// Cosa succede mentre si aspetta, detto per servizio.
    private func attesa(_ servizio: ServizioMusica) -> String {
        switch servizio {
        case .spotify: "Sign in to Spotify in the window that opened."
        case .youtube: "Sign in to YouTube Music in the window that opened."
        case .apple: "Allow access to your Apple Music library."
        }
    }

    private func collega(_ servizio: ServizioMusica) {
        guard inCorso == nil else { return }
        avvisoAccount = nil
        withAnimation(Tema.breve) { inCorso = servizio }
        // se il servizio mostra un errore nella sua pagina non torna mai: «Cancel» o chiudere il foglio fermano l'attesa
        collegamento = Task {
            do {
                try await app.servizi.impostazioni.collega(musica: servizio)
                withAnimation(Tema.molla) { _ = collegati.insert(servizio) }
            } catch is CancellationError {
            } catch {
                avvisoAccount = error.localizedDescription
            }
            withAnimation(Tema.breve) { inCorso = nil }
        }
    }

    private func fermaCollegamento() {
        collegamento?.cancel()
        collegamento = nil
        withAnimation(Tema.breve) { inCorso = nil }
    }

    private func scollega(_ servizio: ServizioMusica) {
        withAnimation(Tema.molla) { _ = collegati.remove(servizio) }
        Task { await app.servizi.impostazioni.scollega(musica: servizio) }
    }

    /// Le altre strade, chiuse di serie: file esportati e link pubblici.
    private var altri: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button {
                withAnimation(Tema.molla) { altriModi.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Text("Use a file or a link instead").carattere(12.5, .semi).foregroundStyle(Tema.inchiostro2)
                    Icona("chevron.down", misura: 9).foregroundStyle(Tema.inchiostro3)
                        .rotationEffect(.degrees(altriModi ? 0 : -90))
                }
                .contentShape(.rect)
            }
            .buttonStyle(Premuto())
            .accessibilityLabel(altriModi ? "Hide files and links" : "Use a file or a link instead")
            if altriModi {
                VStack(alignment: .leading, spacing: 14) {
                    zona
                    Campo(titolo: "Or paste a public playlist link", testo: $link, icona: "link", altezza: 40, invio: { leggi() })
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(accettati, id: \.0) { voce in
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Text(voce.0).carattere(12.5, .semi).foregroundStyle(Tema.inchiostro).frame(width: 104, alignment: .leading)
                                Text(voce.1).carattere(12.5).foregroundStyle(Tema.inchiostro2).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(.horizontal, 4)
                }
                .transition(.opacity)
            }
        }
    }

    /// Dove si lasciano cadere i file. Con dei file dentro li elenca.
    private var zona: some View {
        VStack(spacing: 10) {
            if file.isEmpty {
                Icona("square.and.arrow.down", misura: 15).foregroundStyle(Tema.inchiostro2)
                Text("Drag your exported files here").carattere(13, .semi).foregroundStyle(Tema.inchiostro)
            } else {
                VStack(spacing: 4) {
                    ForEach(file, id: \.self) { url in
                        HStack(spacing: 8) {
                            Icona("doc", misura: 12).foregroundStyle(Tema.inchiostro2)
                            Text(url.lastPathComponent).carattere(13, .semi).foregroundStyle(Tema.inchiostro).lineLimit(1)
                            PulsanteIcona(nome: "xmark", etichetta: "Remove \(url.lastPathComponent)", misura: 10, lato: 22) {
                                withAnimation(Tema.breve) { file.removeAll { $0 == url } }
                            }
                        }
                    }
                }
            }
            Button(action: scegli) {
                Text(file.isEmpty ? "Choose files" : "Add more files").carattere(12.5, .grassetto)
                    .foregroundStyle(Tema.inchiostro)
                    .padding(.horizontal, 16).frame(height: 32)
                    .background(Tema.fondo, in: .capsule)
                    .contentShape(.capsule)
            }
            .buttonStyle(Premuto())
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 22)
        .background(Tema.piano, in: .rect(cornerRadius: Tema.raggio, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Tema.raggio, style: .continuous)
                .strokeBorder(aspetto.accentoTesto(schema), lineWidth: 1.5).opacity(sopraZona ? 1 : 0)
        }
        .onDrop(of: [.fileURL], isTargeted: $sopraZona) { arrivi in
            for arrivo in arrivi {
                _ = arrivo.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in
                        if !file.contains(url) { withAnimation(Tema.breve) { file.append(url) } }
                    }
                }
            }
            return true
        }
        .animation(Tema.breve, value: sopraZona)
    }

    private func scegli() {
        #if os(iOS)
        SceltaFoto.comune.scegliFile([.zip, .json, .commaSeparatedText, .xml, .plainText, .folder]) { scelti in
            withAnimation(Tema.breve) { file += scelti.filter { !file.contains($0) } }
        }
        #else
        let pannello = NSOpenPanel()
        pannello.allowsMultipleSelection = true
        pannello.canChooseDirectories = true
        pannello.allowedContentTypes = [.zip, .json, .commaSeparatedText, .xml, .plainText, .folder]
        pannello.prompt = "Choose"
        guard pannello.runModal() == .OK else { return }
        withAnimation(Tema.breve) { file += pannello.urls.filter { !file.contains($0) } }
        #endif
    }

    private var puoLeggere: Bool {
        !file.isEmpty || !link.trimmingCharacters(in: .whitespaces).isEmpty || !collegati.isEmpty
    }

    // MARK: 2. Lettura e scelta

    private var lettura: some View {
        VStack(alignment: .leading, spacing: 18) {
            titolo("Reading", "Looking for your playlists, liked songs, albums and artists.")
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(voceInCorso.isEmpty ? "Reading" : voceInCorso).carattere(13).foregroundStyle(Tema.inchiostro2).lineLimit(1)
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Tema.piano, in: .rect(cornerRadius: Tema.raggio, style: .continuous))
            HStack {
                SpazioMac()
                TastoFoglio(titolo: "Cancel", quieta: true) {
                    lavoro?.cancel()
                    withAnimation(Tema.molla) { passo = .scelta }
                }
            }
        }
    }

    /// Tutto quello che è stato trovato, scelto di serie: si toglie quello che non si vuole.
    private func elenco(_ anteprima: AnteprimaImportazione) -> some View {
        let sceglibili = anteprima.sceglibili
        let tutte = !sceglibili.isEmpty && sceglibili.allSatisfy { scelte.contains($0.id) }
        let quante = sceglibili.filter { scelte.contains($0.id) }.count
        let bloccate = anteprima.voci.filter { $0.bloccata != nil }
        return VStack(alignment: .leading, spacing: 18) {
            titolo("Choose what to import", "Everything is selected. Uncheck what you'd rather leave behind.")
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Text(quante == sceglibili.count ? (quante == 1 ? "1 selected" : "All \(quante) selected") : "\(quante) of \(sceglibili.count) selected")
                        .carattere(12, .semi).foregroundStyle(Tema.inchiostro3).monospacedDigit()
                    Spacer()
                    PulsanteParole(titolo: "Select all") { withAnimation(Tema.breve) { scelte = Set(sceglibili.map(\.id)) } }
                        .disabled(tutte).opacity(tutte ? 0.4 : 1)
                    PulsanteParole(titolo: "Select none") { withAnimation(Tema.breve) { scelte = [] } }
                        .disabled(quante == 0).opacity(quante == 0 ? 0.4 : 1)
                }
                .padding(.horizontal, 18).frame(height: 40)
                Rectangle().fill(Tema.filo).frame(height: 1)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(anteprima.voci) { voce in rigaScelta(voce) }
                    }
                    .padding(.vertical, 6)
                }
                .scrollIndicators(.automatic)
                .frame(maxHeight: 336)
                .fixedSize(horizontal: false, vertical: anteprima.voci.count <= 6)
            }
            .background(Tema.piano, in: .rect(cornerRadius: Tema.raggio, style: .continuous))

            if !bloccate.isEmpty {
                RigaAvviso(bloccate.count == 1
                           ? "\(bloccate[0].nome) can't come from your account: Spotify only shares playlists you made. Add your Spotify data export to bring it."
                           : "\(bloccate.count) playlists can't come from your account: Spotify only shares playlists you made. Add your Spotify data export to bring them.")
            }
            ForEach(anteprima.avvisi, id: \.self) { RigaAvviso($0) }
            if let avviso { RigaAvviso(avviso) }

            HStack(spacing: 8) {
                SpazioMac()
                TastoFoglio(titolo: "Back", quieta: true) {
                    avviso = nil
                    withAnimation(Tema.molla) { passo = .scelta }
                }
                TastoFoglio(titolo: quante == 0 ? "Import" : quante == 1 ? "Import 1 list" : "Import \(quante) lists") { avvia() }
                    .disabled(quante == 0)
                    .opacity(quante == 0 ? 0.45 : 1)
            }
        }
    }

    private func rigaScelta(_ voce: AnteprimaImportazione.Voce) -> some View {
        let scelta = scelte.contains(voce.id)
        let libera = voce.bloccata == nil
        return Button {
            guard libera else { return }
            withAnimation(Tema.breve) { if scelta { scelte.remove(voce.id) } else { scelte.insert(voce.id) } }
        } label: {
            HStack(spacing: 12) {
                CaselloScelta(acceso: scelta && libera, attivo: libera)
                figura(voce).frame(width: 36, height: 36)
                Text(voce.nome).carattere(13, .semi).foregroundStyle(Tema.inchiostro).lineLimit(1)
                Spacer(minLength: 8)
                Text(Self.conteggio(voce)).carattere(12.5, .medio).monospacedDigit().foregroundStyle(Tema.inchiostro2).lineLimit(1)
            }
            .padding(.horizontal, 18).frame(height: 52)
            .opacity(libera ? 1 : 0.45)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(voce.nome), \(Self.conteggio(voce))")
        .accessibilityValue(libera ? (scelta ? "Selected" : "Not selected") : "Can't be imported")
        .accessibilityAddTraits(.isButton)
    }

    /// La copertina, se c'è; se no un segno piatto per il tipo.
    @ViewBuilder private func figura(_ voce: AnteprimaImportazione.Voce) -> some View {
        if let copertina = voce.copertina {
            CopertinaViva(url: copertina, raggio: 7)
        } else {
            let segno = switch voce.tipo {
            case .preferiti: "heart"
            case .album: "square.stack"
            case .artisti: "music.mic"
            case .playlist: "music.note.list"
            }
            RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Tema.fondo)
                .overlay { Icona(segno, misura: 13).foregroundStyle(Tema.inchiostro2) }
        }
    }

    static func conteggio(_ voce: AnteprimaImportazione.Voce) -> String {
        // le playlist degli altri, lette dall'account, a volte non dicono quanti brani hanno
        guard voce.quanti > 0 else { return "" }
        let numero = voce.quanti.formatted(.number)
        switch voce.tipo {
        case .playlist, .preferiti: return voce.quanti == 1 ? "1 song" : "\(numero) songs"
        case .album: return voce.quanti == 1 ? "1 album" : "\(numero) albums"
        case .artisti: return voce.quanti == 1 ? "1 artist" : "\(numero) artists"
        }
    }

    // MARK: 3. Corsa

    private var corsa: some View {
        VStack(alignment: .leading, spacing: 18) {
            titolo("Importing", "You can close this and keep using Wavo. The progress stays at the bottom left, and at the end you'll see how it went, list by list.")
            VStack(alignment: .leading, spacing: 10) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Tema.filo)
                        Capsule().fill(aspetto.accentoTesto(schema)).frame(width: max(4, geo.size.width * avanzamento))
                    }
                }
                .frame(height: 4)
                .accessibilityElement()
                .accessibilityLabel("Progress")
                .accessibilityValue("\(Int(avanzamento * 100)) percent")
                Text(importo?.voce.isEmpty == false ? importo?.voce ?? " " : " ").carattere(13).foregroundStyle(Tema.inchiostro2).lineLimit(1)
            }
            .padding(18)
            .background(Tema.piano, in: .rect(cornerRadius: Tema.raggio, style: .continuous))
            HStack(spacing: 8) {
                SpazioMac()
                TastoFoglio(titolo: "Cancel import", quieta: true) {
                    app.importo?.ferma()
                    app.importo = nil
                    withAnimation(Tema.molla) { passo = anteprima == nil ? .scelta : .anteprima }
                }
                TastoFoglio(titolo: "Hide") { app.foglio = nil }
            }
        }
    }

    // MARK: 4. Esito

    private func resoconto(_ esito: EsitoImportazione) -> some View {
        // il titolo parla di brani: album salvati e artisti seguiti stanno solo nelle righe sotto
        let brani = esito.liste.filter(\.diBrani)
        let trovati = brani.reduce(0) { $0 + $1.trovati }, mancanti = brani.reduce(0) { $0 + $1.mancanti }
        let incerti = esito.incerti.count
        var frase = trovati == 1 ? "One song found" : "\(trovati) songs found"
        if incerti > 0 { frase += ", \(incerti) to review" }
        if mancanti > 0 { frase += mancanti == 1 ? ", one not in the catalog" : ", \(mancanti) not in the catalog" }
        return VStack(alignment: .leading, spacing: 18) {
            titolo("Done", frase + ".")
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Spacer()
                    ForEach(["Found", "Unsure", "Missing"], id: \.self) { testa in
                        Text(testa).carattere(12, .semi).foregroundStyle(Tema.inchiostro3).frame(width: 78, alignment: .trailing)
                    }
                }
                .padding(.bottom, 8)
                ForEach(Array(esito.liste.enumerated()), id: \.element.id) { posto, lista in
                    if posto > 0 { Rectangle().fill(Tema.filo).frame(height: 1) }
                    HStack(spacing: 0) {
                        Text(lista.nome).carattere(13, .semi).foregroundStyle(Tema.inchiostro).lineLimit(1)
                        Spacer(minLength: 8)
                        numero(lista.trovati, forte: true)
                        numero(lista.incerti)
                        numero(lista.mancanti)
                    }
                    .frame(height: 40)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(lista.nome): \(lista.trovati) found, \(lista.incerti) unsure, \(lista.mancanti) missing")
                }
            }
            .padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 6)
            .background(Tema.piano, in: .rect(cornerRadius: Tema.raggio, style: .continuous))

            ForEach(esito.avvisi, id: \.self) { RigaAvviso($0) }
            if rivedi, !esito.incerti.isEmpty { daRivedere(esito.incerti) }

            HStack(spacing: 8) {
                SpazioMac()
                if !esito.incerti.isEmpty, !rivedi {
                    TastoFoglio(titolo: "Review unsure songs", quieta: true) { withAnimation(Tema.molla) { rivedi = true } }
                }
                TastoFoglio(titolo: "Close") { app.foglio = nil }
            }
        }
    }

    private func numero(_ valore: Int, forte: Bool = false) -> some View {
        Text("\(valore)").carattere(13, forte ? .semi : .medio).monospacedDigit()
            .foregroundStyle(valore == 0 ? Tema.inchiostro3 : (forte ? Tema.inchiostro : Tema.inchiostro2))
            .frame(width: 78, alignment: .trailing)
    }

    /// I brani trovati senza certezza: per ognuno si sceglie quello giusto, o si salta.
    private func daRivedere(_ incerti: [EsitoImportazione.Incerto]) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(incerti) { incerto in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(incerto.cercato).carattere(13, .semi).foregroundStyle(Tema.inchiostro).lineLimit(1)
                            Text(incerto.lista).carattere(12).foregroundStyle(Tema.inchiostro3).lineLimit(1)
                            Spacer(minLength: 8)
                            PulsanteParole(titolo: "Skip") { risolvi(incerto, con: nil) }
                                .accessibilityLabel("Skip \(incerto.cercato)")
                        }
                        ForEach(incerto.candidati) { brano in
                            HStack(spacing: 10) {
                                RigaBranoBreve(brano: brano, lato: 34, raggio: 7)
                                Button { risolvi(incerto, con: brano) } label: {
                                    Text("This one").carattere(12, .grassetto)
                                        .foregroundStyle(Tema.inchiostro)
                                        .padding(.horizontal, 12).frame(height: 28)
                                        .background(Tema.fondo, in: .capsule)
                                        .contentShape(.capsule)
                                }
                                .buttonStyle(Premuto())
                                .accessibilityLabel("This one: \(brano.title), \(brano.artistLine)")
                            }
                        }
                    }
                }
            }
            .padding(18)
        }
        .scrollIndicators(.never)
        .frame(maxHeight: 250)
        .background(Tema.piano, in: .rect(cornerRadius: Tema.raggio, style: .continuous))
    }

    // MARK: Azioni

    /// Legge le sorgenti e mostra l'elenco, tutto scelto. `poi` (solo per le prove) parte subito dopo con le righe.
    private func leggi(poi: ((_ voci: [AnteprimaImportazione.Voce]) -> Void)? = nil) {
        guard puoLeggere else { return }
        avviso = nil
        voceInCorso = ""
        let scelti = file, indirizzo = link.trimmingCharacters(in: .whitespaces)
        withAnimation(Tema.molla) { passo = .lettura }
        lavoro = Task {
            do {
                let letta = try await app.servizi.impostazioni.anteprimaImportazione(file: scelti, link: indirizzo.isEmpty ? nil : indirizzo)
                guard !Task.isCancelled else { return }
                anteprima = letta
                scelte = Set(letta.sceglibili.map(\.id))
                withAnimation(Tema.molla) { passo = .anteprima }
                poi?(letta.sceglibili)
            } catch is CancellationError {
            } catch {
                avviso = error.localizedDescription
                withAnimation(Tema.molla) { passo = .scelta }
            }
        }
    }

    /// Parte l'importazione delle righe scelte. `fermaA` serve solo a provare il foglio a metà strada.
    private func avvia(fermaA: Double? = nil) {
        guard !scelte.isEmpty, app.importo == nil else { return }
        avviso = nil
        let scelte = scelte
        let nuovo = ImportoInCorso()
        app.importo = nuovo
        let app = app
        withAnimation(Tema.molla) { passo = .corsa }
        nuovo.lavoro = Task { @MainActor in
            do {
                let fatto = try await app.servizi.impostazioni.importa(scelte: scelte) { quota, voce in
                    if let fermaA, quota > fermaA {
                        // solo nelle prove: a metà strada, e con `PROVA_IMPORTA_BARRA=1` anche a foglio chiuso
                        if Prova.valore("PROVA_IMPORTA_BARRA") != nil { app.foglio = nil }
                        return
                    }
                    withAnimation(Tema.breve) { nuovo.quota = quota }
                    nuovo.voce = voce
                }
                guard !Task.isCancelled, fermaA == nil else { return }
                nuovo.esito = fatto
                withAnimation(Tema.molla) { nuovo.fase = .finito }
            } catch is CancellationError {
            } catch {
                nuovo.fase = .fallito(error.localizedDescription)
            }
        }
    }

    /// Un'importazione fermata da un errore: si torna alla scelta con il motivo scritto, e la barra sparisce.
    private func riportaErrore() {
        guard case .fallito(let motivo)? = app.importo?.fase else { return }
        avviso = motivo
        app.importo = nil
        withAnimation(Tema.molla) { passo = anteprima == nil ? .scelta : .anteprima }
    }

    private func risolvi(_ incerto: EsitoImportazione.Incerto, con brano: Track?) {
        Task {
            await app.servizi.impostazioni.risolvi(incerto: incerto.id, con: brano)
            withAnimation(Tema.molla) {
                esito?.incerti.removeAll { $0.id == incerto.id }
                // chi sceglie il brano giusto lo porta fra i trovati
                if let posto = esito?.liste.firstIndex(where: { $0.nome == incerto.lista }) {
                    esito?.liste[posto].incerti = max(0, (esito?.liste[posto].incerti ?? 1) - 1)
                    if brano != nil { esito?.liste[posto].trovati += 1 } else { esito?.liste[posto].mancanti += 1 }
                }
            }
        }
    }
}

/// La casella di una riga da scegliere: piena nell'accento con la spunta, vuota con un filo.
struct CaselloScelta: View {
    let acceso: Bool
    var attivo = true
    @Environment(Aspetto.self) private var aspetto
    @Environment(\.colorScheme) private var schema

    var body: some View {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
            .fill(acceso ? aspetto.accento : Color.clear)
            .overlay {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(acceso ? Color.clear : Tema.inchiostro3, lineWidth: 1.2)
            }
            .overlay {
                if acceso { Image(systemName: "checkmark").font(.system(size: 9.5, weight: .bold)).foregroundStyle(aspetto.sopraAccento) }
            }
            .frame(width: 18, height: 18)
            .opacity(attivo ? 1 : 0)
    }
}
