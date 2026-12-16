#if os(macOS)
import AppKit
#else
import UIKit
#endif
import PlayerModels
import SwiftUI

// I pezzi che le pagine di catalogo e libreria hanno in comune.

extension URL {
    /// Le copertine del catalogo esistono in più misure, scritte nell'indirizzo: a una riga basta quella piccola,
    /// e una lista lunga resta leggera da scorrere. Un indirizzo fatto in altro modo torna com'è.
    func ridotta(a lato: Int) -> URL {
        let testo = absoluteString
        guard !isFileURL, let tratto = testo.range(of: #"/\d+x\d+-"#, options: .regularExpression) else { return self }
        return URL(string: testo.replacingCharacters(in: tratto, with: "/\(lato)x\(lato)-")) ?? self
    }
}

extension Animation {
    /// La molla dei movimenti, o niente se chi usa il Mac ha chiesto di ridurli.
    static func molla(fermo: Bool) -> Animation? { fermo ? nil : Tema.molla }
}

// MARK: - Copertine

/// Una copertina che può muoversi: le GIF si animano e i file scelti dal disco si leggono da lì.
/// Per tutto il resto è la `Copertina` di sempre. Senza immagine, una nota sul piano.
struct CopertinaViva: View {
    let url: URL?
    var raggio: CGFloat = Tema.raggioCopertina

    var body: some View {
        if let url {
            if url.isFileURL || url.pathExtension.lowercased() == "gif" {
                ImmagineLetta(url: url, raggio: raggio)
            } else {
                Copertina(url: url, raggio: raggio)
            }
        } else {
            Tema.piano
                .overlay { Icona("music.note", misura: 15).foregroundStyle(Tema.inchiostro3) }
                .clipShape(.rect(cornerRadius: raggio, style: .continuous))
        }
    }
}

/// Legge l'immagine per conto suo: `AsyncImage` mostra una GIF ferma.
private struct ImmagineLetta: View {
    let url: URL
    let raggio: CGFloat

    @State private var immagine: NSImage?
    @Environment(\.accessibilityReduceMotion) private var fermo

    var body: some View {
        Color.clear
            .overlay {
                if let immagine {
                    if url.pathExtension.lowercased() == "gif" {
                        // i clic passano oltre: la copertina sta spesso dentro un pulsante
                        #if os(macOS)
                        ImmagineAnimata(immagine: immagine, raggio: raggio, ferma: fermo).allowsHitTesting(false)
                        #else
                        ImmagineMossa(url: url, raggio: raggio, anima: !fermo).allowsHitTesting(false)
                        #endif
                    } else {
                        Image(nsImage: immagine).resizable().scaledToFill()
                    }
                } else {
                    Tema.piano
                }
            }
            .clipShape(.rect(cornerRadius: raggio, style: .continuous))
            .task(id: url) {
                let dati = await Self.leggi(url)
                immagine = dati.flatMap { NSImage(data: $0) }
            }
    }

    private nonisolated static func leggi(_ url: URL) async -> Data? {
        guard Indirizzi.siApre(url) else { return nil }
        if url.isFileURL { return try? Data(contentsOf: url) }
        return try? await URLSession.shared.data(from: url).0
    }
}

#if os(macOS)
/// Una GIF che si muove. La vista di sistema non sa riempire ritagliando: la si tiene più grande del riquadro,
/// dentro un contenitore che ritaglia con gli angoli del disegno.
private struct ImmagineAnimata: NSViewRepresentable {
    let immagine: NSImage
    let raggio: CGFloat
    let ferma: Bool

    func makeNSView(context: Context) -> Riquadro { Riquadro() }

    func updateNSView(_ riquadro: Riquadro, context: Context) {
        riquadro.layer?.cornerRadius = raggio
        riquadro.figura.animates = !ferma
        if riquadro.figura.image !== immagine {
            riquadro.figura.image = immagine
            riquadro.needsLayout = true
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Riquadro, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    final class Riquadro: NSView {
        let figura = NSImageView()

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = true
            layer?.cornerCurve = .continuous
            figura.imageScaling = .scaleAxesIndependently
            figura.imageFrameStyle = .none
            figura.animates = true
            addSubview(figura)
            setAccessibilityElement(false)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("non si usa") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            guard let misura = figura.image?.size, misura.width > 0, misura.height > 0 else { figura.frame = bounds; return }
            let scala = max(bounds.width / misura.width, bounds.height / misura.height)
            let largo = misura.width * scala, alto = misura.height * scala
            figura.frame = NSRect(x: (bounds.width - largo) / 2, y: (bounds.height - alto) / 2, width: largo, height: alto)
        }
    }
}
#endif

// MARK: - Schede e griglie

/// Quante colonne stanno in una larghezza, dato il lato minimo di una scheda.
enum Griglia {
    static let schede: CGFloat = 180
    static let tondi: CGFloat = 120
    static let spazioSchede: CGFloat = 16
    static let spazioTondi: CGFloat = 28

