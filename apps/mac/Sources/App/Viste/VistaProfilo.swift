import AppKit
import PlayerModels
import SwiftUI

/// Un riconoscimento sul profilo. Il nome e la spiegazione stanno qui, il server manda solo l'identificativo.
struct Badge: Identifiable, Hashable {
    var id: String
    /// La stagione (`2026-11`) per quelli che si vincono a fine mese.
    var stagione: String?
    var posto: Int?
    /// Il livello, per chi è membro sostenitore (1, 2, 3).
    var livello: Int?
    /// Il giorno in cui è arrivato.
    var ottenuto: Date?

    var chiave: String { id + (stagione ?? "") }

    struct Aspetto { var icona: String; var nome: String; var spiegazione: String; var colore: UInt32 }

    var aspetto: Aspetto {
        switch id {
        case "founder": .init(icona: "crown", nome: "Founder", spiegazione: "Started the app", colore: 0xF2C66D)
        case "founder_friend": .init(icona: "sparkles", nome: "Founder's friend", spiegazione: "There from the start, alongside the person who made it", colore: 0xF4A9C0)
        case "supporter": .init(icona: "cup.and.saucer", nome: "Supporter", spiegazione: "Donated to the project", colore: 0xF3D9A4)
        case "member": .init(icona: "star", nome: "Member" + (livello.map { ", tier \($0)" } ?? ""), spiegazione: "Supports the project every month", colore: 0xF2C66D)
        case "contributor": .init(icona: "hammer", nome: "Contributor", spiegazione: "Contributed to the code", colore: 0x9FC2F5)
        case "early_supporter": .init(icona: "leaf", nome: "First hundred", spiegazione: "One of the first hundred to join", colore: 0xC9E4CA)
        case "season_champion": .init(icona: "trophy", nome: "Top listener", spiegazione: "First on the leaderboard", colore: 0xF2C66D)
        case "season_podium": .init(icona: "medal", nome: "On the podium", spiegazione: "In the top three", colore: 0xD9D9E3)
        case "season_top10": .init(icona: "rosette", nome: "Top ten", spiegazione: "At the top of the month's leaderboard", colore: 0xE6B58F)
        case "minutes_1k": .init(icona: "clock", nome: "A thousand minutes", spiegazione: "A thousand minutes of listening", colore: 0xBFD7EA)
        case "minutes_10k": .init(icona: "clock", nome: "Ten thousand minutes", spiegazione: "Ten thousand minutes of listening", colore: 0xA9C8E8)
        case "minutes_100k": .init(icona: "clock", nome: "A hundred thousand minutes", spiegazione: "A hundred thousand minutes of listening", colore: 0x8FB6E3)
        case "streak_7": .init(icona: "flame", nome: "A week in a row", spiegazione: "Seven days of listening in a row", colore: 0xF6B48A)
        case "streak_30": .init(icona: "flame", nome: "A month in a row", spiegazione: "Thirty days of listening in a row", colore: 0xF29D78)
        case "streak_100": .init(icona: "flame", nome: "A hundred days in a row", spiegazione: "A hundred days of listening in a row", colore: 0xEE8468)
        case "curator": .init(icona: "square.stack.3d.up", nome: "Curator", spiegazione: "Ten people follow one of their playlists", colore: 0xCDB8F0)
        case "host": .init(icona: "dot.radiowaves.left.and.right", nome: "Host", spiegazione: "Started ten jams", colore: 0xB7E0D2)
        case "mover": .init(icona: "shippingbox", nome: "Moved in", spiegazione: "Brought their library here", colore: 0xE3D5B8)
        default: .init(icona: "seal", nome: id, spiegazione: "", colore: 0xD9D9E3)
        }
    }

    /// La riga che compare passando sopra: nome, e per quelli di stagione il mese e il posto.
    var descrizione: String {
        var riga = aspetto.nome
        if let stagione { riga += ", " + Self.mese(stagione) }
        if let posto, posto > 1 { riga += ", \(posto.ordinale) place" }
        return aspetto.spiegazione.isEmpty ? riga : riga + ". " + aspetto.spiegazione
    }

