import Foundation
import PlayerCore
import PlayerModels

/// Un libro dei giorni inventato per il mondo di prova, così «Year in music» si vede pieno nelle catture: qualche
/// centinaio di giorni fino a oggi, le canzoni in cima molto più ascoltate delle altre, più musica la sera, qualche
/// notte e qualche giorno vuoto. Sempre uguale a ogni avvio. `PROVA_GIORNI=<n>` cambia da quanti giorni comincia
/// (per vedere un periodo che la storia non copre tutto).
@MainActor
enum DiarioDiProva {
    static func libro(brani: [Track], adesso: Date = Date(), calendario: Calendar = .current) -> ListeningLedger {
        var libro = ListeningLedger()
        guard !brani.isEmpty else { return libro }
        let giorni = Prova.valore("PROVA_GIORNI").flatMap(Int.init) ?? 345
        var seme: UInt64 = 0x9E37_79B9_7F4A_7C15
        func casuale() -> Double {
            seme = seme &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(seme >> 11) / Double(1 << 53)
        }
        let oggi = calendario.startOfDay(for: adesso)
        for indietro in stride(from: giorni, through: 0, by: -1) {
            guard let giorno = calendario.date(byAdding: .day, value: -indietro, to: oggi) else { continue }
            let settimana = calendario.component(.weekday, from: giorno)
            // più musica nel fine settimana, qualche giorno vuoto, un picco ogni tanto
            var quante = Int(casuale() * (settimana == 1 || settimana == 7 ? 34 : 22))
            if casuale() < 0.07 { quante = 0 }
            if indietro % 53 == 11 { quante += 38 }
            // una settimana di fila in autunno: ogni giorno almeno qualche ora
            if (9...46).contains(indietro) && indietro % 9 != 4 { quante = max(quante, 14) }
            for _ in 0..<quante {
                // le prime canzoni dell'elenco molto più delle altre
                let posto = min(brani.count - 1, Int(pow(casuale(), 2.3) * Double(brani.count)))
                let r = casuale()
                let ora = r < 0.17 ? Int(casuale() * 4) : (r < 0.30 ? 6 + Int(casuale() * 4) : 12 + Int(casuale() * 11))
                let quando = calendario.date(bySettingHour: ora, minute: Int(casuale() * 59), second: Int(casuale() * 59), of: giorno) ?? giorno
                if quando > adesso { continue }
                libro.record(brani[posto], at: quando, calendar: calendario)
            }
        }
        return libro
    }
}
