#if os(macOS)
import AppKit
#else
import UIKit
#endif
import PlayerCloud
import PlayerCore
import SwiftUI
import UniformTypeIdentifiers

/// «Year in music»: il riassunto di quello che hai ascoltato, fatto tutto su questo Mac, in una scheda da salvare,
/// copiare o condividere sul profilo. Niente parte per il server finché non si preme Share (`FoglioCondividiAnno`):
/// allora vanno solo i numeri della scheda, e solo le parti scelte.
///
/// I periodi si leggono dal libro dei giorni (`DiarioAscolti`), che comincia dal giorno in cui l'app lo ha acceso:
/// quando un periodo comincia prima, la pagina lo dice (`copertura`) e la scheda porta la data da cui vale.
struct VistaAnnoInMusica: View {
    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var schema

    @State private var periodo: YearInMusic.Period = .year
    @State private var riassunto: YearInMusic.Summary?
    /// Quello che il server sa (tempo totale, serie migliore, ultimi 30 giorni); finché non arriva si usa quello locale.
    @State private var cifre: YearInMusic.ServerFigures?
    @State private var stileScelto: SchedaAnno.Stile?
    @State private var copiato = false
    @State private var avviso: String?
    /// La scheda che ho condiviso sul profilo, se c'è.
    @State private var condivisa: Recap?
    @State private var foglio: FoglioAperto?
    @State private var linkCopiato = false
    @State private var togliendo = false
    /// Vero se non si è riusciti a sapere cosa c'è sul profilo (senza rete): né Share né «non condivisa».
    @State private var profiloIgnoto = false
    /// Una riga dopo Share: se gli amici sono stati avvisati o no.
    @State private var esitoAvviso: String?

    private enum FoglioAperto: String, Identifiable { case nuova, aggiorna; var id: String { rawValue } }

    private var stile: SchedaAnno.Stile { stileScelto ?? (schema == .dark ? .scuro : .chiaro) }
    /// Quanto si riduce la scheda di 1080 per 1440 per stare nella pagina.
    private let scala: CGFloat = Piattaforma.telefono ? 0.32 : 0.44

    var body: some View {
        ScrollView {
            Colonne(spazio: 44) {
                comandi
                    .larghezzaMac(400, alignment: .leading)
            } seconda: {
                if let riassunto, !riassunto.isEmpty {
                    anteprima(AnnoTesti.dati(riassunto))
                } else {
                    vuoto
                }
            }
            .frame(maxWidth: 1100, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Tema.margine)
            .padding(.top, 14)
            .padding(.bottom, Tema.sottoLettore)
        }
        .scrollIndicators(.never)
        .onAppear { ricalcola() }
        .onChange(of: periodo) { ricalcola() }
        .task {
            if let prova = Prova.valore("PROVA_PERIODO"), let voluto = YearInMusic.Period(rawValue: prova) { periodo = voluto }
            await leggiCondivisa()
            cifre = await app.servizi.gusti.cifreAscolto()
            ricalcola()
        }
        .sheet(item: $foglio) { aperto in
            FoglioCondividiAnno(prima: aperto == .aggiorna ? condivisa : nil, periodoIniziale: periodo, cifre: cifre,
                                fatto: { fatta, chiesto in
                                    condivisa = fatta.recap
                                    esitoAvviso = !chiesto ? nil
                                        : fatta.toldFriends ? "Your friends were told."
                                        : "Friends weren't told this time: it happens at most once a week."
                                    foglio = nil
                                }, chiudi: { foglio = nil })
        }
    }

    // MARK: Comandi