    static func mese(_ stagione: String) -> String {
        let parti = stagione.split(separator: "-")
        guard parti.count == 2, let anno = Int(parti[0]), let mese = Int(parti[1]), (1...12).contains(mese) else { return stagione }
        let nomi = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
        return "\(nomi[mese - 1]) \(anno)"
    }
}

/// Il profilo di una persona come lo mostra l'app.
struct Profilo: Hashable {
    var nome: String
    var handle: String
    var bio: String
    var foto: URL?
    var banner: URL?
    /// I colori della sfumatura dietro al profilo (da uno a tre) e il suo verso in gradi.
    var sfumatura: [UInt32]
    var verso: Double = 135
    var badge: [Badge]
    var vetrina: [Album]
    var amici: Int
    var oreStagione: Int
    var postoStagione: Int?
    var giorniDiFila: Int
    /// Falso quando i giorni di fila non si sanno (i profili degli altri, sul server).
    var giorniNoti = true

    // Personalizzazione in più: tutto facoltativo.
    enum EffettoNome: String, CaseIterable, Hashable { case nessuno, alone, sfumato, luccichio, macchina }
    struct Anello: Hashable { var colore: UInt32; var alone: Bool }
    struct Legame: Identifiable, Hashable { var id: String { url.absoluteString }; var tipo: String; var url: URL; var etichetta: String? }

    /// Un'immagine (anche animata) dietro a tutta la pagina del profilo.
    var sfondo: URL? = nil
    /// Quanto è piena la scheda sopra lo sfondo (da 0,2 a 1) e quanto lo sfoca.
    var schedaOpacita: Double = 1
    var schedaSfocatura: Double = 0
    var effettoNome: EffettoNome = .nessuno
    var anello: Anello? = nil
    /// La canzone del profilo.
    var inno: Track? = nil
    var luogo: String = ""
    var pronomi: String = ""
    var legami: [Legame] = []
    var visite: Int? = nil
    var discord: String? = nil

    /// Una playlist pubblica, come compare sul profilo.
    struct Lista: Identifiable, Hashable { var id: String; var nome: String; var copertina: URL? }

    /// L'identificativo della persona (non cambia quando cambia il nome con la chiocciola).
    var id: String = ""
    /// L'accento scelto da chi è il profilo: colora alone, luccichio e anello. Senza, vale il primo colore della sfumatura.
    var accento: UInt32? = nil
    /// Tutti i badge ottenuti; `badge` sono quelli messi in vista, nell'ordine scelto.
    var badgeOttenuti: [Badge] = []
    /// Chi è per me questa persona.
    var amicizia: StatoAmicizia = .io
    /// Quello che sta ascoltando, se lo condivide (per il mio profilo lo dice il lettore).
    var ascolta: Track? = nil
    var suona = false
    var playlist: [Lista] = []
    var inComune: [Persona] = []

    var tinta: UInt32 { accento ?? sfumatura.first ?? Tema.accentoBase }
}

extension Profilo.Legame {
    /// I tipi di legame: nome da mostrare e segno. Segni semplici, nessun marchio.
    static let tipi: [(id: String, nome: String, icona: String)] = [
        ("sito", "Website", "globe"), ("social", "Social", "at"), ("video", "Video", "play.rectangle"),
        ("musica", "Music", "music.note"), ("codice", "Code", "chevron.left.forwardslash.chevron.right"), ("altro", "Other", "link"),
    ]

    var icona: String { Self.tipi.first { $0.id == tipo }?.icona ?? "link" }
    var nome: String { etichetta ?? url.host() ?? url.absoluteString }
}

/// Il mio profilo: la scheda, la stagione in corso, la vetrina e le playlist pubbliche.
struct VistaProfilo: View {
    @Environment(AppModel.self) private var app
    @State private var copiato = false

    var body: some View {
        Group {
            if let profilo = app.profilo {
                PaginaProfilo(profilo: profilo, brano: app.lettore.corrente, suona: app.lettore.suona) {
                    HStack(spacing: 8) {
                        Pillola(titolo: "Edit profile") { app.foglio = .modificaProfilo }
                        Pillola(titolo: copiato ? "Copied" : "Share", quieta: true) { condividi(profilo) }
                            .accessibilityLabel("Copy @\(profilo.handle)")
                    }
                }
            } else {
                Color.clear
            }
        }
        .task {
            // il profilo arriva dal servizio; chi lo modifica lo rimette qui
            if let profilo = try? await app.servizi.sociale.profilo(handle: nil) { app.profilo = profilo }
        }
    }

