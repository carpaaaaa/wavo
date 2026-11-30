import PlayerCloud
import PlayerCore
import SwiftUI

/// «Share your year in music»: la scelta esplicita di cosa mettere sul profilo e chi lo vede. Niente parte finché non
/// si preme Share; a sinistra la scheda come la vedranno gli altri, che cambia mentre si sceglie.
struct FoglioCondividiAnno: View {
    /// La scheda già condivisa, per Update: periodo, parti e chi la vede come allora.
    var prima: Recap?
    var periodoIniziale: YearInMusic.Period = .year
    var cifre: YearInMusic.ServerFigures?
    /// Chiamata con la scheda appena condivisa e se si era chiesto di avvisare gli amici.
    var fatto: (SharedRecap, Bool) -> Void = { _, _ in }
    var chiudi: () -> Void = {}

    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var schema

    @State private var periodo: YearInMusic.Period = .year
    @State private var parti = PartiScheda()
    @State private var visibilita: RecapVisibility = .friends
    @State private var avvisa = true
    /// Finché non si sa se sono in classifica le ore restano spente e Share non si preme: fuori classifica non devono
    /// partire, nemmeno nell'immagine dell'anteprima.
    @State private var inClassifica = false
    @State private var classificaLetta = false
    @State private var riassunto: YearInMusic.Summary?
    @State private var inviando = false
    @State private var errore: String?
    @State private var pronto = false