    private var comandi: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Year in music").carattere(34, .extra, stretto: -0.03).foregroundStyle(Tema.inchiostro)
                Text("What you played, worked out on this Mac.").carattere(13).foregroundStyle(Tema.inchiostro2)
            }
            SegmentiPiano(voci: [(YearInMusic.Period.year, "This year"), (.last30Days, "Last 30 days"), (.allTime, "All time")], scelta: $periodo)
            if let riassunto, !riassunto.isEmpty {
                Text(AnnoTesti.copertura(riassunto)).carattere(13).foregroundStyle(Tema.inchiostro2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let riassunto, !riassunto.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        if condivisa == nil, !profiloIgnoto { Pillola(titolo: "Share") { foglio = .nuova } }
                        Pillola(titolo: "Save image", quieta: condivisa == nil && !profiloIgnoto) { salva(AnnoTesti.dati(riassunto)) }
                        Pillola(titolo: copiato ? "Copied" : "Copy", quieta: true) { copia(AnnoTesti.dati(riassunto)) }
                    }
                    if let avviso { RigaAvviso(avviso) }
                    Text("Nothing is uploaded until you press Share. Save image and Copy stay on this Mac.")
                        .carattere(12).foregroundStyle(Tema.inchiostro3).fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 12) {
                    Text("Card").carattere(13, .semi).foregroundStyle(Tema.inchiostro)
                    SegmentiPiano(voci: [(SchedaAnno.Stile.chiaro, "Light"), (.scuro, "Dark")],
                                  scelta: Binding(get: { stile }, set: { stileScelto = $0 }))
                        .frame(width: 170)
                }
            }
            // fuori dal riassunto: anche in un periodo senza ascolti (o su un altro Mac) la scheda condivisa si toglie
            if let condivisa { riquadroCondivisa(condivisa) }
            if profiloIgnoto {
                VStack(alignment: .leading, spacing: 10) {
                    RigaAvviso("Couldn't check what's on your profile.")
                    Pillola(titolo: "Try again", quieta: true) { Task { await leggiCondivisa() } }
                }
            }
        }
    }

    private func leggiCondivisa() async {
        do {
            condivisa = try await app.servizi.riepilogo.mio()
            profiloIgnoto = false
        } catch {
            profiloIgnoto = true
        }
    }

    // MARK: Condivisa

    /// Dove sta la scheda condivisa e cosa ci si può fare: Update, Copy link (con «Everyone»), Remove.
    private func riquadroCondivisa(_ scheda: Recap) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Shared on your profile").carattere(15, .grassetto, stretto: -0.01).foregroundStyle(Tema.inchiostro)
                Text(AnnoTesti.doveSta(scheda)).carattere(12.5).foregroundStyle(Tema.inchiostro2)
                    .fixedSize(horizontal: false, vertical: true)
                if let esitoAvviso {
                    Text(esitoAvviso).carattere(12.5).foregroundStyle(Tema.inchiostro2).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 8) {
                Pillola(titolo: "Update", quieta: true) { foglio = .aggiorna }
                if let link = scheda.publicURL {
                    Pillola(titolo: linkCopiato ? "Link copied" : "Copy link", quieta: true) { copiaLink(link) }
                }
                Pillola(titolo: togliendo ? "Removing" : "Remove", quieta: true) { Task { await togli() } }
                    .disabled(togliendo)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        // un filo e non un fondo pieno: i pulsanti quieti hanno già il fondo `piano`
        .overlay { RoundedRectangle(cornerRadius: Tema.raggio, style: .continuous).strokeBorder(Tema.filo) }
    }

    private func copiaLink(_ link: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(link, forType: .string)
        withAnimation(Tema.breve) { linkCopiato = true }
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            withAnimation(Tema.breve) { linkCopiato = false }
        }
    }

    private func togli() async {
        togliendo = true
        defer { togliendo = false }
        do {
            try await app.servizi.riepilogo.togli()
            withAnimation(Tema.breve) { condivisa = nil }
            esitoAvviso = nil
            avviso = nil
        } catch {
            avviso = (error as? Avviso)?.testo ?? "Couldn't remove it. Try again."
        }
    }

    // MARK: Scheda

    private func anteprima(_ dati: SchedaAnno.Dati) -> some View {
        SchedaAnno(dati: dati, stile: stile, accento: app.aspetto.accentoHex)
            .frame(width: SchedaAnno.larghezza, height: SchedaAnno.altezza)
            .scaleEffect(scala, anchor: .topLeading)
            .frame(width: SchedaAnno.larghezza * scala, height: SchedaAnno.altezza * scala, alignment: .topLeading)
            .clipShape(.rect(cornerRadius: 24, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Tema.filo) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(AnnoTesti.parlato(dati))
    }

    private var vuoto: some View {
        VStack(spacing: 6) {
            Text("Nothing to show yet").carattere(21, .grassetto, stretto: -0.02).foregroundStyle(Tema.inchiostro)
            Text(AnnoTesti.vuoto(riassunto, ascoltato: !app.cronologia.ultime(1).isEmpty || !app.diario.libro.isEmpty))
                .carattere(13).foregroundStyle(Tema.inchiostro2).multilineTextAlignment(.center)
        }
        .frame(maxWidth: 440)
        .frame(height: 300)
        .background(Tema.piano, in: .rect(cornerRadius: 24, style: .continuous))
    }

    // MARK: Azioni

    private func ricalcola() {
        riassunto = AnnoTesti.riassunto(app, periodo: periodo, cifre: cifre)
        // per le prove: scrive subito l'immagine che si salverebbe, senza finestre e senza toccare gli appunti
        if let percorso = Prova.valore("SCATTO_ANNO_PNG"), let riassunto, !riassunto.isEmpty,
           let png = EsportaScheda.png(AnnoTesti.dati(riassunto), stile: stile, accento: app.aspetto.accentoHex) {
            try? png.write(to: URL(fileURLWithPath: percorso))
        }
    }

    private func salva(_ dati: SchedaAnno.Dati) {
        guard let png = EsportaScheda.png(dati, stile: stile, accento: app.aspetto.accentoHex) else { avviso = "The image couldn't be made. Try again."; return }
        avviso = nil
        #if os(iOS)
        SceltaFoto.comune.condividi(png, nome: "\(Marchio.nome) year in music.png")
        #else
        let pannello = NSSavePanel()
        pannello.allowedContentTypes = [.png]
        pannello.canCreateDirectories = true
        pannello.nameFieldStringValue = "\(Marchio.nome) year in music.png"
        Task {
            guard await pannello.begin() == .OK, let url = pannello.url else { return }
            do { try png.write(to: url, options: .atomic) } catch { avviso = "The image couldn't be saved here." }
        }
        #endif
    }

    private func copia(_ dati: SchedaAnno.Dati) {
        guard let png = EsportaScheda.png(dati, stile: stile, accento: app.aspetto.accentoHex), let immagine = NSImage(data: png) else {
            avviso = "The image couldn't be made. Try again."
            return
        }
        avviso = nil
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([immagine])
        withAnimation(Tema.breve) { copiato = true }
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            withAnimation(Tema.breve) { copiato = false }
        }
    }
}

