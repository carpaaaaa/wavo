import AppKit
import PlayerModels
import SwiftUI
import UniformTypeIdentifiers

/// Modificare il profilo: a sinistra la scheda com'è mentre la si cambia, a destra i comandi, divisi per argomento.
struct FoglioModificaProfilo: View {
    enum Scheda: String, CaseIterable, Hashable {
        case identita, aspetto, musica, badge, legami, riservatezza

        var nome: String {
            switch self {
            case .identita: "Identity"
            case .aspetto: "Look"
            case .musica: "Music"
            case .badge: "Badges"
            case .legami: "Links"
            case .riservatezza: "Privacy"
            }
        }
    }

    /// Un legame mentre lo si scrive: l'indirizzo è ancora testo.
    struct LegameBozza: Identifiable, Hashable {
        let id = UUID()
        var tipo: String
        var testo: String
    }

    @Environment(AppModel.self) private var app
    @Environment(Aspetto.self) private var aspetto
    @Environment(\.colorScheme) private var schema
    @Environment(\.accessibilityReduceMotion) private var fermo
    @AppStorage("riduciEffettiProfili") private var ridotti = false

    @State private var scheda: Scheda = .identita
    @State private var pronto = false
    @State private var originale: Profilo?
    @State private var bozza = Profilo(nome: "", handle: "", bio: "", sfumatura: [Tema.accentoBase], badge: [], vetrina: [],
                                       amici: 0, oreStagione: 0, giorniDiFila: 0)
    @State private var accento: UInt32 = Tema.accentoBase
    @State private var riservatezza = Riservatezza()
    @State private var legami: [LegameBozza] = []
    @State private var discord = ""
    @State private var esitoHandle: EsitoHandle?
    @State private var avviso: String?
    @State private var attesa = false
    @State private var cercaBrano = ""
    @State private var brani: [Track] = []
    @State private var cercaDisco = ""
    @State private var dischi: [Album] = []