    static func colonne(_ largo: CGFloat, minimo: CGFloat, spazio: CGFloat) -> Int {
        max(2, Int((largo + spazio) / (minimo + spazio)))
    }

    static func schede(_ largo: CGFloat) -> [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: spazioSchede, alignment: .top),
              count: colonne(largo, minimo: schede, spazio: spazioSchede))
    }

    static func tondi(_ largo: CGFloat) -> [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: spazioTondi, alignment: .top),
              count: colonne(largo, minimo: tondi, spazio: spazioTondi))
    }
}

extension View {
    /// Tiene aggiornata la larghezza utile della pagina, per decidere le colonne.
    func misuraLarghezza(_ largo: Binding<CGFloat>) -> some View {
        onGeometryChange(for: CGFloat.self) { $0.size.width } action: { nuova in
            if nuova > 0, abs(nuova - largo.wrappedValue) > 0.5 { largo.wrappedValue = nuova }
        }
    }
}

/// Una scheda: figura quadrata, titolo e una riga sotto. Si preme per aprirla; passando sopra compare
/// il tasto per ascoltarla subito. Tonda, col nome al centro, per gli artisti.
struct SchedaRaccolta: View {
    let figura: URL?
    let sopra: String
    var sotto = ""
    var tonda = false
    var suona: (() -> Void)? = nil
    /// Per le mie playlist: fissa o toglie la puntina (in cima alla libreria, al massimo tre).
    var fissa: (() -> Void)? = nil
    /// Vero se è già fissata: la puntina resta sempre in vista, in un angolo della figura.
    var fissata = false
    /// Falso quando le tre puntine sono già usate: quella di una non fissata non si offre.
    var puoFissare = true
    let apri: () -> Void

    @State private var su = false

    @Environment(\.accessibilityReduceMotion) private var fermo

    var body: some View {
        Button(action: apri) {
            VStack(alignment: tonda ? .center : .leading, spacing: tonda ? 10 : 8) {
                Group {
                    if tonda {
                        Copertina(url: figura?.ridotta(a: 500), raggio: 0).clipShape(.circle)
                    } else {
                        CopertinaViva(url: figura?.ridotta(a: 500))
                    }
                }
                .aspectRatio(1, contentMode: .fit)
                if tonda {
                    Text(sopra).carattere(13, .semi).foregroundStyle(Tema.inchiostro).lineLimit(1)
                } else if sotto.isEmpty {
                    Text(sopra).carattere(13, .semi).foregroundStyle(Tema.inchiostro).lineLimit(1)
                } else {
                    DueRighe(sopra: sopra, sotto: sotto)
                }
            }
            .frame(maxWidth: .infinity, alignment: tonda ? .center : .leading)
            .contentShape(.rect)
        }
        .buttonStyle(Premuto())
        .accessibilityLabel(sotto.isEmpty ? sopra : "\(sopra), \(sotto)")
        .overlay(alignment: .top) {
            if let suona {
                // un quadrato largo quanto la figura, per mettere il tasto nel suo angolo
                Color.clear
                    .aspectRatio(1, contentMode: .fit)
                    .overlay(alignment: .bottomTrailing) {
                        Button(action: suona) {
                            Icona("play.fill", misura: 13, peso: .bold)
                                .foregroundStyle(Tema.fondo)
                                .offset(x: 1)
                                .frame(width: 36, height: 36)
                                .background(Tema.inchiostro, in: .circle)
                                .contentShape(.circle)
                        }
                        .buttonStyle(Premuto())
                        .padding(8)
                        .opacity(su ? 1 : 0)
                        .offset(y: su || fermo ? 0 : 4)
                        .accessibilityLabel("Play \(sopra)")
                    }
            }
        }
        .overlay(alignment: .top) {
            if let fissa, fissata || puoFissare {
                // la puntina nell'angolo in alto a destra: sempre in vista se è fissata, passandoci sopra se no
                Color.clear
                    .aspectRatio(1, contentMode: .fit)
                    .overlay(alignment: .topTrailing) {
                        Button(action: fissa) {
                            Icona(fissata ? "pin.fill" : "pin", misura: 13, peso: .semibold)
                                .foregroundStyle(fissata ? Tema.fondo : Tema.inchiostro)
                                .frame(width: 30, height: 30)
                                .background(fissata ? Tema.inchiostro : Tema.piano, in: .circle)
                                .contentShape(.circle)
                        }
                        .buttonStyle(Premuto())
                        .padding(8)
                        .opacity(fissata || su ? 1 : 0)
                        .accessibilityLabel(fissata ? "Unpin \(sopra)" : "Pin \(sopra) to the top")
                    }
            }
        }
        // la stessa scelta dal tasto destro; con le tre puntine già usate la voce c'è ma è spenta e lo dice
        .contextMenu {
            if let fissa {
                Button(fissata ? "Unpin from the top" : (puoFissare ? "Pin to the top" : "Pin to the top (3 already pinned)"), action: fissa)
                    .disabled(!fissata && !puoFissare)
            }
        }
        .onHover { su = $0 }
        .animation(Tema.breve, value: su)
    }
}