/// Dal riassunto alle parole della scheda e della pagina.
@MainActor
enum AnnoTesti {
    private static func giorno(_ data: Date, anno: Bool = false) -> String {
        let formato = DateFormatter()
        formato.locale = Locale(identifier: "en_US_POSIX")
        formato.dateFormat = anno ? "d MMM yyyy" : "d MMM"
        return formato.string(from: data)
    }

    /// Il tempo in una cifra e un'unità: «212» «hours listened», «7.5» «hours listened», «42» «minutes listened».
    static func tempo(_ secondi: Int) -> (numero: String, unita: String) {
        let ore = Double(secondi) / 3600
        if ore >= 10 { return (Int(ore.rounded()).formatted(.number.locale(Locale(identifier: "en_US"))), "hours listened") }
        if ore >= 1 {
            let uno = (ore * 10).rounded() / 10
            return (uno == 1 ? "1" : String(format: "%.1f", uno), uno == 1 ? "hour listened" : "hours listened")
        }
        let minuti = max(1, Int((Double(secondi) / 60).rounded()))
        return (String(minuti), minuti == 1 ? "minute listened" : "minutes listened")
    }

    /// Cosa dice la scheda in alto a destra: l'anno, i 30 giorni o «All time»; con la storia più corta, da quando vale.
    static func etichetta(_ r: YearInMusic.Summary) -> String {
        switch r.period {
        case .year:
            if r.isPartial, let da = r.coverageStart { return "Since " + giorno(da) }
            return String(Calendar.current.component(.year, from: r.today))
        case .last30Days:
            if r.isPartial, let da = r.coverageStart { return "Since " + giorno(da) }
            return "Last 30 days"
        case .allTime:
            return "All time"
        }
    }

