#if os(macOS)
import AppKit
#else
import UIKit
#endif
import PlayerCloud
import PlayerModels
import SwiftUI

/// Un riconoscimento sul profilo. Il nome e la spiegazione stanno qui, il server manda solo l'identificativo;
/// il disegno sta in `DisegnoBadge`.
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

    struct Aspetto { var nome: String; var spiegazione: String }

    var aspetto: Aspetto {
        switch id {
        case "founder": .init(nome: "Founder", spiegazione: "Started the app")
        case "founder_friend": .init(nome: "GOAT", spiegazione: "Greatest of all time")
        case "supporter": .init(nome: "Supporter", spiegazione: "Bought the project a coffee")
        case "member": .init(nome: "Member" + (livello.map { ", tier \($0)" } ?? ""), spiegazione: "Supports the project every month")
        case "contributor": .init(nome: "Contributor", spiegazione: "Helped build the app")
        case "early_supporter": .init(nome: "First hundred", spiegazione: "One of the first 100 to join")
        case "season_champion": .init(nome: "Top listener", spiegazione: "First on the leaderboard")
        case "season_podium": .init(nome: "On the podium", spiegazione: "In the top three")
        case "season_top10": .init(nome: "Top ten", spiegazione: "At the top of the month's leaderboard")
        case "minutes_1k": .init(nome: "1,000 minutes", spiegazione: "Of listening")
        case "minutes_10k": .init(nome: "10,000 minutes", spiegazione: "Of listening")
        case "minutes_100k": .init(nome: "100,000 minutes", spiegazione: "Of listening")
        case "streak_7": .init(nome: "7 days in a row", spiegazione: "Listened every day for a week")
        case "streak_30": .init(nome: "30 days in a row", spiegazione: "Listened every day for a month")
        case "streak_100": .init(nome: "100 days in a row", spiegazione: "Listened every day for 100 days")
        case "curator": .init(nome: "Curator", spiegazione: "10 people follow one of their playlists")
        case "curator_100": .init(nome: "Tastemaker", spiegazione: "100 people follow one of their playlists")
        case "curator_1k": .init(nome: "Trendsetter", spiegazione: "1,000 people follow one of their playlists")
        case "host": .init(nome: "Host", spiegazione: "Started 10 jams")
        case "mover": .init(nome: "Moved in", spiegazione: "Brought their library here")
        default: .init(nome: id, spiegazione: "")
        }
    }

    /// La seconda riga del cartellino: per quelli di stagione il mese e il posto, per gli altri cosa vuol dire.
    var dettaglio: String? {
        if let stagione {
            let mese = Self.mese(stagione)
            return posto.map { "\(mese), \($0.ordinale) place" } ?? mese
        }
        return aspetto.spiegazione.isEmpty ? nil : aspetto.spiegazione
    }

    /// Quello che legge la voce di sistema: nome e dettaglio.
    var descrizione: String {
        dettaglio.map { aspetto.nome + ". " + $0 } ?? aspetto.nome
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
    /// Le due tinte della scheda e il verso della sfumatura in gradi (come nel CSS: 90 verso destra, 180 in giù).
    /// Delle tinte conta solo il colore: la luce la decide l'app.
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

    /// I numeri dietro ai badge a livelli, solo per il mio profilo: minuti ascoltati in tutto, giorni di fila adesso,
    /// persone che seguono la mia playlist pubblica più seguita, stanze ospitate con almeno 3 persone. Nullo quello che
    /// il server non manda (un server più vecchio): meglio niente che uno zero inventato.
    struct Progressi: Hashable { var minuti: Int; var serie: Int; var follower: Int?; var stanze: Int? }
    var progressi: Progressi? = nil

    // Personalizzazione in più: tutto facoltativo, tutto dentro la scheda.
    enum EffettoNome: String, CaseIterable, Hashable { case nessuno, tinta, sfumato, onda, luccichio, macchina, rilievo }
    enum CarattereNome: String, CaseIterable, Hashable { case jakarta, grotesk, serif, wide }

    /// L'anello attorno alla foto: una linea, oppure due, oppure uno dei tre temi dei membri, e la decorazione scelta
    /// (si disegna nello stesso colore, o con un tema nei colori del tema). Il colore di partenza lo dà la prima tinta del profilo; con un tema il colore
    /// resta salvato ma non si vede.
    struct Anello: Hashable {
        var colore: UInt32
        var doppio = false
        /// Falso: niente linea, solo la decorazione.
        var linea = true
        /// La decorazione scelta (l'id di `AvatarDecoration`, vedi DecorazioniFoto.swift), o nulla.
        var decorazione: String?
        /// Il tema dei membri al posto della linea (Gold, Shadow, Neon), o nulla. Con un tema la decorazione ne prende i
        /// colori.
        var tema: TemaMembro?

        init(colore: UInt32, doppio: Bool = false, linea: Bool = true, decorazione: String? = nil, tema: TemaMembro? = nil) {
            self.colore = colore; self.doppio = doppio; self.linea = linea; self.decorazione = decorazione; self.tema = tema
        }
        /// Il nome di quando l'anello poteva avere l'alone: l'alone non c'è più, resta l'anello semplice.
        init(colore: UInt32, alone: Bool) { self.init(colore: colore) }
        var alone: Bool { false }
    }

    struct Legame: Identifiable, Hashable { var id: String { url.absoluteString }; var tipo: String; var url: URL; var etichetta: String? }

    /// L'immagine dietro tutta la scheda (non la pagina: il profilo resta dentro la scheda, come su Discord), solo per i
    /// membri. `schedaOpacita` (da 0,2 a 1) è quanto è scuro il velo sopra l'immagine, `schedaSfocatura` (da 0 a 40)
    /// quanto è sfocata; vedi `SfondoIntero`.
    var sfondo: URL? = nil
    var schedaOpacita: Double = 1
    var schedaSfocatura: Double = 0
    /// Quanta parte della scheda copre la prima tinta, da 0 a 100 (`theme.mix`).
    var mix: Int = 50
    /// Il bordo della scheda in uno dei temi dei membri, o nulla.
    var bordo: TemaMembro? = nil
    /// Vero se chi ha questo profilo ha i bonus dei membri (membership o founder): solo allora bordo, anello dei temi e
    /// immagine dietro la scheda si vedono. Il mio lo dice il server (`perks.member`), quello degli altri i badge.
    var membro = false
    /// Vero se può aprire stanze pubbliche (titolo, riga, «Rooms for you»): qualsiasi sostegno, anche un caffè solo
    /// (supporter, member, founder, contributor). Il mio lo dice il server (`perks.rooms`), quello degli altri i badge.
    var stanzePubbliche = false
    var effettoNome: EffettoNome = .nessuno
    var carattereNome: CarattereNome = .jakarta
    var anello: Anello? = nil
    /// Le canzoni del profilo, fino a 3, in ordine.
    var inni: [Track] = []
    /// La prima canzone, col nome di quando ce n'era una sola: scriverla lascia solo quella.
    var inno: Track? {
        get { inni.first }
        set { inni = newValue.map { [$0] } ?? [] }
    }
    var luogo: String = ""
    var pronomi: String = ""
    var legami: [Legame] = []
    var visite: Int? = nil
    var discord: String? = nil

    /// Una playlist pubblica, come compare sul profilo.
    struct Lista: Identifiable, Hashable { var id: String; var nome: String; var copertina: URL? }

    /// L'identificativo della persona (non cambia quando cambia il nome con la chiocciola).
    var id: String = ""
    /// Il colore che rappresenta la persona negli elenchi: è la prima tinta della scheda.
    var accento: UInt32? = nil
    /// Tutti i badge ottenuti; `badge` sono quelli messi in vista, nell'ordine scelto.
    var badgeOttenuti: [Badge] = []
    /// Chi è per me questa persona.
    var amicizia: StatoAmicizia = .io
    /// Quello che sta ascoltando, se lo condivide.
    var ascolta: Track? = nil
    var suona = false
    /// Il profilo vivo: stato scritto, nota veloce, cosa ascolta (con la posizione) e la stanza che ospita.
    var vivo = Vivo()
    var playlist: [Lista] = []
    var inComune: [Persona] = []
    /// I gusti che la persona condivide (con gli amici); nulli se non li condivide.
    var gusti: TasteSummary? = nil

    var tinta: UInt32 { tinteScheda[0] }

    /// Il bordo che si vede: solo se chi ha il profilo ha ancora il diritto.
    var bordoVisibile: TemaMembro? { membro ? bordo : nil }
    /// Il tema dell'anello che si vede; senza il diritto l'anello torna una linea semplice nel suo colore.
    var temaAnelloVisibile: TemaMembro? { membro ? anello?.tema : nil }
    /// L'anello come lo vedono gli altri (come lo manda il server fuori dal profilo, per esempio in una jam): il tema
    /// solo a chi è membro.
    var anelloVisibile: Anello? {
        guard var visibile = anello else { return nil }
        if !membro { visibile.tema = nil }
        return visibile
    }
    /// Vero se l'immagine sta dietro tutta la scheda («Whole card»): c'è un'immagine e chi ha il profilo è membro.
    var schedaIntera: Bool { membro && sfondo != nil }

    /// Vero se i badge danno i bonus dei membri (member, founder o founder_friend, cioè GOAT): per i profili degli altri
    /// e per i dati di prova.
    static func membro(_ badge: [Badge]) -> Bool { badge.contains { ["member", "founder", "founder_friend"].contains($0.id) } }
    /// Vero se i badge aprono le stanze pubbliche: qualsiasi sostegno (per i dati di prova; `Perks.roomBadges` sul server).
    static func stanzePubbliche(_ badge: [Badge]) -> Bool { badge.contains { ["supporter", "member", "founder", "founder_friend", "contributor"].contains($0.id) } }
}

