import SwiftUI

/// La finestra dei badge, sul modello di quella di Discord: a sinistra i badge che ci sono (e, sul mio profilo, quelli
/// ancora da sbloccare), a destra il badge scelto in grande col suo dettaglio. I badge a livelli (minuti, giorni di
/// fila, curatore, host) mostrano sul mio profilo quanto manca al livello dopo e la fila dei livelli.
struct FoglioBadge: View {
    private let handle: String?
    private let profiloDato: Profilo?
    private let sceltoDato: Badge?
    private let personalizza: (() -> Void)?

    /// Aperta da un badge della pagina del profilo.
    init(profilo: Profilo, scelto: Badge?, personalizza: (() -> Void)?) {
        handle = nil
        profiloDato = profilo
        sceltoDato = scelto
        self.personalizza = personalizza
    }

    /// Da sola, con il profilo da leggere (nil = il mio): per gli scatti fuori schermo. Sul mio c'è anche il pulsante
    /// per scegliere i badge in vista, che qui non fa niente.
    init(handle: String?) {
        self.handle = handle
        profiloDato = nil
        sceltoDato = nil
        personalizza = handle == nil ? {} : nil
    }

    @Environment(AppModel.self) private var app
    @Environment(Aspetto.self) private var aspetto
    @Environment(\.dismiss) private var chiudi
    @Environment(\.effettiSpenti) private var spenti
    @State private var profilo: Profilo?
    @State private var scelta: String?
    @State private var anima = false

    var body: some View {
        Group {
            if let profilo {
                #if os(iOS)
                // su iPhone il badge scelto in alto e la griglia sotto, in una pagina che scorre
                ScrollView {
                    VStack(spacing: 18) {
                        dettaglio(profilo)
                            .frame(maxWidth: .infinity)
                        Rectangle().fill(Tema.filo).frame(height: 1)
                        colonnaBadge(profilo)
                    }
                    .padding(.vertical, 18)
                }
                #else
                HStack(spacing: 0) {
                    colonnaBadge(profilo)
                        .frame(width: 320)
                    Rectangle().fill(Tema.filo).frame(width: 1)
                    dettaglio(profilo)
                        .frame(maxWidth: .infinity)
                }
                #endif
            } else {
                Color.clear
            }
        }
        .misuraMac(880, 620)
        .background(Tema.fondo)
        .task { await carica() }
    }

    // MARK: Sinistra