    static func dati(_ r: YearInMusic.Summary) -> SchedaAnno.Dati {
        let (numero, unita) = tempo(r.totalSeconds)
        return SchedaAnno.Dati(
            periodo: etichetta(r), numero: numero, unita: unita, tipo: r.listener.title, frase: r.listener.line,
            artisti: r.topArtists.map { SchedaAnno.Riga(id: $0.id, titolo: $0.name, sotto: nil) },
            canzoni: r.topSongs.map { SchedaAnno.Riga(id: $0.id, titolo: $0.name, sotto: $0.detail) },
            generi: r.topGenres.prefix(3).map(\.name),
            serie: r.longestStreak >= 2 ? "\(r.longestStreak) days" : nil,
            giorno: r.busiestDay.map { giorno($0.day) })
    }

    /// Una riga sotto i comandi: da quando vale il riassunto. Non va sulla scheda, e non sta sotto un numero.
    static func copertura(_ r: YearInMusic.Summary) -> String {
        switch r.period {
        case .allTime:
            return "Everything \(Marchio.nome) has counted on this Mac."
        case .year, .last30Days:
            if r.isPartial, let da = r.coverageStart {
                return "Counted from \(giorno(da)): that's as far back as \(Marchio.nome) remembers on this Mac."
            }
            return r.period == .year ? "Everything you played this year." : "Everything you played in the last 30 days."
        }
    }

    /// Dove sta la scheda condivisa, in una riga: chi la vede e da quando.
    static func doveSta(_ scheda: Recap) -> String {
        let titolo = RiepilogoCondiviso.titoloSezione(scheda).replacingOccurrences(of: " in music", with: "")
        let quale = scheda.period == .year ? titolo : titolo.lowercased()
        let chi = scheda.visibility == .everyone ? "Everyone can see your \(quale) card, and anyone with the link." : "Friends can see your \(quale) card."
        guard let quando = scheda.updatedAt?.date else { return chi }
        return chi + " The numbers stay as they were on \(giorno(quando)) until you update them."
    }

    /// Cosa dire quando non c'è niente da mostrare.
    static func vuoto(_ r: YearInMusic.Summary?, ascoltato: Bool) -> String {
        ascoltato ? "No plays in this period yet." : "Play a few songs and your year in music builds up here."
    }

    /// La scheda a voce, per chi non la vede.
    static func parlato(_ d: SchedaAnno.Dati) -> String {
        var parti = ["Year in music, \(d.periodo)", "\(d.numero) \(d.unita)", d.tipo + ". " + d.frase]
        if !d.artisti.isEmpty { parti.append("Top artists: " + d.artisti.map(\.titolo).joined(separator: ", ")) }
        if !d.canzoni.isEmpty { parti.append("Top songs: " + d.canzoni.map(\.titolo).joined(separator: ", ")) }
        if !d.generi.isEmpty { parti.append("Top genres: " + d.generi.joined(separator: ", ")) }
        if let serie = d.serie { parti.append("Longest streak: " + serie) }
        if let giorno = d.giorno { parti.append("Busiest day: " + giorno) }
        return parti.joined(separator: ". ")
    }
}
