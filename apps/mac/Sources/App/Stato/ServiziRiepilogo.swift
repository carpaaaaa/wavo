import Foundation
import PlayerCloud
import PlayerCore

// «Year in music» condiviso sul profilo (carpa, 30 novembre: strada A con la Copertina). La scheda si calcola qui sul
// Mac; quando si preme Share al server vanno solo le parti accese nel foglio. Dietro ci sono i dati di prova o il
// server vero, come per gli altri servizi.

@MainActor protocol ServizioRiepilogo {
    /// La mia scheda condivisa, o nil se non c'è. Lancia se non si è potuto chiedere (senza rete).
    func mio() async throws -> Recap?
    /// Condivide (o aggiorna) la scheda. `avvisaAmici`: gli amici ricevono un avviso, al massimo uno ogni 7 giorni.
    func condividi(_ scheda: Recap, visibilita: RecapVisibility, avvisaAmici: Bool) async throws -> SharedRecap
    /// Toglie la scheda dal profilo, la pagina pubblica e gli avvisi mandati.
    func togli() async throws
    /// L'immagine della scheda per l'anteprima del link (solo con «Everyone»).
    func caricaImmagine(png: Data) async throws
    /// La scheda di qualcun altro, se la posso vedere.
    func di(handle: String) async -> Recap?
}

/// Quali parti della scheda partono: quelle spente non vanno al server.
struct PartiScheda: Hashable {
    var ore = true
    var tipo = true
    var classifiche = true
    var generi = true
    var serieEGiorno = false
}

// MARK: - Prova

/// Il mondo di prova: la mia scheda sta in memoria; alcune persone di prova ne hanno una.
@MainActor final class ProvaRiepilogo: ServizioRiepilogo {
    private(set) static var mia: Recap?

    init() {
        // per gli scatti: `PROVA_RIEPILOGO=friends|everyone` parte con la mia scheda già condivisa
        if Self.mia == nil, let voluto = Prova.valore("PROVA_RIEPILOGO").flatMap(RecapVisibility.init(rawValue:)) {
            var scheda = Self.esempio
            scheda.visibility = voluto
            scheda.updatedAt = ServerTime(milliseconds: Int64(Date().timeIntervalSince1970 * 1000))
            scheda.publicURL = voluto == .everyone ? "https://wavo.charstudio.app/v1/recap/carpa" : nil
            Self.mia = scheda
        }
    }

    func mio() async throws -> Recap? { Self.mia }

    func condividi(_ scheda: Recap, visibilita: RecapVisibility, avvisaAmici: Bool) async throws -> SharedRecap {
        var salvata = scheda
        salvata.visibility = visibilita
        salvata.updatedAt = ServerTime(milliseconds: Int64(Date().timeIntervalSince1970 * 1000))
        salvata.publicURL = visibilita == .everyone ? "https://wavo.charstudio.app/v1/recap/carpa" : nil
        let avvisati = avvisaAmici && Self.mia == nil
        Self.mia = salvata
        return SharedRecap(recap: salvata, toldFriends: avvisati)
    }

    func togli() async throws { Self.mia = nil }

    func caricaImmagine(png: Data) async throws {}

    func di(handle: String) async -> Recap? {
        // una persona su tre non condivide: la sezione non compare
        var impronta: UInt32 = 2_166_136_261
        for byte in HandleRules.normalize(handle).utf8 { impronta = (impronta ^ UInt32(byte)) &* 16_777_619 }
        if Prova.valore("PROVA_RIEPILOGO_ALTRI") == "none" || impronta % 3 == 2 { return nil }
        var scheda = Self.esempio
        scheda.visibility = .friends
        if impronta % 3 == 1 { scheda.listener = "explorer"; scheda.topArtists = ["Little Simz", "Bonobo", "Caribou", "Tame Impala", "Four Tet"] }
        return scheda
    }