    private func condividi(_ profilo: Profilo) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("@" + profilo.handle, forType: .string)
        withAnimation(Tema.breve) { copiato = true }
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            withAnimation(Tema.breve) { copiato = false }
        }
    }
}

/// La pagina di un profilo, uguale per me e per gli altri: cambiano solo i pulsanti in fondo alla scheda.
struct PaginaProfilo<Azioni: View>: View {
    let profilo: Profilo
    var brano: Track?
    var suona = false
    @ViewBuilder var azioni: Azioni

    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var fermo
    @AppStorage("riduciEffettiProfili") private var ridotti = false

    var body: some View {
        GeometryReader { pagina in
            ZStack {
                if let sfondo = profilo.sfondo { SfondoProfilo(url: sfondo) }
                ScrollView {
                    HStack(alignment: .top, spacing: 22) {
                        SchedaProfilo(profilo: profilo, brano: brano, suona: suona) { azioni }
                            .frame(width: 330)
                        VStack(alignment: .leading, spacing: 24) {
                            stagione
                            if !profilo.vetrina.isEmpty { vetrina }
                            if !profilo.playlist.isEmpty { playlist }
                            if !profilo.inComune.isEmpty { inComune }
                        }
                    }
                    .padding(.horizontal, Tema.margine)
                    .padding(.top, 14)
                    .padding(.bottom, Tema.sottoLettore)
                }
                .scrollIndicators(.never)
            }
            .coordinateSpace(name: SfondoProfilo.spazio)
            .environment(\.paginaProfilo, pagina.size)
            .environment(\.effettiSpenti, fermo || ridotti)
        }
    }

    private var stagione: some View {
        HStack(spacing: 0) {
            if let posto = profilo.postoStagione {
                numero(posto.ordinale, "ranked this month")
                Rectangle().fill(Tema.filo).frame(width: 1, height: 36)
            }
            numero("\(profilo.oreStagione) h", "listened this month")
            // i giorni di fila degli altri il server non li dice: meglio niente che uno zero inventato
            if profilo.giorniNoti {
                Rectangle().fill(Tema.filo).frame(width: 1, height: 36)
                numero("\(profilo.giorniDiFila)", profilo.giorniDiFila == 1 ? "day in a row" : "days in a row")
            }
            Spacer(minLength: 12)
            Pillola(titolo: "Leaderboard", quieta: true) { app.vai(.classifica) }
                .padding(.trailing, 16)
        }
        .padding(.vertical, 14)
        .background(Tema.piano, in: .rect(cornerRadius: Tema.raggio, style: .continuous))
    }

    private func numero(_ valore: String, _ sotto: String) -> some View {
        VStack(spacing: 2) {
            Text(valore).carattere(22, .extra, stretto: -0.02).monospacedDigit().foregroundStyle(Tema.inchiostro)
            Text(sotto).carattere(12).foregroundStyle(Tema.inchiostro2)
        }
        .multilineTextAlignment(.center)
        .frame(width: 150)
        .accessibilityElement(children: .combine)
    }