/// Il mio profilo: la scheda, la stagione in corso, la vetrina e le playlist pubbliche.
struct VistaProfilo: View {
    @Environment(AppModel.self) private var app
    @State private var copiato = false

    var body: some View {
        Group {
            if let profilo = app.profilo {
                PaginaProfilo(profilo: profilo) {
                    HStack(spacing: 8) {
                        PillolaScheda(titolo: "Edit profile", piena: true) { app.foglio = .modificaProfilo }
                        PillolaScheda(titolo: copiato ? "Copied" : "Share") { condividi(profilo) }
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
/// La personalizzazione sta tutta nella scheda; la pagina resta quella dell'app. Premendo un badge si apre la finestra
/// dei badge: la apre la pagina, fuori dalla scheda, così prende il tema dell'app e non quello della scheda.
struct PaginaProfilo<Azioni: View>: View {
    let profilo: Profilo
    @ViewBuilder var azioni: Azioni

    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var fermo
    @AppStorage("riduciEffettiProfili") private var ridotti = false
    @State private var badgeAperto: Badge?
    @State private var poiPersonalizza = false
    /// Il Year in music che la persona ha condiviso, se lo posso vedere (Viste/SezioneAnnoCondiviso.swift).
    @State private var annoCondiviso: Recap?
    /// Quanto è larga la pagina, per la scheda su iPhone: si misura lo scorrimento, non quello che c'è dentro.
    @State private var largo: CGFloat = 402

    var body: some View {
        ScrollView {
            Colonne(spazio: 24) {
                // su iPhone la scheda è larga quanto la pagina (sul Mac sta in una colonna di 330)
                SchedaProfilo(profilo: profilo, larghezza: Piattaforma.telefono ? largo - 2 * Tema.margine : 330, apriBadge: { badgeAperto = $0 }) { azioni }
                    // il cartellino dei badge può sporgere: la scheda sta sopra alla colonna accanto
                    .zIndex(1)
            } seconda: {
                VStack(alignment: .leading, spacing: 24) {
                    if profilo.amicizia != .io { SezioneCompatibilita(profilo: profilo) }
                    stagione
                    if let annoCondiviso { SezioneAnnoCondiviso(profilo: profilo, scheda: annoCondiviso) }
                    if !profilo.vetrina.isEmpty { vetrina }
                    if !profilo.playlist.isEmpty { playlist }
                    if !profilo.inComune.isEmpty { inComune }
                }
            }
            .padding(.horizontal, Tema.margine)
            // l'aura del bordo Shadow e il bagliore del Neon escono di una ventina di punti: in cima gli si lascia posto
            .padding(.top, profilo.bordoVisibile == .ombra || profilo.bordoVisibile == .neon ? 26 : 14)
            .padding(.bottom, Tema.sottoLettore)
        }
        .scrollIndicators(.never)
        .misuraLarghezza($largo)
        .task(id: profilo.handle) {
            annoCondiviso = nil
            annoCondiviso = await SezioneAnnoCondiviso.leggi(profilo, app)
        }
        // per il confronto di gusti con questa persona servono i miei, letti ogni tanto
        .task(id: profilo.id) { if profilo.gusti != nil, profilo.amicizia != .io { await app.gusti.aggiorna(app, amici: false) } }
        .environment(\.effettiSpenti, fermo || ridotti)
        .elenchiRete(profilo: profilo)
        .sheet(item: $badgeAperto, onDismiss: {
            // «Customize your badges»: il foglio del profilo si apre solo quando questa finestra è chiusa del tutto
            guard poiPersonalizza else { return }
            poiPersonalizza = false
            FoglioModificaProfilo.prossimaScheda = .badge
            app.foglio = .modificaProfilo
        }) { badge in
            FoglioBadge(profilo: profilo, scelto: badge,
                        personalizza: profilo.amicizia == .io ? { poiPersonalizza = true; badgeAperto = nil } : nil)
                .environment(\.effettiSpenti, fermo || ridotti)
        }
    }

    private var stagione: some View {
        Group {
            if Piattaforma.telefono {
                // su iPhone i numeri prendono tutta la riga e i pulsanti vanno sotto
                VStack(spacing: 14) {
                    HStack(spacing: 0) { numeriStagione }
                    HStack(spacing: 8) { pilloleStagione }
                }
            } else {
                HStack(spacing: 0) {
                    numeriStagione
                    Spacer(minLength: 12)
                    HStack(spacing: 8) { pilloleStagione }
                        .padding(.trailing, 16)
                }
            }
        }
        .padding(.vertical, 14)
        .background(Tema.piano, in: .rect(cornerRadius: Tema.raggio, style: .continuous))
    }

    @ViewBuilder private var numeriStagione: some View {
        if let posto = profilo.postoStagione {
            numero(posto.ordinale, "this month")
            Rectangle().fill(Tema.filo).frame(width: 1, height: 34)
        }
        numero("\(profilo.oreStagione) h", "listened")
        // i giorni di fila degli altri il server non li dice: meglio niente che uno zero inventato
        if profilo.giorniNoti {
            Rectangle().fill(Tema.filo).frame(width: 1, height: 34)
            numero("\(profilo.giorniDiFila)", profilo.giorniDiFila == 1 ? "day in a row" : "days in a row")
        }
    }

    @ViewBuilder private var pilloleStagione: some View {
        if profilo.amicizia == .io { Pillola(titolo: "Year in music", quieta: true) { app.vai(.annoInMusica) } }
        Pillola(titolo: "Leaderboard", quieta: true) { app.vai(.classifica) }
    }

    private func numero(_ valore: String, _ sotto: String) -> some View {
        VStack(spacing: 1) {
            Text(valore).carattere(21, .extra, stretto: -0.02).monospacedDigit().foregroundStyle(Tema.inchiostro)
            Text(sotto).carattere(12).foregroundStyle(Tema.inchiostro2)
        }
        .multilineTextAlignment(.center)
        .larghezzaMac(150)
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
            LazyVGrid(columns: Piattaforma.griglia(3, telefono: 2), spacing: 8) {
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
            .background(Tema.piano, in: .rect(cornerRadius: 15, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 15, style: .continuous).fill(Tema.inchiostro.opacity(sopra ? 0.04 : 0)) }
            .contentShape(.rect)
        }
        .buttonStyle(Premuto())
        .onHover { sopra = $0 }
        .accessibilityLabel(nome)
    }
}

/// Un pulsante a pillola sulla scheda del profilo: pieno d'inchiostro per l'azione principale, velato per le altre.
/// Non usa l'accento dell'app: sulla scheda comandano le tinte di chi è il profilo.
struct PillolaScheda: View {
    let titolo: String
    var piena = false
    let azione: () -> Void

    var body: some View {
        Button(action: azione) {
            Text(titolo)
                .carattere(12.5, .grassetto)
                .foregroundStyle(piena ? Tema.fondo : Tema.inchiostro)
                .padding(.horizontal, 16)
                .frame(height: 32)
                .background(piena ? Tema.inchiostro : Tema.inchiostro.opacity(0.08), in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(Premuto())
    }
}

/// La scheda del profilo, come su Discord: tutto quello che si personalizza sta qui dentro. Il testo sta al centro;
/// sotto corrono le due tinte scelte da chi è il profilo, con un filo di grana.
struct SchedaProfilo<Azioni: View>: View {
    let profilo: Profilo
    var larghezza: CGFloat = 330
    /// Cosa fare premendo un badge; nullo nell'anteprima del foglio, dove i badge non aprono niente.
    var apriBadge: ((Badge) -> Void)? = nil
    /// Falso nell'anteprima del foglio: i link non sono ancora salvati, quindi niente anteprime ricche.
    var legamiVivi = true
    @ViewBuilder var azioni: Azioni

    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var schema
    @Environment(\.effettiSpenti) private var spenti
    private let raggio: CGFloat = 22

    var body: some View {
        // con l'immagine dietro tutta la scheda la scheda è scura (testo chiaro sul velo), qualunque siano le tinte
        let intera = profilo.schedaIntera
        let tinta = TintaProfilo(profilo, intera ? .dark : schema, seguiNeutri: !intera)
        VStack(spacing: 0) {
            banner
            VStack(spacing: 12) {
                FotoProfilo(profilo: profilo, tinta: tinta, lato: 88)
                    .overlay(alignment: .top) { NotaSullaFoto(profilo: profilo) }
                    .padding(.top, -44)
                    // una decorazione sporge sotto la foto: il nome scende di poco
                    .padding(.bottom, profilo.anello?.decorazione == nil ? 0 : 8)
                VStack(spacing: 4) {
                    NomeProfilo(testo: profilo.nome, effetto: profilo.effettoNome, carattere: profilo.carattereNome, tinta: tinta)
                        .frame(maxWidth: larghezza - 40)
                    chiSono
                    RigaSeguaci(profilo: profilo).padding(.top, 4)
                }
                if !profilo.badge.isEmpty {
                    StrisciaBadge(badge: profilo.badge, margine: larghezza / 2 - 10, apri: apriBadge)
                }
                if !profilo.bio.isEmpty {
                    Text(profilo.bio).carattere(13).foregroundStyle(Tema.inchiostro2)
                        .multilineTextAlignment(.center).frame(maxWidth: 250)
                }
                // cosa ascolta adesso: sul mio profilo il lettore, su quello di un amico quello che ha detto
                SchedaAscolto(profilo: profilo, tinta: tinta)
                if !profilo.inni.isEmpty { canzoni }
                if !profilo.legami.isEmpty || profilo.discord != nil { LegamiScheda(profilo: profilo, larghezza: larghezza - 36, vivi: legamiVivi) }
                azioni
                    .padding(.top, 2)
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 20)
        }
        .frame(width: larghezza)
        .background {
            if intera, let sfondo = profilo.sfondo {
                SfondoIntero(url: sfondo, opacita: profilo.schedaOpacita, sfocatura: profilo.schedaSfocatura)
            } else {
                FondoScheda(tinta: tinta)
            }
        }
        .clipShape(.rect(cornerRadius: raggio, style: .continuous))
        // il bordo dei membri sta tutto fuori dalla scheda (dietro), con un filo dentro per Gold (sopra); il Neon sta
        // tutto sopra, come un'insegna davanti alla scheda
        .overlay { if let bordo = profilo.bordoVisibile { BordoSchedaSopra(tema: bordo, raggio: raggio) } }
        .background { if let bordo = profilo.bordoVisibile { BordoScheda(tema: bordo, raggio: raggio) } }
        // con il bianco o il nero la scheda può avere il tema opposto a quello dell'app: l'inchiostro lo segue
        .environment(\.colorScheme, intera ? .dark : tinta.schema)
    }

    /// Il banner: un'immagine (anche animata) o, senza, le tinte da sole. Con l'immagine dietro tutta la scheda il banner
    /// non si disegna: resta il suo posto, e lì si vede l'immagine. In alto a destra le visite.
    private var banner: some View {
        ZStack(alignment: .topTrailing) {
            if let banner = profilo.banner, !profilo.schedaIntera { Immagine(url: banner, anima: !spenti) } else { Color.clear }
            if let visite = profilo.visite {
                // a 10 dal bordo di una scheda con raggio 22: pillola alta 24, raggio 12
                HStack(spacing: 5) {
                    Icona("eye", misura: 10.5, peso: .semibold)
                    Text(visite.formatted(.number.locale(Locale(identifier: "en_US")))).carattere(11.5, .grassetto).monospacedDigit()
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background(.black.opacity(0.42), in: .capsule)
                .padding(10)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(visite) profile views")
                .help("Profile views")
            }
        }
        .frame(height: (profilo.banner == nil && !profilo.schedaIntera ? 96 : 118) + profilo.altezzaNota)
        .frame(maxWidth: .infinity)
        .clipped()
    }

    /// @nome, pronomi e luogo: una riga sola, quieta.
    private var chiSono: some View {
        HStack(spacing: 10) {
            Text("@" + profilo.handle).carattere(13, .semi)
            if !profilo.pronomi.isEmpty { Text(profilo.pronomi).carattere(12.5) }
            if !profilo.luogo.isEmpty {
                HStack(spacing: 3) {
                    Icona("mappin", misura: 10)
                    Text(profilo.luogo).carattere(12.5)
                }
            }
        }
        .foregroundStyle(Tema.inchiostro2)
        .lineLimit(1)
    }

    /// Le canzoni del profilo, fino a 3, in una tessera sola con un filo fra una e l'altra.
    /// Angoli concentrici: la tessera ha raggio 14, le copertine stanno a 5 dal bordo e hanno raggio 9.
    private var canzoni: some View {
        VStack(spacing: 0) {
            ForEach(Array(profilo.inni.prefix(3).enumerated()), id: \.element.id) { posto, inno in
                if posto > 0 {
                    Rectangle().fill(Tema.inchiostro.opacity(0.08)).frame(height: 1).padding(.leading, 44)
                }
                canzone(inno)
            }
        }
        .padding(5)
        .background(Tema.inchiostro.opacity(0.08), in: .rect(cornerRadius: 14, style: .continuous))
    }

    /// Una canzone del profilo: copertina, titolo e un tasto per ascoltarla.
    private func canzone(_ inno: Track) -> some View {
        let questa = app.lettore.corrente == inno
        return HStack(spacing: 10) {
            Copertina(url: inno.artwork, raggio: 9).frame(width: 34, height: 34)
            DueRighe(sopra: inno.title, sotto: inno.artistLine, misura: 12.5)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                if questa { app.lettore.alterna() } else { app.lettore.suona(inno) }
            } label: {
                Icona(questa && app.lettore.suona ? "pause.fill" : "play.fill", misura: 10, peso: .semibold)
                    .foregroundStyle(Tema.fondo)
                    .offset(x: questa && app.lettore.suona ? 0 : 0.5)
                    .frame(width: 26, height: 26)
                    .background(Tema.inchiostro, in: .circle)
                    .contentShape(.circle)
            }
            .buttonStyle(Premuto())
            .accessibilityLabel(questa && app.lettore.suona ? "Pause" : "Play \(inno.title)")
        }
        .padding(.trailing, 3)
        .frame(height: 44)
        .help("Profile song")
    }
}

extension SchedaProfilo where Azioni == EmptyView {
    init(profilo: Profilo, larghezza: CGFloat = 330, legamiVivi: Bool = true) {
        self.init(profilo: profilo, larghezza: larghezza, legamiVivi: legamiVivi) { EmptyView() }
    }
}

/// I badge in vista, in una striscia come su Discord. Passandoci sopra il badge si muove a modo suo e sopra
/// compare il cartellino col nome; il cartellino resta dentro la scheda e la sua freccia punta il badge.
/// Angoli concentrici: striscia con raggio 10, margine 3, il riquadro di ogni badge raggio 7.
struct StrisciaBadge: View {
    let badge: [Badge]
    /// Quanto può allargarsi il cartellino a destra e a sinistra del centro della striscia.
    var margine: CGFloat = 150
    /// Premendo un badge: apre la finestra dei badge.
    var apri: ((Badge) -> Void)? = nil

    @Environment(\.effettiSpenti) private var spenti
    @State private var sopra: Int?
    @State private var misura: CGSize = .zero

    /// Solo nelle prove: `PROVA_BADGE=2` tiene il terzo badge come se ci fosse il puntatore sopra, fermo a metà movimento.
    private var prova: Int? { Prova.valore("PROVA_BADGE").flatMap(Int.init) }
    private static let lato: CGFloat = 28

    var body: some View {
        let mostrati = Array(badge.prefix(6))
        let acceso = sopra ?? prova
        HStack(spacing: 1) {
            ForEach(Array(mostrati.enumerated()), id: \.element.chiave) { posto, uno in
                DisegnoBadge(id: uno.id, livello: uno.livello, lato: 22, attivo: acceso == posto, fermo: spenti,
                             istante: prova == posto ? 0.3 : nil)
                    .frame(width: Self.lato, height: Self.lato)
                    .contentShape(.rect(cornerRadius: 7, style: .continuous))
                    .onHover { dentro in
                        withAnimation(.easeOut(duration: 0.14)) {
                            if dentro { sopra = posto } else if sopra == posto { sopra = nil }
                        }
                    }
                    .onTapGesture { apri?(uno) }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(uno.descrizione)
                    .accessibilityAddTraits(apri == nil ? [] : .isButton)
                    .accessibilityAction { apri?(uno) }
            }
        }
        .padding(3)
        .background(Tema.inchiostro.opacity(0.08), in: .rect(cornerRadius: 10, style: .continuous))
        .overlay(alignment: .topLeading) {
            if let acceso, mostrati.indices.contains(acceso) {
                cartellino(mostrati[acceso], posto: acceso, quanti: mostrati.count)
            }
        }
    }

    private func cartellino(_ uno: Badge, posto: Int, quanti: Int) -> some View {
        let largo = 6 + CGFloat(quanti) * Self.lato + CGFloat(quanti - 1)
        let centro = 3 + Self.lato / 2 + CGFloat(posto) * (Self.lato + 1)
        let x = min(max(centro - misura.width / 2, largo / 2 - margine), largo / 2 + margine - misura.width)
        return CartellinoBadge(titolo: uno.aspetto.nome, dettaglio: uno.dettaglio, freccia: centro - x)
            .fixedSize()
            .onGeometryChange(for: CGSize.self) { $0.size } action: { misura = $0 }
            .opacity(misura == .zero ? 0 : 1)
            .offset(x: x, y: -misura.height - 4)
            .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .bottom)))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
