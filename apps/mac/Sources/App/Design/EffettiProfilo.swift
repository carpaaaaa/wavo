import AppKit
import CoreImage
import ImageIO
import SwiftUI

// Quello che rende un profilo personale: immagini anche animate, lo sfondo dietro la pagina, gli effetti sul nome,
// l'anello attorno alla foto. Tutto tenue, e tutto spento se chi guarda ha chiesto meno movimento.

extension EnvironmentValues {
    /// Vero quando gli effetti dei profili vanno tenuti fermi: movimento ridotto o scelta di chi guarda.
    @Entry var effettiSpenti = false
    /// La misura della pagina del profilo: serve alla scheda per allineare lo sfondo sfocato a quello vero.
    @Entry var paginaProfilo: CGSize? = nil
}

extension Color {
    /// Un colore qualsiasi reso leggibile come testo: scurito sul chiaro se è tenue, schiarito sullo scuro se è cupo.
    static func leggibile(_ hex: UInt32, _ schema: ColorScheme) -> Color {
        let colore = NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                             blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        var tinta: CGFloat = 0, saturazione: CGFloat = 0, luce: CGFloat = 0, alfa: CGFloat = 0
        colore.getHue(&tinta, saturation: &saturazione, brightness: &luce, alpha: &alfa)
        if schema == .light {
            guard luce > 0.55 else { return Color(hex: hex) }
            return Color(hue: tinta, saturation: min(0.75, max(0.45, saturazione * 1.6)), brightness: 0.45)
        }
        guard luce < 0.6 else { return Color(hex: hex) }
        return Color(hue: tinta, saturation: min(0.6, saturazione), brightness: 0.82)
    }
}

extension Color {
    /// Il colore come numero `RRGGBB`, per salvarlo.
    var esadecimale: UInt32 {
        guard let c = NSColor(self).usingColorSpace(.sRGB) else { return Tema.accentoBase }
        let r = UInt32((c.redComponent * 255).rounded()), g = UInt32((c.greenComponent * 255).rounded()), b = UInt32((c.blueComponent * 255).rounded())
        return (min(255, r) << 16) | (min(255, g) << 8) | min(255, b)
    }
}

// MARK: - Immagini

/// Un'immagine del profilo: ferma o animata, dalla rete o da un file appena scelto. Riempie lo spazio e si ritaglia.
struct Immagine: View {
    let url: URL?
    var raggio: CGFloat = 0
    /// Falso tiene ferme le immagini animate.
    var anima = true

    var body: some View {
        if let url, url.pathExtension.lowercased() == "gif" {
            ImmagineViva(url: url, raggio: raggio, anima: anima)
        } else if let url, url.isFileURL {
            ImmagineDaFile(url: url).clipShape(.rect(cornerRadius: raggio, style: .continuous))
        } else {
            Copertina(url: url, raggio: raggio)
        }
    }
}

/// Un file del disco, letto una volta sola.
private struct ImmagineDaFile: View {
    let url: URL
    @State private var figura: NSImage?

    var body: some View {
        Color.clear
            .overlay {
                if let figura { Image(nsImage: figura).resizable().scaledToFill() } else { Tema.piano }
            }
            .clipped()
            .task(id: url) { figura = NSImage(contentsOf: url) }
    }
}

/// Un'immagine animata: la disegna la vista di sistema, che fa scorrere i fotogrammi da sola.
struct ImmagineViva: NSViewRepresentable {
    let url: URL
    var raggio: CGFloat = 0
    var anima = true

    func makeNSView(context: Context) -> Contenitore { Contenitore() }

    func updateNSView(_ vista: Contenitore, context: Context) {
        vista.raggio = raggio
        vista.immagine.animates = anima
        vista.carica(url)
    }

    /// Tiene l'immagine più grande di sé quanto basta per riempirsi senza deformarla, e taglia quello che avanza.
    final class Contenitore: NSView {
        let immagine = NSImageView()
        var raggio: CGFloat = 0 { didSet { needsLayout = true } }
        private var caricato: URL?
        private var compito: Task<Void, Never>?

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = true
            immagine.imageScaling = .scaleAxesIndependently
            immagine.animates = true
            addSubview(immagine)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError("non si crea da file") }

        override func layout() {
            super.layout()
            let mezzo = min(bounds.width, bounds.height) / 2
            layer?.cornerRadius = min(raggio, mezzo)
            layer?.cornerCurve = raggio >= mezzo ? .circular : .continuous
            guard let misura = immagine.image?.size, misura.width > 0, misura.height > 0 else { immagine.frame = bounds; return }
            let scala = max(bounds.width / misura.width, bounds.height / misura.height)
            let largo = misura.width * scala, alto = misura.height * scala
            immagine.frame = NSRect(x: (bounds.width - largo) / 2, y: (bounds.height - alto) / 2, width: largo, height: alto)
        }