    private var vetrina: some View {
        VStack(alignment: .leading, spacing: 12) {
            TitoloSezione("Showcase")
            // fino a quattro dischi stanno larghi; cinque o sei si stringono sulla stessa riga
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: max(4, min(6, profilo.vetrina.count))), spacing: 14) {
                ForEach(profilo.vetrina.prefix(6)) { album in
                    Button { app.vai(.album(album.id)) } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            Copertina(url: album.artwork).aspectRatio(1, contentMode: .fit)
                            DueRighe(sopra: album.title, sotto: album.artistLine)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(Premuto())
                    .accessibilityLabel("\(album.title), \(album.artistLine)")
                }
            }
        }
    }

    private var playlist: some View {
        VStack(alignment: .leading, spacing: 12) {
            TitoloSezione("Playlists")
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(profilo.playlist) { lista in
                    TesseraLista(nome: lista.nome, copertina: lista.copertina) { app.vai(.playlist(lista.id)) }
                }
            }
        }
    }

    private var inComune: some View {
        VStack(alignment: .leading, spacing: 12) {
            TitoloSezione("Mutual friends")
            FlussoParole(spazio: 8, interlinea: 8) {
                ForEach(profilo.inComune) { persona in
                    Button { app.vai(.persona(persona.handle)) } label: {
                        HStack(spacing: 8) {
                            Avatar(url: persona.foto, nome: persona.nome, lato: 28, colore: Color(hex: persona.colore))
                            Text(persona.nome).carattere(13, .semi).foregroundStyle(Tema.inchiostro)
                        }
                        .padding(.leading, 3).padding(.trailing, 12)
                        .frame(height: 34)
                        .background(Tema.piano, in: .capsule)
                        .contentShape(.capsule)
                    }
                    .buttonStyle(Premuto())
                    .accessibilityLabel("\(persona.nome), @\(persona.handle)")
                }
            }
        }
    }
}

/// Una tessera bassa per una playlist: copertina piccola e nome. Angoli concentrici: 15 fuori, 10 dentro a 5 dal bordo.
struct TesseraLista: View {
    let nome: String
    let copertina: URL?
    let azione: () -> Void
    @State private var sopra = false

    var body: some View {
        Button(action: azione) {
            HStack(spacing: 11) {
                Copertina(url: copertina, raggio: 10).frame(width: 46, height: 46)
                Text(nome).carattere(13, .semi).foregroundStyle(Tema.inchiostro).lineLimit(1)
                Spacer(minLength: 4)
            }
            .padding(5)
            // piena: sotto può esserci lo sfondo del profilo, che non deve trasparire
            .background(Tema.piano, in: .rect(cornerRadius: 15, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 15, style: .continuous).fill(Tema.inchiostro.opacity(sopra ? 0.04 : 0)) }
            .contentShape(.rect)
        }
        .buttonStyle(Premuto())
        .onHover { sopra = $0 }
        .accessibilityLabel(nome)
    }
}

/// La scheda del profilo. Il testo sta al centro; sotto corre la sfumatura scelta da chi è il profilo.
struct SchedaProfilo<Azioni: View>: View {
    let profilo: Profilo
    /// Quello che sta ascoltando: per me lo dice il lettore, per gli altri il servizio.
    var brano: Track?
    var suona = false
    @ViewBuilder var azioni: Azioni

    @Environment(AppModel.self) private var app
    @Environment(Aspetto.self) private var aspetto
    @Environment(\.colorScheme) private var schema
    @Environment(\.effettiSpenti) private var spenti
    @Environment(\.paginaProfilo) private var pagina
    @State private var nomeCopiato = false
    private let raggio: CGFloat = 22