    private var scheda: Recap? { riassunto.map { RiepilogoCondiviso.scheda(da: $0, parti: partiVere) } }
    /// Fuori dalla classifica le ore non partono: il server le nasconderebbe comunque agli altri.
    private var partiVere: PartiScheda {
        var vere = parti
        if !inClassifica { vere.ore = false }
        return vere
    }
    private var puoCondividere: Bool { classificaLetta && (scheda.map(RiepilogoCondiviso.haQualcosa) ?? false) }

    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            anteprima
            VStack(alignment: .leading, spacing: 18) {
                Text(prima == nil ? "Share your year in music" : "Update your year in music")
                    .carattere(21, .grassetto, stretto: -0.02).foregroundStyle(Tema.inchiostro)
                VStack(alignment: .leading, spacing: 8) {
                    Text("Period").carattere(13, .semi).foregroundStyle(Tema.inchiostro)
                    SegmentiPiano(voci: [(YearInMusic.Period.year, "This year"), (.last30Days, "Last 30 days"), (.allTime, "All time")], scelta: $periodo)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Show").carattere(13, .semi).foregroundStyle(Tema.inchiostro)
                    VStack(spacing: 10) {
                        RigaInterruttore(titolo: "Hours listened", sotto: inClassifica ? nil : "Hidden while you're off the leaderboard",
                                         valore: Binding(get: { partiVere.ore }, set: { parti.ore = $0 }))
                            .disabled(!inClassifica)
                        RigaInterruttore(titolo: "Listener type", valore: $parti.tipo)
                        RigaInterruttore(titolo: "Top artists and songs", valore: $parti.classifiche)
                        RigaInterruttore(titolo: "Top genres", valore: $parti.generi)
                        RigaInterruttore(titolo: "Streak and busiest day", valore: $parti.serieEGiorno)
                    }
                    .padding(14)
                    .background(Tema.piano, in: .rect(cornerRadius: Tema.raggio, style: .continuous))
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Who can see it").carattere(13, .semi).foregroundStyle(Tema.inchiostro)
                    VStack(spacing: 0) {
                        rigaChi(.friends, "Friends", "On your profile, only for friends")
                        Rectangle().fill(Tema.filo).frame(height: 1)
                        rigaChi(.everyone, "Everyone", "Anyone who opens your profile, and a link you can send")
                    }
                    .padding(.horizontal, 14)
                    .background(Tema.piano, in: .rect(cornerRadius: Tema.raggio, style: .continuous))
                }
                RigaInterruttore(titolo: "Tell my friends", sotto: "They get it in their updates", valore: $avvisa)
                    .padding(14)
                    .background(Tema.piano, in: .rect(cornerRadius: Tema.raggio, style: .continuous))
                Text("Only the numbers on the card are saved. Your plays stay on this Mac.")
                    .carattere(12).foregroundStyle(Tema.inchiostro2).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    if let errore { RigaAvviso(errore) }
                    Spacer(minLength: 0)
                    Pillola(titolo: "Cancel", quieta: true) { chiudi() }
                        .keyboardShortcut(.cancelAction)
                    Pillola(titolo: inviando ? "Sharing" : (prima == nil ? "Share" : "Update")) { Task { await condividi() } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!puoCondividere || inviando)
                        .opacity(puoCondividere ? 1 : 0.45)
                }
            }
            .frame(width: 400)
        }
        .padding(24)
        .background(Tema.fondo)
        .onAppear(perform: parti0)
        .onChange(of: periodo) { ricalcola() }
        .task {
            // se non si riesce a leggere, le ore restano spente: meglio una parte in meno che ore che non dovevano uscire
            inClassifica = (try? await app.servizi.sociale.riservatezza())?.inClassifica ?? false
            classificaLetta = true
            // la cronologia di prova (e quella vera, al primo avvio) può arrivare dopo che il foglio si è aperto
            ricalcola()
        }
        .onChange(of: app.diario.libro) { ricalcola() }
        .onChange(of: app.cronologia.ascolti.count) { ricalcola() }
    }

    // MARK: Pezzi

    /// La scheda come la vedranno gli altri: solo le parti accese.
    private var anteprima: some View {
        let scala: CGFloat = 0.22
        return Group {
            if let scheda, RiepilogoCondiviso.haQualcosa(scheda) {
                SchedaAnno(dati: RiepilogoCondiviso.dati(scheda), stile: schema == .dark ? .scuro : .chiaro, accento: app.aspetto.accentoHex)
                    .frame(width: SchedaAnno.larghezza, height: SchedaAnno.altezza)
                    .scaleEffect(scala, anchor: .topLeading)
                    .frame(width: SchedaAnno.larghezza * scala, height: SchedaAnno.altezza * scala, alignment: .topLeading)
                    .clipShape(.rect(cornerRadius: 14, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Tema.filo) }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Preview of the card")
            } else {
                Text(riassunto?.isEmpty == false ? "Turn on at least one part" : "Nothing to share in this period yet")
                    .carattere(12.5, .semi).foregroundStyle(Tema.inchiostro2).multilineTextAlignment(.center)
                    .padding(16)
                    .frame(width: SchedaAnno.larghezza * scala, height: SchedaAnno.altezza * scala)
                    .background(Tema.piano, in: .rect(cornerRadius: 14, style: .continuous))
            }
        }
    }

    private func rigaChi(_ valore: RecapVisibility, _ titolo: String, _ sotto: String) -> some View {
        Button { withAnimation(Tema.breve) { visibilita = valore } } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(titolo).carattere(13, .semi).foregroundStyle(Tema.inchiostro)
                    Text(sotto).carattere(12).foregroundStyle(Tema.inchiostro2).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                PallinoScelta(acceso: visibilita == valore)
            }
            .padding(.vertical, 11)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(titolo)
        .accessibilityHint(sotto)
        .accessibilityAddTraits(visibilita == valore ? [.isButton, .isSelected] : .isButton)
    }

    // MARK: Azioni

    private func parti0() {
        guard !pronto else { return }
        pronto = true
        periodo = periodoIniziale
        if let prima {
            periodo = switch prima.period {
            case .year: .year
            case .last30Days: .last30Days
            case .allTime: .allTime
            }
            visibilita = prima.visibility ?? .friends
            parti = PartiScheda(ore: prima.totalSeconds != nil, tipo: prima.listener != nil,
                                classifiche: prima.topArtists != nil || prima.topSongs != nil, generi: prima.topGenres != nil,
                                serieEGiorno: prima.longestStreak != nil || prima.busiestDay != nil)
            // Update: gli amici sono già stati avvisati la prima volta
            avvisa = false
        }
        if let prova = Prova.valore("PROVA_CONDIVIDI_CHI").flatMap(RecapVisibility.init(rawValue:)) { visibilita = prova }
        ricalcola()
    }

    private func ricalcola() {
        riassunto = AnnoTesti.riassunto(app, periodo: periodo, cifre: cifre)
    }

    private func condividi() async {
        guard let scheda, puoCondividere else { return }
        inviando = true
        errore = nil
        defer { inviando = false }
        do {
            let fatta = try await app.servizi.riepilogo.condividi(scheda, visibilita: visibilita, avvisaAmici: avvisa)
            // con «Everyone» anche l'immagine per l'anteprima del link; se non parte la pagina funziona lo stesso
            if visibilita == .everyone, let png = EsportaScheda.png(RiepilogoCondiviso.dati(fatta.recap), stile: .scuro, accento: app.aspetto.accentoHex) {
                try? await app.servizi.riepilogo.caricaImmagine(png: png)
            }
            fatto(fatta, avvisa)
        } catch {
            errore = (error as? Avviso)?.testo ?? "Couldn't share. Try again."
        }
    }
}

/// Il pallino di una scelta sola fra poche (chi vede la scheda).
struct PallinoScelta: View {
    let acceso: Bool
    @Environment(Aspetto.self) private var aspetto

    var body: some View {
        Circle()
            .strokeBorder(acceso ? aspetto.accento : Tema.inchiostro3, lineWidth: acceso ? 5.5 : 1.4)
            .frame(width: 18, height: 18)
            .animation(Tema.breve, value: acceso)
    }
}

extension AnnoTesti {
    /// Il riassunto di un periodo, dai conti di questo Mac (e dalle cifre del server se ci sono).
    static func riassunto(_ app: AppModel, periodo: YearInMusic.Period, cifre: YearInMusic.ServerFigures?) -> YearInMusic.Summary {
        let account = app.servizi.account.account?.id
        app.cronologia.usa(account: account)
        app.diario.usa(account: account)
        let totali = app.cronologia.conteggi.values.map { YearInMusic.SongTotal(track: $0.brano, plays: $0.volte) }
        return YearInMusic.summarize(period: periodo, ledger: app.diario.libro, legacy: app.cronologia.ascolti, totals: totali,
                                     albumGenres: app.cronologia.generi, server: cifre)
    }
}