    private func colonnaBadge(_ profilo: Profilo) -> some View {
        let mio = profilo.amicizia == .io
        let colonne = Array(repeating: GridItem(.fixed(60), spacing: 9), count: 4)
        return VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(mio ? "Your badges" : "\(profilo.nome)'s badges").carattere(22, .extra, stretto: -0.02)
                            .foregroundStyle(Tema.inchiostro)
                        if mio {
                            Text("Browse your badges and discover new ones you can unlock.").carattere(13)
                                .foregroundStyle(Tema.inchiostro2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    LazyVGrid(columns: colonne, alignment: .leading, spacing: 9) {
                        ForEach(Self.posseduti(profilo), id: \.chiave) { badge in tessera(badge, preso: true) }
                    }
                    if mio, !Self.daSbloccare(profilo).isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Available to unlock").carattere(14, .grassetto).foregroundStyle(Tema.inchiostro)
                            LazyVGrid(columns: colonne, alignment: .leading, spacing: 9) {
                                ForEach(Self.daSbloccare(profilo), id: \.chiave) { badge in tessera(badge, preso: false) }
                            }
                        }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 26)
                .padding(.bottom, 20)
            }
            .scrollIndicators(.never)
            if let personalizza {
                Rectangle().fill(Tema.filo).frame(height: 1)
                Button(action: personalizza) {
                    Text("Customize your badges").carattere(13.5, .grassetto)
                        .foregroundStyle(Tema.inchiostro)
                        .frame(maxWidth: .infinity)
                        .frame(height: 42)
                        .background(Tema.piano, in: .rect(cornerRadius: 12, style: .continuous))
                        .contentShape(.rect)
                }
                .buttonStyle(Premuto())
                .padding(16)
            }
        }
        .background(Tema.piano.opacity(0.45))
    }

    /// Una tessera della griglia. Quella scelta ha il bordo dell'accento; quelle da sbloccare sono spente.
    /// Angoli concentrici: tessera con raggio 14, bordo largo 2 dentro.
    private func tessera(_ badge: Badge, preso: Bool) -> some View {
        let scelta = badge.chiave == self.scelta
        return Button { seleziona(badge) } label: {
            DisegnoBadge(id: badge.id, livello: badge.livello, lato: 34, fermo: true)
                .saturation(preso ? 1 : 0)
                .opacity(preso ? 1 : 0.45)
                .frame(width: 60, height: 60)
                .background(scelta ? aspetto.accento.opacity(0.12) : Tema.fondo, in: .rect(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(scelta ? aspetto.accento : Tema.filo, lineWidth: scelta ? 2 : 1)
                }
                .contentShape(.rect(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(Premuto())
        .accessibilityLabel(preso ? badge.descrizione : "\(badge.aspetto.nome), locked")
        .accessibilityAddTraits(scelta ? .isSelected : [])
        .help(badge.aspetto.nome)
    }

    // MARK: Destra

    @ViewBuilder private func dettaglio(_ profilo: Profilo) -> some View {
        let tutti = Self.posseduti(profilo) + (profilo.amicizia == .io ? Self.daSbloccare(profilo) : [])
        if let badge = tutti.first(where: { $0.chiave == scelta }) ?? tutti.first {
            let preso = Self.posseduti(profilo).contains { $0.chiave == badge.chiave }
            ZStack(alignment: .topTrailing) {
                ScrollView {
                    VStack(spacing: 0) {
                        DisegnoBadge(id: badge.id, livello: badge.livello, lato: 116, attivo: anima, fermo: spenti || !preso)
                            .saturation(preso ? 1 : 0)
                            .opacity(preso ? 1 : 0.45)
                            .frame(height: 170)
                            .padding(.top, 34)
                        Text(Self.categoria(badge.id)).carattere(14, .semi).foregroundStyle(Tema.inchiostro2)
                            .padding(.top, 10)
                        Text(badge.aspetto.nome.uppercased()).carattere(34, .extra, stretto: -0.01)
                            .foregroundStyle(Tema.inchiostro)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .minimumScaleFactor(0.6)
                            .padding(.top, 2)
                            .padding(.horizontal, 30)
                        rigaDati(badge, preso: preso, profilo: profilo)
                            .padding(.top, 8)
                        tesseraDettaglio(badge, preso: preso, profilo: profilo)
                            .padding(.top, 24)
                            .padding(.horizontal, 30)
                            .padding(.bottom, 30)
                    }
                    .frame(maxWidth: .infinity)
                }
                .scrollIndicators(.never)
                PulsanteIcona(nome: "xmark", etichetta: "Close", misura: 13, lato: 30) { chiudi() }
                    .padding(14)
            }
            .task(id: badge.chiave) {
                // il badge scelto fa il suo movimento una volta, poi sta fermo
                anima = true
                try? await Task.sleep(for: .seconds(1.6))
                anima = false
            }
        }
    }

    /// La riga dei dati sotto il nome: quanto ho fatto (sul mio profilo) e quando è arrivato.
    private func rigaDati(_ badge: Badge, preso: Bool, profilo: Profilo) -> some View {
        var pezzi: [String] = []
        if profilo.amicizia == .io, let famiglia = FamigliaBadge.di(badge.id), let progressi = profilo.progressi,
           let valore = famiglia.valore(progressi) {
            pezzi.append(famiglia.fatto(valore))
        }
        if !preso {
            pezzi.append("Locked")
        } else if badge.stagione != nil, let dettaglio = badge.dettaglio {
            pezzi.append(dettaglio)
        } else if let quando = badge.ottenuto {
            pezzi.append("Unlocked " + quando.formatted(.dateTime.month(.abbreviated).day().year().locale(Locale(identifier: "en_US"))))
        }
        return Text(pezzi.joined(separator: "  ·  ")).carattere(13).foregroundStyle(Tema.inchiostro2).monospacedDigit()
    }

    /// La tessera sotto: per i badge a livelli l'avanzamento (sul mio profilo), come si sale e la fila dei livelli;
    /// per gli altri cosa vuol dire e come si ottiene.
    @ViewBuilder private func tesseraDettaglio(_ badge: Badge, preso: Bool, profilo: Profilo) -> some View {
        let mio = profilo.amicizia == .io
        VStack(alignment: .leading, spacing: 18) {
            if let famiglia = FamigliaBadge.di(badge.id) {
                if mio, let progressi = profilo.progressi, let valore = famiglia.valore(progressi) {
                    avanzamento(famiglia, valore: valore, profilo: profilo)
                    Rectangle().fill(Tema.filo).frame(height: 1)
                }
                Text(famiglia.comeSalire).carattere(14, .semi).foregroundStyle(Tema.inchiostro)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .top, spacing: 8) {
                    ForEach(famiglia.livelli, id: \.id) { livello in
                        let suo = Self.possiede(profilo, livello.id)
                        VStack(spacing: 6) {
                            DisegnoBadge(id: livello.id, lato: 36, fermo: true)
                                .saturation(suo ? 1 : 0)
                                .opacity(suo ? 1 : 0.45)
                                .frame(height: 42)
                            Text(Badge(id: livello.id).aspetto.nome).carattere(12.5, .grassetto).foregroundStyle(Tema.inchiostro)
                                .multilineTextAlignment(.center)
                            Text(rigaLivello(famiglia, livello, suo: suo, profilo: profilo)).carattere(12).foregroundStyle(Tema.inchiostro2)
                                .multilineTextAlignment(.center)
                                .monospacedDigit()
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            } else if preso {
                // preso: cosa vuol dire, in una riga
                Text(badge.aspetto.spiegazione).carattere(15, .grassetto).foregroundStyle(Tema.inchiostro)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                // da sbloccare: come si fa
                Text("How to unlock").carattere(15, .grassetto).foregroundStyle(Tema.inchiostro)
                Text(Self.comeOttenerlo(badge.id)).carattere(13.5).foregroundStyle(Tema.inchiostro2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tema.piano, in: .rect(cornerRadius: 20, style: .continuous))
    }

    /// Sotto ogni livello: preso, quanto manca (il prossimo, sul mio profilo) o la soglia. Quando il nome del livello è
    /// già la soglia («1,000 minutes») non la si ripete.
    private func rigaLivello(_ famiglia: FamigliaBadge, _ livello: FamigliaBadge.Livello, suo: Bool, profilo: Profilo) -> String {
        if suo { return "Unlocked" }
        let prossimo = famiglia.livelli.first { !Self.possiede(profilo, $0.id) }
        if profilo.amicizia == .io, prossimo?.id == livello.id, let progressi = profilo.progressi, let valore = famiglia.valore(progressi),
           livello.soglia > valore {
            return famiglia.manca(livello.soglia - valore)
        }
        return famiglia.nomeHaSoglia ? "Locked" : famiglia.soglia(livello.soglia)
    }

    /// «Your progress»: il livello che ho, quanto manca, la barra e il livello dopo. La barra si ferma ai suoi bordi
    /// anche quando il numero è sceso dopo il badge (una serie interrotta, una playlist che perde follower).
    private func avanzamento(_ famiglia: FamigliaBadge, valore: Int, profilo: Profilo) -> some View {
        let attuale = famiglia.livelli.last { Self.possiede(profilo, $0.id) }
        let prossimo = famiglia.livelli.first { !Self.possiede(profilo, $0.id) }
        let base = attuale?.soglia ?? 0
        let parte: Double = prossimo.map { p in min(1, max(0, Double(valore - base) / Double(max(1, p.soglia - base)))) } ?? 1
        let testo: String = {
            guard let prossimo else { return "Top level reached" }
            let manca = prossimo.soglia - valore
            return manca > 0 ? famiglia.manca(manca) : "Unlocks with your next listen"
        }()
        return VStack(alignment: .leading, spacing: 14) {
            Text("Your progress").carattere(15, .grassetto).foregroundStyle(Tema.inchiostro)
            HStack(spacing: 14) {
                DisegnoBadge(id: (attuale ?? famiglia.livelli[0]).id, lato: 30, fermo: true)
                    .saturation(attuale == nil ? 0 : 1)
                    .opacity(attuale == nil ? 0.45 : 1)
                    .frame(width: 36, height: 36)
                VStack(alignment: .leading, spacing: 8) {
                    Text(testo).carattere(14, .grassetto).foregroundStyle(Tema.inchiostro).monospacedDigit()
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Tema.inchiostro.opacity(0.1))
                            Capsule().fill(aspetto.accento).frame(width: max(8, geo.size.width * parte))
                        }
                    }
                    .frame(height: 7)
                }
                if let prossimo {
                    DisegnoBadge(id: prossimo.id, lato: 30, fermo: true)
                        .frame(width: 36, height: 36)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Dati

    private func carica() async {
        if let profiloDato {
            profilo = profiloDato
        } else {
            profilo = try? await app.servizi.sociale.profilo(handle: handle)
        }
        guard let profilo else { return }
        if let voluto = Prova.valore("PROVA_BADGE_SCELTO") {
            let tutti = Self.posseduti(profilo) + Self.daSbloccare(profilo)
            scelta = tutti.first { $0.id == voluto }?.chiave
        }
        if scelta == nil { scelta = (sceltoDato ?? Self.posseduti(profilo).first)?.chiave }
    }

    private func seleziona(_ badge: Badge) {
        withAnimation(Tema.breve) { scelta = badge.chiave }
    }

    /// Tutti i badge della persona; se il server non manda l'elenco intero, quelli in vista.
    static func posseduti(_ profilo: Profilo) -> [Badge] {
        profilo.badgeOttenuti.isEmpty ? profilo.badge : profilo.badgeOttenuti
    }

    /// Vero se la persona ha il badge; nelle famiglie a livelli anche se ne ha uno più alto (chi ha 10k minuti ha
    /// passato anche i 1k, pure se l'elenco non lo dice).
    static func possiede(_ profilo: Profilo, _ id: String) -> Bool {
        let presi = posseduti(profilo)
        if presi.contains(where: { $0.id == id }) { return true }
        guard let famiglia = FamigliaBadge.di(id), let posto = famiglia.livelli.firstIndex(where: { $0.id == id }) else { return false }
        return famiglia.livelli.dropFirst(posto + 1).contains { livello in presi.contains { $0.id == livello.id } }
    }

    /// I badge che si possono ancora guadagnare, nell'ordine del catalogo. Quelli dati a mano (fondatore, amici del
    /// fondatore, chi contribuisce) e i primi cento non si sbloccano.
    static func daSbloccare(_ profilo: Profilo) -> [Badge] {
        let sbloccabili = ["supporter", "member", "season_champion", "season_podium", "season_top10", "minutes_1k", "minutes_10k",
                           "minutes_100k", "streak_7", "streak_30", "streak_100", "curator", "curator_100", "curator_1k", "host", "mover"]
        return sbloccabili.filter { !possiede(profilo, $0) }.map { Badge(id: $0, livello: $0 == "member" ? 1 : nil) }
    }

    static func categoria(_ id: String) -> String {
        switch id {
        case "founder", "founder_friend", "early_supporter": "Early days"
        case "supporter", "member", "contributor": "Support"
        case "season_champion", "season_podium", "season_top10": "Seasons"
        case "minutes_1k", "minutes_10k", "minutes_100k": "Listening time"
        case "streak_7", "streak_30", "streak_100": "Streaks"
        case "curator", "curator_100", "curator_1k": "Playlists"
        default: "Community"
        }
    }

    static func comeOttenerlo(_ id: String) -> String {
        switch id {
        case "founder": "Given to the person who started the app."
        case "founder_friend": "Given by the founder to a few friends. It unlocks every profile perk and public rooms."
        case "early_supporter": "For the first 100 people who joined."
        case "supporter": "Buy the project a coffee to support it. It opens public rooms."
        case "member": "Support the project every month: public rooms and profile themes. Higher tiers give more."
        case "contributor": "Help build the app: code, design or translations."
        case "season_champion": "Finish a month first on the leaderboard."
        case "season_podium": "Finish a month in the top three of the leaderboard."
        case "season_top10": "Finish a month in the top ten of the leaderboard."
        case "mover": "Bring your library from another app."
        default: ""
        }
    }
}

/// Una famiglia di badge a livelli: i livelli in ordine con la soglia, il numero che li fa salire e le parole per dirlo.
struct FamigliaBadge: Sendable {
    struct Livello: Sendable { let id: String; let soglia: Int }

    let livelli: [Livello]
    /// Vero quando i nomi dei livelli sono già le soglie («7 days in a row»).
    var nomeHaSoglia = false
    let comeSalire: String
    /// Il numero che conta, se il server lo manda.
    let valore: @Sendable (Profilo.Progressi) -> Int?
    /// «14,820 minutes listened»
    let fatto: @Sendable (Int) -> String
    /// «5,180 more minutes»
    let manca: @Sendable (Int) -> String
    /// La soglia sotto un livello non ancora preso: «100,000 minutes»
    let soglia: @Sendable (Int) -> String

    private static func numero(_ n: Int) -> String { n.formatted(.number.locale(Locale(identifier: "en_US"))) }

    static func di(_ id: String) -> FamigliaBadge? {
        if id.hasPrefix("minutes_") { return minuti }
        if id.hasPrefix("streak_") { return serie }
        if id.hasPrefix("curator") { return curatore }
        if id == "host" { return host }
        return nil
    }

    static let minuti = FamigliaBadge(
        livelli: [Livello(id: "minutes_1k", soglia: 1_000), Livello(id: "minutes_10k", soglia: 10_000), Livello(id: "minutes_100k", soglia: 100_000)],
        nomeHaSoglia: true,
        comeSalire: "Every minute you listen counts toward the next level.",
        valore: { $0.minuti },
        fatto: { "\(numero($0)) \($0 == 1 ? "minute" : "minutes") listened" },
        manca: { "\(numero($0)) more \($0 == 1 ? "minute" : "minutes")" },
        soglia: { "\(numero($0)) minutes" })

    static let serie = FamigliaBadge(
        livelli: [Livello(id: "streak_7", soglia: 7), Livello(id: "streak_30", soglia: 30), Livello(id: "streak_100", soglia: 100)],
        nomeHaSoglia: true,
        comeSalire: "Listen at least 10 minutes a day to keep your streak going. Missing a day starts it over.",
        valore: { $0.serie },
        fatto: { "\(numero($0)) \($0 == 1 ? "day" : "days") in a row" },
        manca: { "\(numero($0)) more \($0 == 1 ? "day" : "days")" },
        soglia: { "\(numero($0)) days" })

    static let curatore = FamigliaBadge(
        livelli: [Livello(id: "curator", soglia: 10), Livello(id: "curator_100", soglia: 100), Livello(id: "curator_1k", soglia: 1_000)],
        comeSalire: "Make a public playlist people want to follow. Your most followed one counts.",
        valore: { $0.follower },
        fatto: { "\(numero($0)) \($0 == 1 ? "follower" : "followers") on your top playlist" },
        manca: { "\(numero($0)) more \($0 == 1 ? "follower" : "followers")" },
        soglia: { "\(numero($0)) followers" })

    static let host = FamigliaBadge(
        livelli: [Livello(id: "host", soglia: 10)],
        comeSalire: "Host jams where at least 3 people join.",
        valore: { $0.stanze },
        fatto: { "\(numero($0)) \($0 == 1 ? "jam" : "jams") hosted" },
        manca: { "\(numero($0)) more \($0 == 1 ? "jam" : "jams")" },
        soglia: { "\(numero($0)) jams" })
}