        func carica(_ url: URL) {
            guard url != caricato else { return }
            caricato = url
            compito?.cancel()
            compito = Task { [weak self] in
                let dati = await Self.leggi(url)
                guard !Task.isCancelled, let self, let dati, let figura = NSImage(data: dati) else { return }
                self.immagine.image = figura
                self.needsLayout = true
            }
        }

        private nonisolated static func leggi(_ url: URL) async -> Data? {
            if url.isFileURL { return try? Data(contentsOf: url) }
            return try? await URLSession.shared.data(from: url).0
        }

        // è solo un'immagine: i clic passano a quello che c'è sotto
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

// MARK: - Sfondo

/// Lo sfondo scelto per il profilo, dietro a tutta la pagina: attenuato dal colore del fondo perché il testo resti
/// leggibile, e sfumato verso l'alto e verso sinistra, dove la pagina confina con le barre.
struct SfondoProfilo: View {
    let url: URL
    /// Falso nell'anteprima del foglio, dove lo sfondo arriva fino ai bordi.
    var sfumaBordi = true

    /// Il nome dello spazio di coordinate della pagina.
    static let spazio = "paginaProfilo"

    /// Quanto il colore del fondo copre l'immagine: di più sul chiaro, dove un'immagine scura sporcherebbe la pagina.
    static func velo(_ schema: ColorScheme) -> Double { schema == .dark ? 0.68 : 0.8 }

    @Environment(\.effettiSpenti) private var spenti
    @Environment(\.colorScheme) private var schema

    var body: some View {
        Immagine(url: url, anima: !spenti)
            .overlay { Tema.fondo.opacity(Self.velo(schema)) }
            .overlay(alignment: .top) {
                if sfumaBordi {
                    LinearGradient(colors: [Tema.fondo, Tema.fondo.opacity(0)], startPoint: .top, endPoint: .bottom).frame(height: 110)
                }
            }
            .overlay(alignment: .leading) {
                if sfumaBordi {
                    LinearGradient(colors: [Tema.fondo, Tema.fondo.opacity(0)], startPoint: .leading, endPoint: .trailing).frame(width: 70)
                }
            }
            .clipped()
            .accessibilityHidden(true)
    }
}

/// Lo stesso sfondo, già sfocato: sta sotto la scheda. Si prepara una volta sola, piccolo, fuori dal filo principale;
/// di un'immagine animata si sfoca il primo fotogramma, così sotto la scheda non si muove niente.
struct SfondoSfocato: View {
    let url: URL
    let raggio: Double
    /// Quanto è larga la pagina in cui lo sfondo è disteso: la sfocatura è in punti di pagina.
    let larghezza: CGFloat

    @State private var figura: NSImage?
    @Environment(\.colorScheme) private var schema

    var body: some View {
        Color.clear
            .overlay {
                if let figura { Image(nsImage: figura).resizable().scaledToFill() }
            }
            .overlay { Tema.fondo.opacity(SfondoProfilo.velo(schema)) }
            .clipped()
            .task(id: Chiave(url: url, raggio: raggio.rounded(), larghezza: (larghezza / 40).rounded())) {
                // mentre il cursore si muove si aspetta un attimo prima di rifare il conto
                try? await Task.sleep(for: .milliseconds(figura == nil ? 0 : 60))
                guard !Task.isCancelled else { return }
                if let pronta = await Self.prepara(url, raggio: raggio, larghezza: Double(max(200, larghezza))) {
                    figura = NSImage(cgImage: pronta.immagine, size: NSSize(width: pronta.immagine.width, height: pronta.immagine.height))
                }
            }
    }

    private struct Chiave: Hashable { var url: URL; var raggio: Double; var larghezza: Double }
    private struct Pronta: @unchecked Sendable { let immagine: CGImage }

    private nonisolated static func prepara(_ url: URL, raggio: Double, larghezza: Double) async -> Pronta? {
        let dati: Data?
        if url.isFileURL { dati = try? Data(contentsOf: url) } else { dati = try? await URLSession.shared.data(from: url).0 }
        guard let dati, let sorgente = CGImageSourceCreateWithData(dati as CFData, nil) else { return nil }
        let lato = 520.0
        let scelte: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: lato,
                                       kCGImageSourceCreateThumbnailWithTransform: true]
        guard let piccola = CGImageSourceCreateThumbnailAtIndex(sorgente, 0, scelte as CFDictionary) else { return nil }
        let base = CIImage(cgImage: piccola)
        // il raggio è in punti di pagina: qui l'immagine è più piccola della pagina
        let sigma = raggio * Double(piccola.width) / larghezza
        let sfocata = base.clampedToExtent().applyingGaussianBlur(sigma: max(0.5, sigma)).cropped(to: base.extent)
        guard let pronta = CIContext().createCGImage(sfocata, from: base.extent) else { return nil }
        return Pronta(immagine: pronta)
    }
}