    var body: some View {
        HStack(spacing: 0) {
            anteprima
                .frame(width: 336)
            Rectangle().fill(Tema.filo).frame(width: 1)
            VStack(alignment: .leading, spacing: 0) {
                Text("Edit profile").carattere(21, .grassetto, stretto: -0.02).foregroundStyle(Tema.inchiostro)
                    .padding(.bottom, 14)
                SegmentiPiano(voci: Scheda.allCases.map { ($0, $0.nome) }, scelta: $scheda)
                ScrollView {
                    Group {
                        switch scheda {
                        case .identita: identita
                        case .aspetto: aspettoScheda
                        case .musica: musica
                        case .badge: badge
                        case .legami: legamiScheda
                        case .riservatezza: riservatezzaScheda
                        }
                    }
                    .padding(.vertical, 18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollIndicators(.never)
                HStack(spacing: 8) {
                    if let avviso { RigaAvviso(avviso) }
                    Spacer(minLength: 8)
                    Pillola(titolo: "Cancel", quieta: true) { app.foglio = nil }
                    Pillola(titolo: attesa ? "One moment" : "Save", azione: salva)
                        .disabled(attesa || !pronto)
                }
                .padding(.top, 12)
            }
            .padding(20)
        }
        .frame(width: 880, height: 620)
        .background(Tema.fondo)
        .task { await carica() }
        .onChange(of: accento) { _, nuovo in bozza.accento = nuovo }
    }

    // MARK: Anteprima

    /// La scheda dal vivo, sul suo sfondo se c'è: quello che si cambia a destra si vede subito qui.
    private var anteprima: some View {
        GeometryReader { geo in
            ZStack {
                if let sfondo = bozza.sfondo { SfondoProfilo(url: sfondo, sfumaBordi: false) }
                ScrollView {
                    SchedaProfilo(profilo: bozza, brano: app.lettore.corrente, suona: app.lettore.suona)
                        .frame(width: 300)
                        .padding(18)
                }
                .scrollIndicators(.never)
            }
            .coordinateSpace(name: SfondoProfilo.spazio)
            .environment(\.paginaProfilo, geo.size)
            .environment(\.effettiSpenti, fermo || ridotti)
        }
        .clipped()
    }

    // MARK: Identità

    private var identita: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                SceltaImmagine(titolo: "Photo", url: $bozza.foto, tonda: true)
                    .frame(width: 96, alignment: .leading)
                SceltaImmagine(titolo: "Banner", url: $bozza.banner)
            }
            voce("Name") { Campo(titolo: "The name others see", testo: $bozza.nome) }
            voce("@name", alto: true) {
                VStack(alignment: .leading, spacing: 6) {
                    Campo(titolo: "name", testo: $bozza.handle, prefisso: "@")
                    statoHandle.padding(.horizontal, 14)
                }
            }
            voce("Pronouns") { Campo(titolo: "How you'd like to be referred to", testo: $bozza.pronomi) }
            voce("Location") { Campo(titolo: "Where you are", testo: $bozza.luogo) }
            voce("Bio", alto: true) {
                TextField("A couple of lines about you and what you listen to", text: $bozza.bio, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(3...4)
                    .carattere(13)
                    .foregroundStyle(Tema.inchiostro)
                    .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 24)
                    .background(Tema.piano, in: .rect(cornerRadius: 16, style: .continuous))
                    .overlay(alignment: .bottomTrailing) {
                        Text("\(bozza.bio.count) of 190").carattere(11).monospacedDigit()
                            .foregroundStyle(bozza.bio.count >= 190 ? Tema.inchiostro : Tema.inchiostro3)
                            .padding(.trailing, 14).padding(.bottom, 8)
                    }
                    .accessibilityLabel("Bio")
            }
        }
        .onChange(of: bozza.bio) { _, nuova in if nuova.count > 190 { bozza.bio = String(nuova.prefix(190)) } }
        .onChange(of: bozza.handle) { _, nuovo in
            let pulito = nuovo.lowercased().filter { !$0.isWhitespace }
            if pulito != nuovo { bozza.handle = pulito }
        }
        .task(id: bozza.handle) { await controllaHandle() }
    }

    /// Sotto il nome con la chiocciola: le regole, oppure se quello nuovo è libero.
    @ViewBuilder private var statoHandle: some View {
        if bozza.handle == originale?.handle || bozza.handle.isEmpty {
            Text(RegoleHandle.inBreve).carattere(12).foregroundStyle(Tema.inchiostro2).fixedSize(horizontal: false, vertical: true)
        } else {
            switch esitoHandle {
            case .none: Text("Checking").carattere(12).foregroundStyle(Tema.inchiostro3)
            case .libero:
                HStack(spacing: 6) {
                    Icona("checkmark", misura: 10.5, peso: .bold).foregroundStyle(aspetto.accentoTesto(schema))
                    Text("@\(bozza.handle) is available. Two changes every 14 days.").carattere(12, .semi).foregroundStyle(Tema.inchiostro)
                }
            case .occupato: RigaAvviso("@\(bozza.handle) is already taken")
            case .riservato: RigaAvviso("This name can't be used")
            case .nonValido(let difetto): RigaAvviso(difetto)
            }
        }
    }

    // MARK: Aspetto

    private var aspettoScheda: some View {
        VStack(alignment: .leading, spacing: 16) {
            voce("Accent") { SceltaColore(hex: $accento, etichetta: "Accent") }
            voce("Gradient") {
                HStack(spacing: 6) {
                    ForEach(bozza.sfumatura.indices, id: \.self) { posto in
                        PozzettoColore(hex: Binding(get: { bozza.sfumatura.indices.contains(posto) ? bozza.sfumatura[posto] : Tema.accentoBase },
                                                    set: { if bozza.sfumatura.indices.contains(posto) { bozza.sfumatura[posto] = $0 } }),
                                       etichetta: "Gradient color \(posto + 1)")
                    }
                    if bozza.sfumatura.count < 3 {
                        tondino("plus", "Add a color") { bozza.sfumatura.append(bozza.sfumatura.last ?? accento) }
                    }
                    if bozza.sfumatura.count > 1 {
                        tondino("minus", "Remove the last color") { bozza.sfumatura.removeLast() }
                    }
                    Spacer(minLength: 12)
                    cursore("Angle", $bozza.verso, 0...360, "\(Int(bozza.verso))°").frame(width: 210)
                }
            }
            voce("Background", alto: true) {
                HStack(alignment: .top, spacing: 14) {
                    SceltaImmagine(titolo: "Behind the page", url: $bozza.sfondo)
                        .frame(width: 150)
                    VStack(spacing: 12) {
                        cursore("Card", $bozza.schedaOpacita, 0.2...1, "\(Int((bozza.schedaOpacita * 100).rounded())) %")
                        cursore("Blur", $bozza.schedaSfocatura, 0...30, "\(Int(bozza.schedaSfocatura.rounded()))")
                    }
                    .padding(.top, 8)
                    .disabled(bozza.sfondo == nil)
                    .opacity(bozza.sfondo == nil ? 0.4 : 1)
                }
            }
            voce("Name", alto: true) {
                HStack(spacing: 8) {
                    ForEach(Profilo.EffettoNome.allCases, id: \.self) { effetto in
                        let scelto = bozza.effettoNome == effetto
                        Button { withAnimation(Tema.breve) { bozza.effettoNome = effetto } } label: {
                            VStack(spacing: 6) {
                                NomeProfilo(testo: "Aa", effetto: effetto, colori: bozza.sfumatura, tinta: accento, misura: 18)
                                    .frame(height: 24)
                                Text(Self.nome(effetto)).carattere(10.5, .semi).foregroundStyle(scelto ? Tema.inchiostro : Tema.inchiostro2)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Tema.piano, in: .rect(cornerRadius: 12, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Tema.inchiostro, lineWidth: 1.5).opacity(scelto ? 1 : 0)
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(Premuto())
                        .accessibilityLabel("Name effect: \(Self.nome(effetto))")
                        .accessibilityAddTraits(scelto ? .isSelected : [])
                    }
                }
            }
            voce("Ring") {
                HStack(spacing: 12) {
                    SegmentiPiano(voci: [(0, "None"), (1, "Solid"), (2, "Glow")], scelta: Binding(
                        get: { bozza.anello.map { $0.alone ? 2 : 1 } ?? 0 },
                        set: { modo in
                            bozza.anello = modo == 0 ? nil : Profilo.Anello(colore: bozza.anello?.colore ?? accento, alone: modo == 2)
                        }))
                        .frame(width: 240)
                    if let anello = bozza.anello {
                        PozzettoColore(hex: Binding(get: { anello.colore }, set: { bozza.anello?.colore = $0 }), etichetta: "Ring color")
                    }
                }
            }
        }
    }

    private static func nome(_ effetto: Profilo.EffettoNome) -> String {
        switch effetto {
        case .nessuno: "None"
        case .alone: "Glow"
        case .sfumato: "Gradient"
        case .luccichio: "Shimmer"
        case .macchina: "Typewriter"
        }
    }

    private func cursore(_ titolo: String, _ valore: Binding<Double>, _ campo: ClosedRange<Double>, _ scritto: String) -> some View {
        HStack(spacing: 10) {
            Text(titolo).carattere(12.5).foregroundStyle(Tema.inchiostro2).frame(width: 62, alignment: .leading)
            Slider(value: valore, in: campo).controlSize(.small).tint(aspetto.accentoTesto(schema))
                .accessibilityLabel(titolo)
            Text(scritto).carattere(12).monospacedDigit().foregroundStyle(Tema.inchiostro2).frame(width: 38, alignment: .trailing)
        }
    }

    private func tondino(_ icona: String, _ etichetta: String, _ azione: @escaping () -> Void) -> some View {
        Button { withAnimation(Tema.breve) { azione() } } label: {
            Icona(icona, misura: 10, peso: .semibold)
                .foregroundStyle(Tema.inchiostro2)
                .frame(width: 20, height: 20)
                .background(Tema.piano, in: .circle)
                .frame(width: 28, height: 28)
                .contentShape(.circle)
        }
        .buttonStyle(Premuto())
        .accessibilityLabel(etichetta)
        .help(etichetta)
    }

    // MARK: Musica

    private var musica: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Profile song").carattere(13, .semi).foregroundStyle(Tema.inchiostro)
                if let inno = bozza.inno {
                    HStack(spacing: 10) {
                        RigaBranoBreve(brano: inno, lato: 36, raggio: 8)
                        PulsanteParole(titolo: "Remove") { withAnimation(Tema.breve) { bozza.inno = nil } }
                            .accessibilityLabel("Remove the profile song")
                    }
                    .padding(.leading, 6).padding(.trailing, 14).padding(.vertical, 6)
                    .background(Tema.piano, in: .rect(cornerRadius: 14, style: .continuous))
                }
                Campo(titolo: "Search for a song", testo: $cercaBrano, icona: "magnifyingglass")
                ForEach(brani.prefix(4)) { brano in
                    HStack(spacing: 10) {
                        RigaBranoBreve(brano: brano, lato: 36, raggio: 8)
                        pillolina("Choose") {
                            withAnimation(Tema.breve) { bozza.inno = brano; cercaBrano = ""; brani = [] }
                        }
                        .accessibilityLabel("Choose \(brano.title)")
                    }
                    .padding(.horizontal, 6)
                }
            }
            .task(id: cercaBrano) {
                guard let trovati = await cerca(cercaBrano) else { return }
                brani = trovati.brani
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("Showcase").carattere(13, .semi).foregroundStyle(Tema.inchiostro)
                if !bozza.vetrina.isEmpty {
                    HStack(spacing: 10) {
                        ForEach(bozza.vetrina.prefix(6)) { album in
                            DiscoInVetrina(album: album) {
                                withAnimation(Tema.breve) { bozza.vetrina.removeAll { $0.id == album.id } }
                            }
                        }
                    }
                    .padding(.top, 4)
                }
                if bozza.vetrina.count < 6 {
                    Campo(titolo: "Search for an album to showcase", testo: $cercaDisco, icona: "magnifyingglass")
                    ForEach(dischi.filter { disco in !bozza.vetrina.contains { $0.id == disco.id } }.prefix(4)) { disco in
                        HStack(spacing: 10) {
                            Copertina(url: disco.artwork, raggio: 8).frame(width: 36, height: 36)
                            DueRighe(sopra: disco.title, sotto: disco.artistLine).frame(maxWidth: .infinity, alignment: .leading)
                            pillolina("Add") { withAnimation(Tema.breve) { bozza.vetrina.append(disco) } }
                                .accessibilityLabel("Add \(disco.title) to the showcase")
                        }
                        .padding(.horizontal, 6)
                    }
                } else {
                    Text("The showcase is full: six albums. Remove one to add another.").carattere(12.5).foregroundStyle(Tema.inchiostro2)
                }
            }
            .task(id: cercaDisco) {
                guard let trovati = await cerca(cercaDisco) else { return }
                dischi = trovati.album
            }
        }
    }

    /// Cerca nel catalogo quando la scrittura si ferma. `nil` se nel frattempo si è scritto altro.
    private func cerca(_ testo: String) async -> RisultatiRicerca? {
        let pulito = testo.trimmingCharacters(in: .whitespaces)
        guard pulito.count >= 2 else { return RisultatiRicerca() }
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return nil }
        let trovati = (try? await app.servizi.catalogo.cerca(pulito)) ?? RisultatiRicerca()
        return Task.isCancelled ? nil : trovati
    }

    private func pillolina(_ titolo: String, _ azione: @escaping () -> Void) -> some View {
        Button(action: azione) {
            Text(titolo).carattere(12, .grassetto)
                .foregroundStyle(Tema.inchiostro)
                .padding(.horizontal, 12).frame(height: 28)
                .background(Tema.piano, in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(Premuto())
    }

    // MARK: Badge

    private var badge: some View {
        let tutti = bozza.badgeOttenuti.isEmpty ? bozza.badge : bozza.badgeOttenuti
        let altri = tutti.filter { uno in !bozza.badge.contains { $0.chiave == uno.chiave } }
        return VStack(alignment: .leading, spacing: 10) {
            Text("Shown on your profile").carattere(13, .semi).foregroundStyle(Tema.inchiostro)
            if bozza.badge.isEmpty {
                Text("None. Choose below which ones to show, up to six.").carattere(12.5).foregroundStyle(Tema.inchiostro2)
            }
            ForEach(Array(bozza.badge.enumerated()), id: \.element.chiave) { posto, uno in
                rigaBadge(uno) {
                    PulsanteIcona(nome: "chevron.up", etichetta: "Move \(uno.aspetto.nome) up", misura: 11, lato: 24,
                                  colore: posto == 0 ? Tema.inchiostro3.opacity(0.5) : Tema.inchiostro2) { spostaBadge(posto, di: -1) }
                        .disabled(posto == 0)
                    PulsanteIcona(nome: "chevron.down", etichetta: "Move \(uno.aspetto.nome) down", misura: 11, lato: 24,
                                  colore: posto == bozza.badge.count - 1 ? Tema.inchiostro3.opacity(0.5) : Tema.inchiostro2) { spostaBadge(posto, di: 1) }
                        .disabled(posto == bozza.badge.count - 1)
                    PulsanteIcona(nome: "xmark", etichetta: "Hide \(uno.aspetto.nome)", misura: 10, lato: 24) {
                        withAnimation(Tema.molla) { bozza.badge.removeAll { $0.chiave == uno.chiave } }
                    }
                }
            }
            if !altri.isEmpty {
                Text("Your other badges").carattere(13, .semi).foregroundStyle(Tema.inchiostro).padding(.top, 10)
                ForEach(altri, id: \.chiave) { uno in
                    rigaBadge(uno) {
                        pillolina("Show") { withAnimation(Tema.molla) { bozza.badge.append(uno) } }
                            .disabled(bozza.badge.count >= 6)
                            .opacity(bozza.badge.count >= 6 ? 0.4 : 1)
                            .accessibilityLabel("Show \(uno.aspetto.nome)")
                    }
                }
            }
        }
    }

    private func rigaBadge(_ uno: Badge, @ViewBuilder _ azioni: () -> some View) -> some View {
        HStack(spacing: 10) {
            Icona(uno.aspetto.icona, misura: 11, peso: .semibold)
                .foregroundStyle(Tema.sopraAccento)
                .frame(width: 26, height: 26)
                .background(Color(hex: uno.aspetto.colore), in: .circle)
            DueRighe(sopra: uno.aspetto.nome + (uno.stagione.map { ", " + Badge.mese($0) } ?? ""), sotto: uno.aspetto.spiegazione)
                .frame(maxWidth: .infinity, alignment: .leading)
            azioni()
        }
        .frame(height: 38)
    }

    private func spostaBadge(_ posto: Int, di passo: Int) {
        let arrivo = posto + passo
        guard bozza.badge.indices.contains(posto), bozza.badge.indices.contains(arrivo) else { return }
        withAnimation(Tema.molla) { bozza.badge.swapAt(posto, arrivo) }
    }

    // MARK: Legami

    private var legamiScheda: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach($legami) { $legame in
                HStack(spacing: 8) {
                    MenuPillola(titolo: Profilo.Legame.tipi.first { $0.id == legame.tipo }?.nome ?? "Other", largo: 112) {
                        ForEach(Profilo.Legame.tipi, id: \.id) { tipo in
                            Button(tipo.nome) { legame.tipo = tipo.id }
                        }
                    }
                    Campo(titolo: "https://", testo: $legame.testo, icona: Profilo.Legame.tipi.first { $0.id == legame.tipo }?.icona ?? "link")
                    PulsanteIcona(nome: "xmark", etichetta: "Remove this link", misura: 10, lato: 24) {
                        withAnimation(Tema.molla) { legami.removeAll { $0.id == legame.id } }
                    }
                }
            }
            if legami.count < 6 {
                Pillola(titolo: "Add a link", quieta: true) {
                    withAnimation(Tema.molla) { legami.append(LegameBozza(tipo: "sito", testo: "")) }
                }
            }
            Text("Up to six, only addresses that start with https.").carattere(12.5).foregroundStyle(Tema.inchiostro2)
            voce("Discord") { Campo(titolo: "Your name on Discord", testo: $discord, icona: "bubble.left") }
                .padding(.top, 12)
        }
    }

    // MARK: Riservatezza

    private var riservatezzaScheda: some View {
        VStack(alignment: .leading, spacing: 16) {
            RigaInterruttore(titolo: "Share what I listen to", sotto: "Friends see the current song", valore: $riservatezza.condividiAscolto)
            RigaInterruttore(titolo: "Private session", sotto: "For a while nothing shows or counts toward the leaderboard", valore: $riservatezza.sessionePrivata)
            RigaInterruttore(titolo: "Appear on the leaderboard", sotto: "Without it you still listen, but your name isn't there", valore: $riservatezza.inClassifica)
            RigaInterruttore(titolo: "Show profile views", sotto: "Everyone sees the number next to the eye", valore: $riservatezza.mostraVisite)
            RigaInterruttore(titolo: "Appear in search", sotto: "Without it, only people who know your @name can add you", valore: $riservatezza.trovabile)
            VStack(alignment: .leading, spacing: 8) {
                Text("Who can send you friend requests").carattere(13, .semi).foregroundStyle(Tema.inchiostro)
                SegmentiPiano(voci: [(Riservatezza.Richieste.tutti, "Everyone"), (.amiciDiAmici, "Friends of friends"), (.nessuno, "No one")],
                              scelta: $riservatezza.richieste)
                    .frame(width: 390)
            }
        }
    }

    // MARK: Pezzi

    /// Una riga del modulo: il nome a sinistra, sempre nella stessa colonna, il comando a destra.
    private func voce(_ titolo: String, alto: Bool = false, @ViewBuilder _ comando: () -> some View) -> some View {
        HStack(alignment: alto ? .top : .center, spacing: 12) {
            Text(titolo).carattere(13, .semi).foregroundStyle(Tema.inchiostro)
                // il nome sta su una riga anche quando è un filo più largo della colonna: sporge nello spazio accanto
                .fixedSize(horizontal: true, vertical: false)
                .frame(width: 76, alignment: .leading)
                .padding(.top, alto ? 10 : 0)
            comando().frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Azioni

    private func carica() async {
        if let prova = Prova.valore("PROVA_SCHEDA"), let voluta = Scheda(rawValue: prova) { scheda = voluta }
        accento = app.aspetto.accentoHex
        if let subito = app.profilo { prepara(subito) }
        if let profilo = try? await app.servizi.sociale.profilo(handle: nil) { prepara(profilo) }
        if let scelte = try? await app.servizi.sociale.riservatezza() { riservatezza = scelte }
        pronto = true
    }

    private func prepara(_ profilo: Profilo) {
        originale = profilo
        bozza = profilo
        bozza.accento = accento
        legami = profilo.legami.map { LegameBozza(tipo: $0.tipo, testo: $0.url.absoluteString) }
        discord = profilo.discord ?? ""
    }

    private func controllaHandle() async {
        esitoHandle = nil
        guard !bozza.handle.isEmpty, bozza.handle != originale?.handle else { return }
        try? await Task.sleep(for: .milliseconds(280))
        guard !Task.isCancelled else { return }
        let esito = await app.servizi.account.handleLibero(bozza.handle)
        guard !Task.isCancelled else { return }
        esitoHandle = esito
    }

    private func salva() {
        guard let originale, !attesa else { return }
        var pronti: [Profilo.Legame] = []
        for legame in legami {
            let testo = legame.testo.trimmingCharacters(in: .whitespaces)
            if testo.isEmpty { continue }
            guard let url = URL(string: testo), url.scheme == "https", url.host() != nil else {
                withAnimation(Tema.molla) { scheda = .legami }
                avviso = "Links must start with https://"
                return
            }
            pronti.append(Profilo.Legame(tipo: legame.tipo, url: url, etichetta: nil))
        }
        var modifica = ModificaProfilo(nome: bozza.nome, handle: bozza.handle, bio: bozza.bio, accento: accento,
                                       sfumatura: bozza.sfumatura, verso: bozza.verso, badgeInVista: bozza.badge)
        modifica.pronomi = bozza.pronomi.trimmingCharacters(in: .whitespaces)
        modifica.luogo = bozza.luogo.trimmingCharacters(in: .whitespaces)
        // un'immagine nuova è un file del disco; se prima c'era e ora non c'è più, va tolta
        if bozza.foto != originale.foto { modifica.nuovaFoto = bozza.foto; modifica.togliFoto = bozza.foto == nil }
        if bozza.banner != originale.banner { modifica.nuovoBanner = bozza.banner; modifica.togliBanner = bozza.banner == nil }
        if bozza.sfondo != originale.sfondo { modifica.nuovoSfondo = bozza.sfondo; modifica.togliSfondo = bozza.sfondo == nil }
        modifica.schedaOpacita = bozza.schedaOpacita
        modifica.schedaSfocatura = bozza.schedaSfocatura
        modifica.effettoNome = bozza.effettoNome
        modifica.anello = bozza.anello
        modifica.inno = bozza.inno
        modifica.vetrina = bozza.vetrina
        modifica.legami = pronti
        modifica.discord = discord
        let scelte = riservatezza, nuovoAccento = accento
        attesa = true
        avviso = nil
        Task {
            do {
                let salvato = try await app.servizi.sociale.salva(modifica)
                try await app.servizi.sociale.salva(scelte)
                app.profilo = salvato
                if app.aspetto.accentoHex != nuovoAccento { app.aspetto.accentoHex = nuovoAccento }
                app.foglio = nil
            } catch {
                avviso = error.localizedDescription
            }
            attesa = false
        }
    }
}

/// Un disco della vetrina nel foglio: passandoci sopra compare la croce per toglierlo.
struct DiscoInVetrina: View {
    let album: Album
    let togli: () -> Void
    @State private var sopra = false

    var body: some View {
        Copertina(url: album.artwork, raggio: 10)
            .frame(width: 64, height: 64)
            .overlay {
                Button(action: togli) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Tema.fondo.opacity(0.6))
                        Icona("xmark", misura: 13, peso: .semibold).foregroundStyle(Tema.inchiostro)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .opacity(sopra ? 1 : 0)
                .accessibilityLabel("Remove \(album.title) from the showcase")
            }
            .onHover { sopra = $0 }
            .animation(Tema.breve, value: sopra)
            .help(album.title)
    }
}

