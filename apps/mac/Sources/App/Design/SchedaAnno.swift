#if os(macOS)
import AppKit
#else
import UIKit
#endif
import PlayerCore
import SwiftUI

/// La scheda «Year in music»: un'immagine quadrata in 3:4 (1080 per 1440) da salvare o copiare. Piatta e quieta: un
/// neutro caldo, l'accento scelto nell'app per il numero grande e per il primo posto, Plus Jakarta Sans, niente
/// aloni né sfumature. Angoli concentrici: il pannello ha raggio 44, il primo posto sta in un riquadro a 18 dal bordo
/// con raggio 26.
///
/// I colori sono fissi (non seguono il tema dell'app) perché l'immagine esce uguale a come si vede, anche quando la
/// disegna `ImageRenderer`; l'accento arriva da chi la disegna (`accento`), perché `ImageRenderer` non vede l'ambiente.
/// Dentro non c'è nessuna immagine presa dalla rete: solo testo.
struct SchedaAnno: View {
    /// Quello che la scheda mostra, già in parole.
    struct Dati: Equatable {
        /// L'etichetta del periodo: «2026», «Since 3 Nov», «Last 30 days», «All time».
        var periodo: String
        var numero: String
        var unita: String
        var tipo: String
        var frase: String
        var artisti: [Riga]
        var canzoni: [Riga]
        var generi: [String]
        var serie: String?
        var giorno: String?
        /// Per una scheda condivisa: le parti spente non ci sono, e non si disegnano nemmeno vuote («None yet»).
        var soloQuelloCheCe = false
    }

    struct Riga: Equatable, Identifiable {
        var id: String
        var titolo: String
        var sotto: String?
    }

    enum Stile: String, CaseIterable, Hashable { case chiaro, scuro }

    /// Le dimensioni vere dell'immagine.
    static let larghezza: CGFloat = 1080
    static let altezza: CGFloat = 1440

    let dati: Dati
    var stile: Stile = .chiaro
    /// L'accento scelto nell'app (`Aspetto.accentoHex`): sulla scheda chiara un accento tenue si scurisce per leggersi.
    let accento: UInt32

    private struct Colori {
        var fondo: UInt32, pannello: UInt32, inchiostro: UInt32, inchiostro2: UInt32, inchiostro3: UInt32
    }