    /// Una scheda d'esempio.
    static var esempio: Recap {
        Recap(period: .year, year: Calendar.current.component(.year, from: Date()), totalSeconds: 212 * 3600, listener: "night-owl",
              topArtists: ["Tame Impala", "Bonobo", "Little Simz", "Fontaines D.C.", "Caribou"],
              topSongs: [RecapSong(title: "Dracula", artist: "Tame Impala"), RecapSong(title: "Kerala", artist: "Bonobo"),
                         RecapSong(title: "Gorilla", artist: "Little Simz"), RecapSong(title: "Starburster", artist: "Fontaines D.C."),
                         RecapSong(title: "Odessa", artist: "Caribou")],
              topGenres: ["Electro", "Rock", "Rap/Hip Hop"], longestStreak: 41, busiestDay: "2026-09-27")
    }
}

// MARK: - Server

@MainActor final class ServerRiepilogo: ServizioRiepilogo {
    private unowned let server: Server
    private var client: APIClient { server.client }

    init(server: Server) { self.server = server }

    func mio() async throws -> Recap? {
        let client = self.client
        return try await alServer { try await client.myRecap() }
    }

    func condividi(_ scheda: Recap, visibilita: RecapVisibility, avvisaAmici: Bool) async throws -> SharedRecap {
        let client = self.client
        return try await alServer { try await client.shareRecap(scheda, visibility: visibilita, tellFriends: avvisaAmici) }
    }

    func togli() async throws {
        let client = self.client
        try await alServer { try await client.removeRecap() }
    }

    func caricaImmagine(png: Data) async throws {
        let client = self.client
        _ = try await alServer { try await client.uploadRecapImage(png: png) }
    }

    func di(handle: String) async -> Recap? {
        let client = self.client
        return try? await client.recap(of: handle)
    }
}

// MARK: - Dalla scheda del Mac a quella che parte, e ritorno

@MainActor
enum RiepilogoCondiviso {
    /// Il tipo di ascoltatore detto di qualcun altro (o di me, sul profilo): niente «tu», niente numeri. Le stesse
    /// parole della pagina pubblica (`server/src/recaps.js`).
    static let tipi: [String: (titolo: String, frase: String)] = [
        "starting": ("Just getting started", "A listening history that is still short."),
        "night-owl": ("Night owl", "A big part of the listening happens between midnight and 6 am."),
        "early-bird": ("Early bird", "Most plays come before noon."),
        "daily-ritual": ("Daily ritual", "Music every day, many days in a row."),
        "loyalist": ("Loyalist", "One artist makes up a big part of everything played."),
        "on-repeat": ("On repeat", "The same songs, again and again."),
        "explorer": ("Explorer", "There is always someone new."),
        "genre-hopper": ("Genre hopper", "No single genre owns the listening."),
        "marathoner": ("Marathoner", "On listening days, long hours of music."),
        "steady": ("Steady listener", "A balanced mix of artists, songs and hours."),
    ]

    /// Il calendario di quello che parte: sempre gregoriano (il server vuole 2026, non 2569 del calendario buddista),
    /// nel fuso di chi ascolta.
    static var gregoriano: Calendar {
        var calendario = Calendar(identifier: .gregorian)
        calendario.timeZone = .current
        return calendario
    }

