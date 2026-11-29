import SwiftUI

/// Lo stato dell'importazione, sempre a portata di mano: in basso a sinistra, sopra la barra del lettore. Mentre i brani
/// si portano mostra la percentuale e cosa si sta cercando; un clic riapre il foglio. A lavoro finito dice com'è andata
/// (con «View» per il resoconto e una croce per toglierla); se si ferma per un errore lo dice.
struct BarraImporto: View {
    let importo: ImportoInCorso

    @Environment(AppModel.self) private var app
    @Environment(Aspetto.self) private var aspetto
    @Environment(\.colorScheme) private var schema
    @Environment(\.effettiSpenti) private var spenti

    /// Angoli concentrici: la lastra ha raggio 16 e il contenuto sta a 12 dal bordo.
    private let raggio: CGFloat = 16

    var body: some View {
        Button { app.foglio = .importa } label: { contenuto }
            .buttonStyle(.plain)
            .frame(width: 320)
            .background(Tema.piano, in: .rect(cornerRadius: raggio, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: raggio, style: .continuous).strokeBorder(Tema.filo, lineWidth: 1))
            .accessibilityElement(children: .combine)
            .accessibilityLabel(testoAccessibile)
            .accessibilityHint("Opens the import details")
    }

    @ViewBuilder private var contenuto: some View {
        switch importo.fase {
        case .corsa: corsa
        case .finito: finito
        case .fallito(let motivo): fallito(motivo)
        }
    }

    private var corsa: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Importing").carattere(13, .semi).foregroundStyle(Tema.inchiostro)
                Spacer(minLength: 8)
                Text("\(Int((importo.quota * 100).rounded()))%").carattere(12.5, .semi).monospacedDigit().foregroundStyle(Tema.inchiostro2)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Tema.filo)
                    Capsule().fill(aspetto.accentoTesto(schema)).frame(width: max(4, geo.size.width * importo.quota))
                }
            }
            .frame(height: 4)
            Text(importo.voce.isEmpty ? "Starting" : importo.voce).carattere(12).foregroundStyle(Tema.inchiostro2).lineLimit(1)
        }
        .padding(12)
    }

    private var finito: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Import finished").carattere(13, .semi).foregroundStyle(Tema.inchiostro)
                Text(riepilogo).carattere(12).foregroundStyle(Tema.inchiostro2).lineLimit(1)
            }
            Spacer(minLength: 8)
            Text("View").carattere(12.5, .semi).foregroundStyle(aspetto.accentoTesto(schema))
            Button { withAnimation(Tema.breve) { app.importo = nil } } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(Tema.inchiostro2)
                    .frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
        }
        .padding(12)
    }

    private func fallito(_ motivo: String) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Import stopped").carattere(13, .semi).foregroundStyle(Tema.inchiostro)
                Text(motivo).carattere(12).foregroundStyle(Tema.inchiostro2).lineLimit(2)
            }
            Spacer(minLength: 8)
            Button { withAnimation(Tema.breve) { app.importo = nil } } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(Tema.inchiostro2)
                    .frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
        }
        .padding(12)
    }

    private var riepilogo: String {
        guard let esito = importo.esito else { return "" }
        let liste = esito.liste.count == 1 ? "1 list" : "\(esito.liste.count) lists"
        let incerti = esito.incerti.count
        return incerti > 0 ? "\(liste), \(incerti) to review" : liste
    }

    private var testoAccessibile: String {
        switch importo.fase {
        case .corsa: "Importing, \(Int((importo.quota * 100).rounded())) percent"
        case .finito: "Import finished, \(riepilogo)"
        case .fallito(let motivo): "Import stopped, \(motivo)"
        }
    }
}