    private var coloreAccento: Color { Tema.accentoTesto(accento, stile == .chiaro ? .light : .dark) }
    private var c: Colori {
        stile == .chiaro
            ? Colori(fondo: 0xF4F2ED, pannello: 0xE9E6DF, inchiostro: 0x131312, inchiostro2: 0x5F5E5A, inchiostro3: 0x9C9A95)
            : Colori(fondo: 0x121211, pannello: 0x1D1D1B, inchiostro: 0xF3F2F0, inchiostro2: 0xA5A39E, inchiostro3: 0x6E6C68)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            testata
            Spacer(minLength: 24)
            eroe
            if !dati.tipo.isEmpty {
                Spacer(minLength: 20)
                tipo
            }
            Spacer(minLength: 28)
            if !(soloPieni && dati.artisti.isEmpty && dati.canzoni.isEmpty) {
                HStack(alignment: .top, spacing: 24) {
                    if !(soloPieni && dati.artisti.isEmpty) { elenco("Top artists", dati.artisti, conSotto: false) }
                    if !(soloPieni && dati.canzoni.isEmpty) { elenco("Top songs", dati.canzoni, conSotto: true) }
                }
                Color.clear.frame(height: 24)
            }
            if !(soloPieni && dati.generi.isEmpty && dati.serie == nil && dati.giorno == nil) {
                HStack(alignment: .top, spacing: 24) {
                    if !(soloPieni && dati.generi.isEmpty) { generi }
                    if let serie = dati.serie { cifra("Longest streak", serie) }
                    if let giorno = dati.giorno { cifra("Busiest day", giorno) }
                }
            }
            if soloPieni { Spacer(minLength: 0) }
        }
        .padding(.horizontal, 64)
        .padding(.vertical, 64)
        .frame(width: Self.larghezza, height: Self.altezza, alignment: .topLeading)
        .background(Color(hex: c.fondo))
        .environment(\.colorScheme, stile == .chiaro ? .light : .dark)
    }

    private var soloPieni: Bool { dati.soloQuelloCheCe }

    // MARK: Pezzi

    private var testata: some View {
        HStack {
            Text(Marchio.nome).carattere(40, .extra, stretto: -0.03).foregroundStyle(Color(hex: c.inchiostro))
            Spacer()
            Text(dati.periodo).carattere(28, .semi).foregroundStyle(Color(hex: c.inchiostro))
                .padding(.horizontal, 26).frame(height: 56)
                .background(Color(hex: c.pannello), in: .capsule)
        }
    }

    private var eroe: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Year in music").carattere(32, .semi).foregroundStyle(Color(hex: c.inchiostro2))
            // le ore possono mancare in una scheda condivisa (spente nel foglio, o fuori dalla classifica)
            if !dati.numero.isEmpty {
                HStack(alignment: .lastTextBaseline, spacing: 22) {
                    Text(dati.numero).carattere(214, .extra, stretto: -0.05).foregroundStyle(coloreAccento)
                        .lineLimit(1).minimumScaleFactor(0.5)
                    Text(dati.unita).carattere(46, .semi).foregroundStyle(Color(hex: c.inchiostro))
                        .fixedSize()
                }
            }
        }
    }

    private var tipo: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(dati.tipo).carattere(64, .extra, stretto: -0.03).foregroundStyle(Color(hex: c.inchiostro))
            Text(dati.frase).carattere(32, .regolare).foregroundStyle(Color(hex: c.inchiostro2))
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Una classifica: il primo posto in un riquadro, gli altri sotto.
    private func elenco(_ titolo: String, _ righe: [Riga], conSotto: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(titolo).carattere(30, .grassetto).foregroundStyle(Color(hex: c.inchiostro2))
                .padding(.leading, 18).padding(.top, 10).padding(.bottom, 4)
            ForEach(Array(righe.prefix(5).enumerated()), id: \.element.id) { posto, riga in
                HStack(alignment: .center, spacing: 16) {
                    Text("\(posto + 1)").carattere(30, .extra).monospacedDigit()
                        .foregroundStyle(posto == 0 ? coloreAccento : Color(hex: c.inchiostro3))
                        .frame(width: 30, alignment: .leading)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(riga.titolo).carattere(conSotto ? (posto == 0 ? 31 : 29) : (posto == 0 ? 33 : 30), posto == 0 ? .grassetto : .semi)
                            .foregroundStyle(Color(hex: c.inchiostro)).lineLimit(1)
                        if conSotto, let sotto = riga.sotto {
                            Text(sotto).carattere(23, .medio).foregroundStyle(Color(hex: c.inchiostro2)).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 18)
                .frame(height: 74)
                // il primo posto in un riquadro: raggio 26 dentro al pannello di raggio 44, a 18 dal bordo
                .background {
                    if posto == 0 { RoundedRectangle(cornerRadius: 26, style: .continuous).fill(Color(hex: c.fondo)) }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .frame(maxWidth: .infinity, minHeight: 458, maxHeight: 458, alignment: .topLeading)
        .background(Color(hex: c.pannello), in: .rect(cornerRadius: 44, style: .continuous))
    }

    private var generi: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Top genres").carattere(26, .semi).foregroundStyle(Color(hex: c.inchiostro2))
            ForEach(Array(dati.generi.prefix(3).enumerated()), id: \.offset) { _, nome in
                Text(nome).carattere(30, .grassetto).foregroundStyle(Color(hex: c.inchiostro)).lineLimit(1)
            }
            if dati.generi.isEmpty { Text("None yet").carattere(32, .grassetto).foregroundStyle(Color(hex: c.inchiostro3)) }
        }
        .padding(28)
        .frame(maxWidth: .infinity, minHeight: 214, maxHeight: 214, alignment: .topLeading)
        .background(Color(hex: c.pannello), in: .rect(cornerRadius: 40, style: .continuous))
    }

    private func cifra(_ titolo: String, _ valore: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(titolo).carattere(26, .semi).foregroundStyle(Color(hex: c.inchiostro2))
            Text(valore).carattere(54, .extra, stretto: -0.03).foregroundStyle(Color(hex: c.inchiostro))
                .lineLimit(1).minimumScaleFactor(0.6)
            Spacer(minLength: 0)
        }
        .padding(28)
        .frame(maxWidth: .infinity, minHeight: 214, maxHeight: 214, alignment: .topLeading)
        .background(Color(hex: c.pannello), in: .rect(cornerRadius: 40, style: .continuous))
    }
}

/// Da una scheda a un file: PNG di 1080 per 1440 pixel.
@MainActor
enum EsportaScheda {
    static func png(_ dati: SchedaAnno.Dati, stile: SchedaAnno.Stile, accento: UInt32) -> Data? {
        let renderer = ImageRenderer(content: SchedaAnno(dati: dati, stile: stile, accento: accento))
        renderer.scale = 1
        renderer.proposedSize = ProposedViewSize(width: SchedaAnno.larghezza, height: SchedaAnno.altezza)
        guard let cg = renderer.cgImage else { return nil }
        #if os(iOS)
        return UIImage(cgImage: cg, scale: 1, orientation: .up).pngData()
        #else
        let bitmap = NSBitmapImageRep(cgImage: cg)
        // 1080 per 1440 punti, 72 punti per pollice: un pixel per punto
        bitmap.size = NSSize(width: SchedaAnno.larghezza, height: SchedaAnno.altezza)
        return bitmap.representation(using: .png, properties: [:])
        #endif
    }
}