/// La scelta di un'immagine: si preme o ci si lascia cadere un file. Vanno bene anche quelle animate.
struct SceltaImmagine: View {
    let titolo: String
    @Binding var url: URL?
    var tonda = false
    var altezza: CGFloat = 64

    @Environment(Aspetto.self) private var aspetto
    @Environment(\.colorScheme) private var schema
    @State private var sopra = false
    @State private var bersaglio = false

    var body: some View {
        let raggio: CGFloat = tonda ? altezza / 2 : 14
        VStack(alignment: .leading, spacing: 6) {
            Button(action: scegli) {
                ZStack {
                    Tema.piano
                    if let url {
                        Immagine(url: url, raggio: raggio)
                    } else {
                        Icona("photo", misura: 14).foregroundStyle(Tema.inchiostro3)
                    }
                    if sopra, url != nil {
                        Tema.fondo.opacity(0.6)
                        Icona("pencil", misura: 13).foregroundStyle(Tema.inchiostro)
                    }
                }
                .frame(width: tonda ? altezza : nil, height: altezza)
                .frame(maxWidth: tonda ? nil : .infinity)
                .clipShape(.rect(cornerRadius: raggio, style: tonda ? .circular : .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: raggio, style: tonda ? .circular : .continuous)
                        .strokeBorder(aspetto.accentoTesto(schema), lineWidth: 1.5).opacity(bersaglio ? 1 : 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(Premuto())
            .onHover { sopra = $0 }
            .onDrop(of: [.fileURL], isTargeted: $bersaglio) { arrivi in
                guard let primo = arrivi.first else { return false }
                _ = primo.loadObject(ofClass: URL.self) { file, _ in
                    guard let file, UTType(filenameExtension: file.pathExtension)?.conforms(to: .image) == true else { return }
                    Task { @MainActor in url = file }
                }
                return true
            }
            .accessibilityLabel(url == nil ? "Choose: \(titolo)" : "Change: \(titolo)")
            .animation(Tema.breve, value: sopra)
            .animation(Tema.breve, value: bersaglio)
            HStack(spacing: 8) {
                Text(titolo).carattere(12, .semi).foregroundStyle(Tema.inchiostro2).lineLimit(1)
                if url != nil {
                    PulsanteParole(titolo: "Remove", colore: Tema.inchiostro) { withAnimation(Tema.breve) { url = nil } }
                        .accessibilityLabel("Remove: \(titolo)")
                }
            }
        }
    }

    private func scegli() {
        let pannello = NSOpenPanel()
        pannello.allowedContentTypes = [.image]
        pannello.allowsMultipleSelection = false
        pannello.canChooseDirectories = false
        pannello.prompt = "Choose"
        if pannello.runModal() == .OK, let scelto = pannello.url { url = scelto }
    }
}