// MARK: - Pulsanti e gettoni

/// Un gettone quieto: icona e parola su una pillola bassa. Acceso si riempie d'inchiostro.
/// È solo l'aspetto: chi lo usa lo mette dentro un pulsante o un menu.
struct Gettone: View {
    var icona: String? = nil
    let testo: String
    var acceso = false
    /// La freccetta di chi apre un menu.
    var freccia = false
    /// Un numero che appartiene al tasto (quante persone seguono, per «Follow»), dopo un filo sottile.
    var numero: String? = nil

    var body: some View {
        HStack(spacing: 6) {
            if let icona { Icona(icona, misura: 12) }
            Text(testo).carattere(12, .semi)
            if freccia { Icona("chevron.down", misura: 9, peso: .semibold).opacity(0.7) }
            if let numero {
                Rectangle().fill(ForegroundStyle().opacity(0.25)).frame(width: 1, height: 12).padding(.horizontal, 3)
                Text(numero).carattere(12, .semi).monospacedDigit()
            }
        }
        .foregroundStyle(acceso ? Tema.fondo : Tema.inchiostro2)
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(acceso ? Tema.inchiostro : Tema.piano, in: .capsule)
        .contentShape(.capsule)
    }
}

/// Il tasto grande per ascoltare una raccolta: tondo, pieno d'accento.
struct PulsanteAscolta: View {
    /// Vero se quello che suona viene da qui: allora il tasto mette in pausa.
    let suona: Bool
    let azione: () -> Void

    @Environment(Aspetto.self) private var aspetto

    var body: some View {
        Button(action: azione) {
            Icona(suona ? "pause.fill" : "play.fill", misura: 17, peso: .semibold)
                .foregroundStyle(aspetto.sopraAccento)
                // il triangolo pesa a sinistra: un filo a destra e sembra al centro
                .offset(x: suona ? 0 : 1.5)
                .frame(width: 48, height: 48)
                .background(aspetto.accento, in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(Premuto())
        .accessibilityLabel(suona ? "Pause" : "Play")
    }
}

/// Un'azione scritta, piccola, accanto a un titolo: «Mostra tutti».
struct AzioneScritta: View {
    let testo: String
    let azione: () -> Void

    @State private var sopra = false

    init(_ testo: String, azione: @escaping () -> Void) {
        self.testo = testo; self.azione = azione
    }

    var body: some View {
        Button(action: azione) {
            Text(testo).carattere(12, .semi)
                .foregroundStyle(sopra ? Tema.inchiostro : Tema.inchiostro2)
                .padding(.vertical, 4)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { sopra = $0 }
    }
}

/// Un titolo di sezione con, a destra, un'azione scritta.
struct TitoloConAzione: View {
    let titolo: String
    var azione: String? = nil
    var fai: () -> Void = {}

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            TitoloSezione(titolo)
            if let azione { AzioneScritta(azione, azione: fai).fixedSize() }
        }
    }
}

/// Una riga sola, al centro della pagina: per quando non c'è niente da mostrare.
struct RigaSola: View {
    let testo: String

    init(_ testo: String) { self.testo = testo }

    var body: some View {
        Text(testo)
            .carattere(13)
            .foregroundStyle(Tema.inchiostro2)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // la barra del lettore copre il fondo: il centro è quello della parte che si vede
            .padding(.bottom, Tema.lettoreAltezza)
    }
}

/// L'intestazione di una pagina: figura grande a sinistra, a destra il tipo, il titolo e quello che serve sotto.
struct Intestazione<Figura: View, Sotto: View>: View {
    let tipo: String
    let titolo: String
    @ViewBuilder var figura: Figura
    @ViewBuilder var sotto: Sotto

    var body: some View {
        #if os(iOS)
        // su iPhone la figura sta sopra, al centro, e il titolo sotto: affiancati non ci starebbero
        VStack(alignment: .leading, spacing: 18) {
            figura.frame(width: 230, height: 230).frame(maxWidth: .infinity)
            testi
        }
        #else
        HStack(alignment: .bottom, spacing: 24) {
            figura.frame(width: 200, height: 200)
            testi
        }
        #endif
    }

    private var testi: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(tipo).carattere(12, .semi).foregroundStyle(Tema.inchiostro2)
            Text(titolo)
                .carattere(34, .extra, stretto: -0.03)
                .foregroundStyle(Tema.inchiostro)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
                .padding(.top, 4)
            sotto
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