    var body: some View {
        VStack(spacing: 0) {
            // Il banner: un'immagine (anche animata) o, senza, la sfumatura da sola.
            ZStack {
                if let banner = profilo.banner { Immagine(url: banner, anima: !spenti) }
            }
            .frame(height: 112)
            .frame(maxWidth: .infinity)
            .clipped()

            VStack(spacing: 12) {
                FotoProfilo(profilo: profilo, lato: 84)
                    .padding(.top, -42)
                VStack(spacing: 3) {
                    NomeProfilo(testo: profilo.nome, effetto: profilo.effettoNome, colori: profilo.sfumatura, tinta: profilo.tinta)
                    chiSono
                }
                if !profilo.badge.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(profilo.badge.prefix(6), id: \.chiave) { badge in SegnoBadge(badge: badge) }
                    }
                }
                if let brano = brano ?? profilo.ascolta {
                    HStack(spacing: 8) {
                        Barre(attive: self.brano != nil ? suona : profilo.suona, colore: aspetto.accentoTesto(schema))
                        Text(brano.title).carattere(13, .semi).foregroundStyle(Tema.inchiostro).lineLimit(1)
                        Text(brano.artistLine).carattere(12).foregroundStyle(Tema.inchiostro2).lineLimit(1)
                    }
                    .padding(.horizontal, 12).frame(height: 34)
                    .background(Tema.fondo.opacity(0.7), in: .rect(cornerRadius: raggio - 16, style: .continuous))
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Listening to \(brano.title), \(brano.artistLine)")
                }
                if !profilo.bio.isEmpty {
                    Text(profilo.bio).carattere(13).foregroundStyle(Tema.inchiostro2)
                        .multilineTextAlignment(.center).frame(maxWidth: 250)
                }
                if let inno = profilo.inno { canzone(inno) }
                if !profilo.legami.isEmpty || profilo.discord != nil { legami }
                azioni
                    .padding(.top, 2)
                if let visite = profilo.visite {
                    HStack(spacing: 5) {
                        Icona("eye", misura: 10.5)
                        Text(visite.formatted(.number.locale(Locale(identifier: "en_US")))).carattere(11).monospacedDigit()
                    }
                    .foregroundStyle(Tema.inchiostro2)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(visite) profile views")
                    .help("Profile views")
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 18)
        }
        .background { fondo }
        .clipShape(.rect(cornerRadius: raggio, style: .continuous))
    }

    /// @nome, pronomi e luogo: una riga sola, quieta.
    private var chiSono: some View {
        HStack(spacing: 10) {
            Text("@" + profilo.handle).carattere(13, .semi).foregroundStyle(Tema.inchiostro2)
            if !profilo.pronomi.isEmpty {
                Text(profilo.pronomi).carattere(12.5).foregroundStyle(Tema.inchiostro2)
            }
            if !profilo.luogo.isEmpty {
                HStack(spacing: 3) {
                    Icona("mappin", misura: 10)
                    Text(profilo.luogo).carattere(12.5)
                }
                .foregroundStyle(Tema.inchiostro2)
            }
        }
        .lineLimit(1)
    }

    /// La canzone del profilo: copertina, titolo e un tasto per ascoltarla.
    /// Raggi concentrici: la riga è a 16 dal bordo della scheda (22), la copertina a 4 dal bordo della riga.
    private func canzone(_ inno: Track) -> some View {
        let questa = app.lettore.corrente == inno
        return HStack(spacing: 9) {
            Copertina(url: inno.artwork, raggio: 2).frame(width: 30, height: 30)
            DueRighe(sopra: inno.title, sotto: inno.artistLine, misura: 12.5)
                .frame(maxWidth: 170, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)
            Button {
                if questa { app.lettore.alterna() } else { app.lettore.suona(inno) }
            } label: {
                Icona(questa && app.lettore.suona ? "pause.fill" : "play.fill", misura: 10, peso: .semibold)
                    .foregroundStyle(Tema.fondo)
                    .offset(x: questa && app.lettore.suona ? 0 : 0.5)
                    .frame(width: 24, height: 24)
                    .background(Tema.inchiostro, in: .circle)
                    .contentShape(.circle)
            }
            .buttonStyle(Premuto())
            .accessibilityLabel(questa && app.lettore.suona ? "Pause" : "Play the profile song")
        }
        .padding(.leading, 4).padding(.trailing, 7)
        .frame(height: 38)
        .background(Tema.fondo.opacity(0.7), in: .rect(cornerRadius: raggio - 16, style: .continuous))
        .help("Profile song")
    }

    private var legami: some View {
        HStack(spacing: 6) {
            ForEach(profilo.legami.prefix(6)) { legame in
                tondo(legame.icona, legame.nome) { NSWorkspace.shared.open(legame.url) }
            }
            if let discord = profilo.discord {
                tondo(nomeCopiato ? "checkmark" : "bubble.left", "Discord: \(discord). Click to copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(discord, forType: .string)
                    nomeCopiato = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.6))
                        nomeCopiato = false
                    }
                }
            }
        }
    }

    private func tondo(_ icona: String, _ etichetta: String, _ azione: @escaping () -> Void) -> some View {
        Button(action: azione) {
            Icona(icona, misura: 12)
                .foregroundStyle(Tema.inchiostro2)
                .frame(width: 28, height: 28)
                .background(Tema.fondo.opacity(0.7), in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(Premuto())
        .accessibilityLabel(etichetta)
        .help(etichetta)
    }

    /// Il piano della scheda con sopra la sfumatura del profilo, tenue: il testo deve restare leggibile.
    /// Con uno sfondo dietro la pagina, la scheda lo lascia intravedere quanto ha scelto chi è il profilo, sfocato.
    private var fondo: some View {
        ZStack {
            if let sfondo = profilo.sfondo, let pagina {
                if profilo.schedaSfocatura > 0.5 {
                    GeometryReader { geo in
                        let riquadro = geo.frame(in: .named(SfondoProfilo.spazio))
                        SfondoSfocato(url: sfondo, raggio: profilo.schedaSfocatura, larghezza: pagina.width)
                            .frame(width: pagina.width, height: pagina.height)
                            .offset(x: -riquadro.minX, y: -riquadro.minY)
                    }
                }
                Tema.piano.opacity(min(1, max(0.2, profilo.schedaOpacita)))
            } else {
                Tema.piano
            }
            let colori = profilo.sfumatura.map { Color(hex: $0) }
            if !colori.isEmpty {
                let radianti = profilo.verso * .pi / 180
                LinearGradient(colors: colori.count == 1 ? [colori[0], colori[0].opacity(0.2)] : colori,
                               startPoint: UnitPoint(x: 0.5 - cos(radianti) / 2, y: 0.5 - sin(radianti) / 2),
                               endPoint: UnitPoint(x: 0.5 + cos(radianti) / 2, y: 0.5 + sin(radianti) / 2))
                    .opacity(schema == .dark ? 0.34 : 0.5)
            }
        }
    }
}

extension SchedaProfilo where Azioni == EmptyView {
    init(profilo: Profilo, brano: Track? = nil, suona: Bool = false) {
        self.init(profilo: profilo, brano: brano, suona: suona) { EmptyView() }
    }
}

/// Un badge: un piccolo tondo piatto col suo segno. Premendolo dice cos'è, a cosa serve e quando è arrivato.
struct SegnoBadge: View {
    let badge: Badge
    @State private var aperto = false

    var body: some View {
        let aspetto = badge.aspetto
        Button { aperto = true } label: {
            Icona(aspetto.icona, misura: 11, peso: .semibold)
                .foregroundStyle(Tema.sopraAccento)
                .frame(width: 26, height: 26)
                .background(Color(hex: aspetto.colore), in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(Premuto())
        .help(aspetto.nome)
        .accessibilityLabel(badge.descrizione)
        .popover(isPresented: $aperto, arrowEdge: .bottom) { DettaglioBadge(badge: badge) }
    }
}

/// Quello che si legge premendo un badge.
struct DettaglioBadge: View {
    let badge: Badge

    var body: some View {
        let aspetto = badge.aspetto
        VStack(spacing: 10) {
            Icona(aspetto.icona, misura: 15, peso: .semibold)
                .foregroundStyle(Tema.sopraAccento)
                .frame(width: 38, height: 38)
                .background(Color(hex: aspetto.colore), in: .circle)
            VStack(spacing: 3) {
                Text(aspetto.nome).carattere(14, .grassetto).foregroundStyle(Tema.inchiostro)
                if !aspetto.spiegazione.isEmpty {
                    Text(aspetto.spiegazione).carattere(12.5).foregroundStyle(Tema.inchiostro2)
                }
            }
            if let quando {
                Text(quando).carattere(12, .semi).foregroundStyle(Tema.inchiostro2)
            }
        }
        .multilineTextAlignment(.center)
        .padding(18)
        .frame(width: 230)
    }

    /// Per i badge di stagione il mese e il posto; per gli altri il giorno in cui sono arrivati.
    private var quando: String? {
        if let stagione = badge.stagione {
            let mese = Badge.mese(stagione).prefix(1).uppercased() + Badge.mese(stagione).dropFirst()
            return badge.posto.map { "\(mese), \($0.ordinale) place" } ?? mese
        }
        guard let giorno = badge.ottenuto else { return nil }
        return "Since " + giorno.formatted(.dateTime.day().month(.wide).year().locale(Locale(identifier: "en_US")))
    }
}
