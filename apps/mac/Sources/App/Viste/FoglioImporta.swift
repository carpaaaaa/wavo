import AppKit
import PlayerModels
import SwiftUI
import UniformTypeIdentifiers

/// Portare qui la musica da un altro servizio: si scelgono i file esportati o un link, si aspetta, si legge com'è andata.
struct FoglioImporta: View {
    private enum Passo { case scelta, corsa, esito }

    @Environment(AppModel.self) private var app
    @Environment(Aspetto.self) private var aspetto
    @Environment(\.colorScheme) private var schema

    @State private var passo: Passo = .scelta
    @State private var file: [URL] = []
    @State private var link = ""
    @State private var sopraZona = false
    @State private var avanzamento = 0.0
    @State private var voceInCorso = ""
    @State private var esito: EsitoImportazione?
    @State private var rivedi = false
    @State private var avviso: String?
    @State private var lavoro: Task<Void, Never>?

    /// Cosa si può portare da ogni servizio.
    private let accettati: [(String, String)] = [
        ("Spotify", "Your data export, a CSV file, or a public playlist link"),
        ("Apple Music", "The library XML file"),
        ("YouTube Music", "The Takeout archive"),
        ("Deezer", "A public playlist link"),
        ("Others", "A CSV or text file, one song per line"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch passo {
            case .scelta: scelta
            case .corsa: corsa
            case .esito: if let esito { resoconto(esito) }
            }
        }
        .padding(24)
        .frame(width: 620)
        .background(Tema.fondo)
        .onAppear {
            // l'importazione scrive nella libreria di questa app
            Importazione.app = app
            // per provare il foglio in uno stato preciso; con `PROVA_IMPORTA_DA=<file>[:<file>…]` su file veri
            if let prova = Prova.valore("PROVA_IMPORTA") {
                if let da = Prova.valore("PROVA_IMPORTA_DA") {
                    file = da.split(separator: ":").map { URL(fileURLWithPath: String($0)) }
                } else {
                    link = Importazione.linkDiProva
                }
                if prova == "esito" { rivedi = true }
                avvia(fermaA: prova == "avanzamento" ? 0.6 : nil)
            }
        }
        // chi chiude il foglio a metà ferma l'importazione
        .onDisappear { lavoro?.cancel() }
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
            titolo("Import", "Bring your playlists and liked songs here. Each song is looked up in the catalog, one by one.")
            zona
            Campo(titolo: "Or paste a public playlist link", testo: $link, icona: "link", altezza: 40, invio: { avvia() })
            VStack(alignment: .leading, spacing: 8) {
                ForEach(accettati, id: \.0) { voce in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(voce.0).carattere(12.5, .semi).foregroundStyle(Tema.inchiostro).frame(width: 104, alignment: .leading)
                        Text(voce.1).carattere(12.5).foregroundStyle(Tema.inchiostro2).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.horizontal, 4)
            if let avviso { RigaAvviso(avviso) }
            HStack(spacing: 8) {
                Spacer()
                Pillola(titolo: "Cancel", quieta: true) { app.foglio = nil }
                Pillola(titolo: "Import") { avvia() }
                    .disabled(file.isEmpty && link.trimmingCharacters(in: .whitespaces).isEmpty)
                    .opacity(file.isEmpty && link.trimmingCharacters(in: .whitespaces).isEmpty ? 0.45 : 1)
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
        let pannello = NSOpenPanel()
        pannello.allowsMultipleSelection = true
        pannello.canChooseDirectories = true
        pannello.allowedContentTypes = [.zip, .json, .commaSeparatedText, .xml, .plainText, .folder]
        pannello.prompt = "Choose"
        guard pannello.runModal() == .OK else { return }
        withAnimation(Tema.breve) { file += pannello.urls.filter { !file.contains($0) } }
    }

    // MARK: 2. Corsa

    private var corsa: some View {
        VStack(alignment: .leading, spacing: 18) {
            titolo("Importing", "You can keep listening. At the end you'll see how it went, list by list.")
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
                Text(voceInCorso.isEmpty ? " " : voceInCorso).carattere(13).foregroundStyle(Tema.inchiostro2).lineLimit(1)
            }
            .padding(18)
            .background(Tema.piano, in: .rect(cornerRadius: Tema.raggio, style: .continuous))
            HStack {
                Spacer()
                Pillola(titolo: "Cancel", quieta: true) {
                    lavoro?.cancel()
                    withAnimation(Tema.molla) { passo = .scelta }
                }
            }
        }
    }

    // MARK: 3. Esito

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
                Spacer()
                if !esito.incerti.isEmpty, !rivedi {
                    Pillola(titolo: "Review unsure songs", quieta: true) { withAnimation(Tema.molla) { rivedi = true } }
                }
                Pillola(titolo: "Close") { app.foglio = nil }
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

    /// Parte l'importazione. `fermaA` serve solo a provare il foglio a metà strada.
    private func avvia(fermaA: Double? = nil) {
        avviso = nil
        avanzamento = 0
        voceInCorso = ""
        let scelti = file, indirizzo = link.trimmingCharacters(in: .whitespaces)
        withAnimation(Tema.molla) { passo = .corsa }
        lavoro = Task {
            do {
                let fatto = try await app.servizi.impostazioni.importa(file: scelti, link: indirizzo.isEmpty ? nil : indirizzo) { quota, voce in
                    if let fermaA, quota > fermaA { return }
                    withAnimation(Tema.breve) { avanzamento = quota }
                    voceInCorso = voce
                }
                guard !Task.isCancelled, fermaA == nil else { return }
                esito = fatto
                withAnimation(Tema.molla) { passo = .esito }
            } catch is CancellationError {
            } catch {
                avviso = error.localizedDescription
                withAnimation(Tema.molla) { passo = .scelta }
            }
        }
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