    /// Un nome come lo accetta il server: senza spazi ai bordi né caratteri di controllo, al massimo `massimo` punti di
    /// codice (il server li conta così, non come lettere sullo schermo); nil se resta vuoto.
    static func pulito(_ testo: String, massimo: Int) -> String? {
        let senza = String(String.UnicodeScalarView(testo.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !senza.isEmpty else { return nil }
        let corto = String(String.UnicodeScalarView(senza.unicodeScalars.prefix(massimo))).trimmingCharacters(in: .whitespacesAndNewlines)
        return corto.isEmpty ? nil : corto
    }

    /// La scheda che parte: solo le parti accese, e il periodo con l'eventuale «da quando».
    static func scheda(da r: YearInMusic.Summary, parti: PartiScheda, calendario: Calendar = RiepilogoCondiviso.gregoriano) -> Recap {
        let periodo: RecapPeriod = switch r.period {
        case .year: .year
        case .last30Days: .last30Days
        case .allTime: .allTime
        }
        var scheda = Recap(period: periodo)
        if periodo == .year { scheda.year = calendario.component(.year, from: r.today) }
        if periodo != .allTime, r.isPartial, r.historyStart != nil, let da = r.coverageStart { scheda.since = ListeningLedger.dayKey(da, calendar: calendario) }
        if parti.ore, r.totalSeconds > 0 { scheda.totalSeconds = r.totalSeconds }
        if parti.tipo, tipi[r.listener.id] != nil { scheda.listener = r.listener.id }
        if parti.classifiche {
            let artisti = r.topArtists.compactMap { pulito($0.name, massimo: 80) }.prefix(5)
            if !artisti.isEmpty { scheda.topArtists = Array(artisti) }
            let canzoni = r.topSongs.compactMap { canzone -> RecapSong? in
                guard let titolo = pulito(canzone.name, massimo: 120) else { return nil }
                return RecapSong(title: titolo, artist: pulito(canzone.detail ?? "", massimo: 80) ?? "")
            }.prefix(5)
            if !canzoni.isEmpty { scheda.topSongs = Array(canzoni) }
        }
        if parti.generi {
            let generi = r.topGenres.compactMap { pulito($0.name, massimo: 40) }.prefix(3)
            if !generi.isEmpty { scheda.topGenres = Array(generi) }
        }
        if parti.serieEGiorno {
            if r.longestStreak >= 2 { scheda.longestStreak = r.longestStreak }
            if let giorno = r.busiestDay { scheda.busiestDay = ListeningLedger.dayKey(giorno.day, calendar: calendario) }
        }
        return scheda
    }

    /// Vero se almeno una parte accesa ha qualcosa da mostrare: altrimenti il server la rifiuterebbe.
    static func haQualcosa(_ scheda: Recap) -> Bool {
        scheda.totalSeconds != nil || scheda.listener != nil || !(scheda.topArtists ?? []).isEmpty || !(scheda.topSongs ?? []).isEmpty
            || !(scheda.topGenres ?? []).isEmpty || scheda.longestStreak != nil || scheda.busiestDay != nil
    }

    private static func giorno(_ chiave: String, anno: Bool = false) -> String {
        let parti = chiave.split(separator: "-").compactMap { Int($0) }
        guard parti.count == 3 else { return chiave }
        let mesi = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        return "\(parti[2]) \(mesi[max(0, min(11, parti[1] - 1))])" + (anno ? " \(parti[0])" : "")
    }

    /// L'etichetta del periodo: «2026», «Since 28 Nov», «Last 30 days», «All time».
    static func etichetta(_ scheda: Recap) -> String {
        switch scheda.period {
        case .allTime: return "All time"
        case .year, .last30Days:
            if let da = scheda.since { return "Since " + giorno(da) }
            return scheda.period == .year ? (scheda.year.map(String.init) ?? "This year") : "Last 30 days"
        }
    }

    /// Il titolo della sezione sul profilo: «2026 in music», «All time in music», «Last 30 days in music».
    static func titoloSezione(_ scheda: Recap) -> String {
        switch scheda.period {
        case .year: return "\(scheda.year.map(String.init) ?? "This year") in music"
        case .last30Days: return "Last 30 days in music"
        case .allTime: return "All time in music"
        }
    }

    /// Dalla scheda condivisa alle parole della scheda disegnata. Le parti che non ci sono non si disegnano.
    static func dati(_ scheda: Recap) -> SchedaAnno.Dati {
        let tempo = scheda.totalSeconds.map { AnnoTesti.tempo($0) }
        let tipo = scheda.listener.flatMap { tipi[$0] }
        return SchedaAnno.Dati(
            periodo: etichetta(scheda), numero: tempo?.numero ?? "", unita: tempo?.unita ?? "", tipo: tipo?.titolo ?? "", frase: tipo?.frase ?? "",
            artisti: (scheda.topArtists ?? []).enumerated().map { SchedaAnno.Riga(id: "a\($0.offset)", titolo: $0.element, sotto: nil) },
            canzoni: (scheda.topSongs ?? []).enumerated().map { SchedaAnno.Riga(id: "s\($0.offset)", titolo: $0.element.title, sotto: $0.element.artist.isEmpty ? nil : $0.element.artist) },
            generi: scheda.topGenres ?? [],
            serie: (scheda.longestStreak ?? 0) >= 2 ? "\(scheda.longestStreak ?? 0) days" : nil,
            giorno: scheda.busiestDay.map { giorno($0) },
            soloQuelloCheCe: true)
    }
}