// MARK: - Foto e nome

/// La foto del profilo con il bordo che la stacca dal banner e, se scelto, un anello di colore piatto.
struct FotoProfilo: View {
    let profilo: Profilo
    var lato: CGFloat = 84

    @Environment(\.effettiSpenti) private var spenti

    var body: some View {
        let spessore: CGFloat = profilo.anello == nil ? 5 : 6
        Group {
            if let foto = profilo.foto {
                Immagine(url: foto, raggio: lato / 2, anima: !spenti).clipShape(.circle)
            } else {
                Avatar(url: nil, nome: profilo.nome, lato: lato, colore: Color(hex: profilo.sfumatura.first ?? Tema.accentoBase))
            }
        }
        .frame(width: lato, height: lato)
        // il bordo del colore della scheda stacca la foto dal banner
        .overlay { Circle().strokeBorder(Tema.piano, lineWidth: spessore).padding(-spessore) }
        .overlay {
            if let anello = profilo.anello {
                Circle().strokeBorder(Color(hex: anello.colore), lineWidth: 2.5).padding(-spessore)
                    .shadow(color: Color(hex: anello.colore).opacity(anello.alone && !spenti ? 0.6 : 0), radius: 7)
            }
        }
        .accessibilityLabel("Photo of \(profilo.nome)")
    }
}

/// Il nome sul profilo, con l'effetto scelto: alone, sfumato, luccichio, scritto a macchina. Fermo e semplice quando
/// gli effetti sono spenti.
struct NomeProfilo: View {
    let testo: String
    var effetto: Profilo.EffettoNome = .nessuno
    /// I colori della sfumatura del profilo, per il nome sfumato.
    var colori: [UInt32] = []
    /// Il colore di alone e luccichio.
    var tinta: UInt32 = Tema.accentoBase
    var misura: CGFloat = 20

    @Environment(\.effettiSpenti) private var spenti
    @Environment(\.colorScheme) private var schema
    @State private var battute = 0

    var body: some View {
        switch spenti ? .nessuno : effetto {
        case .nessuno:
            scritta.foregroundStyle(Tema.inchiostro)
        case .alone:
            // sullo scuro l'alone è luce attorno alle lettere; sul chiaro un velo di colore
            scritta.foregroundStyle(Tema.inchiostro)
                .shadow(color: Color(hex: tinta).opacity(schema == .dark ? 0.75 : 0.95), radius: 5)
                .shadow(color: Color(hex: tinta).opacity(schema == .dark ? 0.45 : 0.8), radius: 12)
        case .sfumato:
            let leggibili = colori.map { Color.leggibile($0, schema) }
            scritta.foregroundStyle(LinearGradient(colors: leggibili.count > 1 ? leggibili : [Color.leggibile(tinta, schema), Tema.inchiostro],
                                                   startPoint: .leading, endPoint: .trailing))
        case .luccichio:
            TimelineView(.animation(minimumInterval: 1 / 30)) { tempo in
                // una passata lenta ogni cinque secondi, poi ferma
                let giro = tempo.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 5) / 1.8
                let centro = -0.4 + 1.8 * min(1, giro)
                scritta.foregroundStyle(LinearGradient(stops: [.init(color: Tema.inchiostro, location: 0),
                                                               .init(color: Color.leggibile(tinta, schema), location: 0.5),
                                                               .init(color: Tema.inchiostro, location: 1)],
                                                       startPoint: UnitPoint(x: centro - 0.35, y: 0.5), endPoint: UnitPoint(x: centro + 0.35, y: 0.5)))
            }
        case .macchina:
            // il nome intero tiene il posto, quello battuto gli sta sopra: niente salti mentre si scrive
            scritta.hidden()
                .overlay(alignment: .leading) {
                    Text(String(testo.prefix(battute))).carattere(misura, .extra, stretto: -0.02).foregroundStyle(Tema.inchiostro)
                        .fixedSize()
                }
                .task(id: testo) {
                    battute = 0
                    for lettera in 1...max(1, testo.count) {
                        try? await Task.sleep(for: .milliseconds(85))
                        guard !Task.isCancelled else { return }
                        battute = lettera
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(testo)
        }
    }

    private var scritta: some View {
        Text(testo).carattere(misura, .extra, stretto: -0.02).lineLimit(1)
    }
}
