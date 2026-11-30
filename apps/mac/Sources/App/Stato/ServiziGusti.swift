import Foundation
import PlayerCloud
import PlayerCore
import PlayerModels

// I gusti condivisi (impostazione «Share my taste», accesa di base per gli account nuovi) e le cifre di ascolto del server per il riassunto
// «Year in music». Dietro ci sono i dati di prova o il server vero, come per gli altri servizi.

@MainActor protocol ServizioGusti {
    /// Le cifre che solo il server sa (tempo totale, serie migliore, ultimi 30 giorni); nulle senza server.
    func cifreAscolto() async -> YearInMusic.ServerFigures?
    /// I gusti condivisi degli amici che li condividono, per identificativo della persona.
    func gustiDegliAmici() async -> [String: TasteSummary]
    /// Pubblica la propria sintesi. Serve la condivisione accesa (si cambia dalla riservatezza del profilo).
    func pubblica(_ sintesi: TasteSummary) async throws
}

// MARK: - Prova

/// I gusti del mondo di prova: ogni amico ha i suoi, in parte uguali ai miei, così la compatibilità varia.
@MainActor final class ProvaGusti: ServizioGusti {
    /// Gli artisti del mondo di prova, i più ascoltati prima: li mette `Dimostrazione` dalla cronologia finta.
    static var artistiComuni: [String] = []
    static var generiComuni: [String] = ["Rock", "Electro", "Rap/Hip Hop"]
    /// Le canzoni che ho ascoltato di più: a qualche amico piacciono anche a lui, e il profilo lo dice.
    static var braniComuni: [Track] = []
    /// Cosa ho «pubblicato» in questa sessione di prova.
    private(set) static var pubblicato: TasteSummary?

    func cifreAscolto() async -> YearInMusic.ServerFigures? {
        // gli ultimi 30 giorni: ogni giorno un po' di musica, qualche giorno vuoto, uno lungo
        let calendario = Calendar(identifier: .gregorian)
        let oggi = Date()
        let giorni = (0..<30).map { i -> YearInMusic.ServerFigures.Day in
            let giorno = calendario.date(byAdding: .day, value: i - 29, to: oggi) ?? oggi
            let ore = [0.6, 1.4, 2.1, 0.0, 1.1, 3.2, 1.8, 0.9, 2.4, 1.3][i % 10] + (i == 21 ? 4.5 : 0)
            return .init(day: ListeningLedger.dayKey(giorno, calendar: calendario), seconds: Int(ore * 3600))
        }
        return YearInMusic.ServerFigures(totalSeconds: 14_820 * 60, bestStreakDays: 41, days: giorni)
    }

    func gustiDegliAmici() async -> [String: TasteSummary] {
        var fuori: [String: TasteSummary] = [:]
        for (posto, persona) in MondoProva.comune.persone.enumerated() {
            // qualcuno non condivide: non compare
            if posto % 4 == 3 { continue }
            fuori[persona.id] = Self.gusti(posto)
        }
        return fuori
    }

    func pubblica(_ sintesi: TasteSummary) async throws { Self.pubblicato = sintesi }

    /// Il profilo di un amico di prova con i suoi gusti (quelli che non condividono restano senza), e per metà di loro una
    /// canzone del profilo che conosco anch'io.
    static func arricchisci(_ profilo: inout Profilo) {
        guard profilo.amicizia == .amico, let posto = MondoProva.comune.persone.firstIndex(where: { $0.handle == profilo.handle }), posto % 4 != 3 else { return }
        profilo.gusti = gusti(posto)
        if posto % 2 == 0, !braniComuni.isEmpty { profilo.inni = [braniComuni[posto % braniComuni.count]] + profilo.inni.prefix(2) }
    }

    /// I gusti inventati dell'amico numero `posto`: alcuni artisti del mondo di prova, in un ordine diverso per ognuno,
    /// e altri suoi.
    static func gusti(_ posto: Int) -> TasteSummary {
        let miei = artistiComuni
        let altri = ["Massive Attack", "Tame Impala", "Bonobo", "Fontaines D.C.", "Little Simz", "Four Tet", "Phoebe Bridgers", "Caribou",
                     "Kendrick Lamar", "Arctic Monkeys", "Aphex Twin", "Burial"]
        var artisti: [TasteSummary.Entry] = []
        // da 0 a 5 artisti in comune, secondo la persona
        let inComune = miei.isEmpty ? 0 : [7, 2, 9, 0, 4, 1, 5, 3][posto % 8]
        for i in 0..<inComune {
            artisti.append(.init(name: miei[(posto * 2 + i * 3) % miei.count], weight: 1 - Double(i) * 0.1))
        }
        for i in 0..<max(6, 11 - inComune) {
            artisti.append(.init(name: altri[(posto + i * 5) % altri.count], weight: 0.9 - Double(i) * 0.1 - (i % 2 == 0 ? 0 : 0.04)))
        }
        let generi = (generiComuni + ["Pop", "Dance", "Soul & Funk"]).enumerated().map { TasteSummary.Entry(name: $1, weight: 1 - Double($0) * 0.22) }
        let giro = posto % generi.count
        return TasteSummary.normalized(artists: artisti, genres: Array(generi[giro...] + generi[..<giro]).prefix(4).map { $0 })
    }
}

// MARK: - Server

@MainActor final class ServerGusti: ServizioGusti {
    private unowned let server: Server
    private var client: APIClient { server.client }

    init(server: Server) { self.server = server }

    func cifreAscolto() async -> YearInMusic.ServerFigures? {
        let client = self.client
        guard let stats = try? await alServer({ try await client.myStats() }) else { return nil }
        return YearInMusic.ServerFigures(totalSeconds: stats.totalSeconds, bestStreakDays: stats.bestStreakDays,
                                         days: stats.days.map { .init(day: $0.day, seconds: $0.seconds) })
    }

    func gustiDegliAmici() async -> [String: TasteSummary] {
        let client = self.client
        guard let elenco = try? await alServer({ try await client.allFriendsTaste() }) else { return [:] }
        return Dictionary(elenco.map { ($0.userID, $0.taste) }) { primo, _ in primo }
    }

    func pubblica(_ sintesi: TasteSummary) async throws {
        let client = self.client
        let me = try await alServer { try await client.publishTaste(sintesi) }
        server.sociale.ricorda(me.user)
    }
}
