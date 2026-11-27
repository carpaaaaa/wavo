import AppKit
import ImageIO
import SwiftUI

// Quello che rende un profilo personale, tutto dentro la scheda come su Discord: le due tinte della sfumatura,
// immagini anche animate, l'anello attorno alla foto, il nome col suo carattere e il suo effetto. Niente aloni:
// tutto piatto, e tutto fermo se chi guarda ha chiesto meno movimento.

extension EnvironmentValues {
    /// Vero quando gli effetti dei profili vanno tenuti fermi: movimento ridotto o scelta di chi guarda.
    @Entry var effettiSpenti = false
}

extension Color {
    /// Il colore come numero `RRGGBB`, per salvarlo.
    var esadecimale: UInt32 {
        guard let c = NSColor(self).usingColorSpace(.sRGB) else { return Tema.accentoBase }
        let r = UInt32((c.redComponent * 255).rounded()), g = UInt32((c.greenComponent * 255).rounded()), b = UInt32((c.blueComponent * 255).rounded())
        return (min(255, r) << 16) | (min(255, g) << 8) | min(255, b)
    }
}

// MARK: - Colore in OKLCH

/// Un colore in OKLCH: luce, croma (quanto è pieno) e tinta in gradi. Ci si lavora qui perché la luce è quella che
/// vede l'occhio: fissandola, qualunque tinta resta leggibile, e una sfumatura fatta qui non passa dal grigio.
struct Oklch: Hashable, Sendable {
    var l: Double
    var c: Double
    var h: Double

    init(l: Double, c: Double, h: Double) { self.l = l; self.c = c; self.h = h }

    init(hex: UInt32) {
        func lineare(_ v: UInt32) -> Double {
            let x = Double(v & 0xFF) / 255
            return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
        }
        let r = lineare(hex >> 16), g = lineare(hex >> 8), b = lineare(hex)
        let l1 = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m1 = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s1 = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        let L = 0.2104542553 * l1 + 0.7936177850 * m1 - 0.0040720468 * s1
        let A = 1.9779984951 * l1 - 2.4285922050 * m1 + 0.4505937099 * s1
        let B = 0.0259040371 * l1 + 0.7827717662 * m1 - 0.8086757660 * s1
        l = L
        c = (A * A + B * B).squareRoot()
        h = (atan2(B, A) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }

    /// I canali sRGB lineari, anche fuori da 0...1 quando il colore non sta nello schermo.
    private static func lineari(_ l: Double, _ c: Double, _ h: Double) -> (Double, Double, Double) {
        let a = c * cos(h * .pi / 180), b = c * sin(h * .pi / 180)
        let l1 = pow(l + 0.3963377774 * a + 0.2158037573 * b, 3)
        let m1 = pow(l - 0.1055613458 * a - 0.0638541728 * b, 3)
        let s1 = pow(l - 0.0894841775 * a - 1.2914855480 * b, 3)
        return (4.0767416621 * l1 - 3.3077115913 * m1 + 0.2309699292 * s1,
                -1.2684380046 * l1 + 2.6097574011 * m1 - 0.3413193965 * s1,
                -0.0041960863 * l1 - 0.7034186147 * m1 + 1.7076147010 * s1)
    }

    /// Lo stesso colore con quella luce e al più quella croma, ridotta finché sta dentro lo schermo: tagliare i canali
    /// sposterebbe la tinta (un giallo scuro diventerebbe verde), togliere croma no.
    func dentro(luce: Double, croma massimo: Double) -> Oklch {
        let dentro = { (c: Double) -> Bool in
            let (r, g, b) = Self.lineari(luce, c, h)
            return [r, g, b].allSatisfy { $0 >= -0.0005 && $0 <= 1.0005 }
        }
        var alto = min(c, massimo)
        if dentro(alto) { return Oklch(l: luce, c: alto, h: h) }
        var basso = 0.0
        for _ in 0..<16 {
            let mezzo = (basso + alto) / 2
            if dentro(mezzo) { basso = mezzo } else { alto = mezzo }
        }
        return Oklch(l: luce, c: basso, h: h)
    }

    /// Il colore così com'è (va già portato dentro lo schermo con `dentro`).
    var colore: Color {
        let (r, g, b) = Self.lineari(l, c, h)
        func gamma(_ v: Double) -> Double {
            let x = min(1, max(0, v))
            return x <= 0.0031308 ? 12.92 * x : 1.055 * pow(x, 1 / 2.4) - 0.055
        }
        return Color(.sRGB, red: gamma(r), green: gamma(g), blue: gamma(b), opacity: 1)
    }

    var hex: UInt32 { colore.esadecimale }

    /// A metà strada fra due colori, con la tinta che gira dalla parte più corta.
    func verso(_ altro: Oklch, _ t: Double) -> Oklch {
        var giro = altro.h - h
        if giro > 180 { giro -= 360 }
        if giro < -180 { giro += 360 }
        return Oklch(l: l + (altro.l - l) * t, c: c + (altro.c - c) * t, h: (h + giro * t + 360).truncatingRemainder(dividingBy: 360))
    }

    /// Una tinta pura, con luce e croma da campione: per i cursori e le scelte a mano.
    static func campione(_ tinta: Double) -> Oklch { Oklch(l: 0.7, c: 0.13, h: tinta).dentro(luce: 0.7, croma: 0.13) }
}

// MARK: - Le tinte di un profilo

/// I colori di una scheda, ricavati dalle due tinte scelte da chi è il profilo. Di quelle tinte si tiene solo il
/// colore: la luce la decide l'app per tema, così il testo si legge sempre e la scheda non diventa mai sporca.
/// Sullo scuro la scheda è scura e il testo chiaro, sul chiaro il contrario: l'inchiostro dell'app va bene così com'è.
/// Bianco e nero fanno eccezione: decidono loro il tema della scheda (nero scura, bianco chiara), anche contro quello
/// dell'app, e la scheda lo passa ai suoi testi con `schema`.
struct TintaProfilo {
    let fondo: [Gradient.Stop]
    let inizio: UnitPoint
    let fine: UnitPoint
    /// Il tema della scheda: quello dell'app, o quello voluto dal bianco o dal nero.
    let schema: ColorScheme
    /// Il colore della scheda dove sta la foto: fa da bordo fra la foto e il banner.
    let bordo: Color
    /// Il nome colorato, la sfumatura del nome, l'ombra piena del rilievo, l'anello, il lampo del luccichio.
    let nome: Color
    let sfumatoNome: [Color]
    let rilievo: Color
    let anello: Color
    let lampo: Color

    /// Sotto questa croma un colore è bianco, nero o grigio: conta solo se è chiaro o scuro.
    static func neutro(_ colore: Oklch) -> Bool { colore.c < 0.03 }
    static func neutro(_ hex: UInt32) -> Bool { neutro(Oklch(hex: hex)) }

    /// `seguiNeutri` falso tiene il tema dell'app anche col bianco e col nero: per le anteprime sul fondo del foglio.
    init(_ profilo: Profilo, _ schema: ColorScheme, seguiNeutri: Bool = true) {
        self.init(colori: profilo.tinteScheda, verso: profilo.verso, schema: schema, seguiNeutri: seguiNeutri)
    }

    init(colori: [UInt32], verso: Double, schema temaApp: ColorScheme, seguiNeutri: Bool = true) {
        let primo = Oklch(hex: colori.first ?? Profilo.tinteDiBase[0])
        var secondo = colori.count > 1 ? Oklch(hex: colori[1]) : primo
        if colori.count < 2 { secondo.h = (primo.h + 28).truncatingRemainder(dividingBy: 360) }
        let n1 = Self.neutro(primo), n2 = Self.neutro(secondo)

        // il tema della scheda: lo decide il primo colore neutro, se c'è
        var tema = temaApp
        if seguiNeutri {
            if n1 { tema = primo.l < 0.5 ? .dark : .light } else if n2 { tema = secondo.l < 0.5 ? .dark : .light }
        }
        schema = tema
        let scuro = tema == .dark

        /// Un colore del fondo nella fascia di luce del tema. Il nero sulla scheda chiara e il bianco su quella scura
        /// diventano grigi, abbastanza lontani dall'inchiostro da lasciarlo leggere.
        func diFondo(_ c: Oklch, primo: Bool) -> Oklch {
            if Self.neutro(c) {
                let nero = c.l < 0.5
                let luce = scuro ? (nero ? (primo ? 0.17 : 0.13) : 0.42) : (nero ? 0.72 : (primo ? 0.975 : 0.935))
                return Oklch(l: luce, c: 0, h: c.h)
            }
            return c.dentro(luce: scuro ? (primo ? 0.33 : 0.24) : (primo ? 0.91 : 0.85), croma: scuro ? (primo ? 0.10 : 0.09) : (primo ? 0.055 : 0.07))
        }
        /// Fra un grigio e un colore la tinta è quella del colore: un grigio non ne ha, e girarla tingerebbe il mezzo.
        func accoppia(_ a: Oklch, _ b: Oklch) -> (Oklch, Oklch) {
            var a = a, b = b
            if a.c < 0.005 { a.h = b.h }
            if b.c < 0.005 { b.h = a.h }
            return (a, b)
        }

        let (da, a) = accoppia(diFondo(primo, primo: true), diFondo(secondo, primo: false))
        fondo = (0...7).map { passo in
            let t = Double(passo) / 7
            let punto = da.verso(a, t)
            return Gradient.Stop(color: punto.dentro(luce: punto.l, croma: punto.c).colore, location: t)
        }
        // come nel CSS: 0 gradi va verso l'alto, 90 verso destra, 180 verso il basso
        let radianti = verso * .pi / 180
        let dx = sin(radianti) / 2, dy = -cos(radianti) / 2
        inizio = UnitPoint(x: 0.5 - dx, y: 0.5 - dy)
        fine = UnitPoint(x: 0.5 + dx, y: 0.5 + dy)
        // dove cade sulla sfumatura il centro della foto, a circa un quinto dell'altezza della scheda
        let lungo = (2 * dx) * (2 * dx) + (2 * dy) * (2 * dy)
        let t = lungo > 0 ? min(1, max(0, ((0.5 - inizio.x) * 2 * dx + (0.22 - inizio.y) * 2 * dy) / lungo)) : 0
        let alto = da.verso(a, t)
        bordo = alto.dentro(luce: alto.l, croma: alto.c).colore

        // nome, anello e lampi prendono il colore che ha una tinta; se sono tutti e due neutri, l'inchiostro
        let fonte: Oklch? = !n1 ? primo : (!n2 ? secondo : nil)
        func grigio(_ luce: Double) -> Oklch { Oklch(l: luce, c: 0, h: 0) }
        func perNome(_ c: Oklch) -> Oklch {
            Self.neutro(c) ? grigio(scuro ? 0.93 : 0.3) : c.dentro(luce: scuro ? 0.84 : 0.45, croma: scuro ? 0.12 : 0.14)
        }
        nome = (fonte.map(perNome) ?? grigio(scuro ? 0.95 : 0.2)).colore
        let (nome1, nome2) = accoppia(perNome(primo), Self.neutro(secondo) ? grigio(scuro ? 0.93 : 0.3)
                                          : secondo.dentro(luce: scuro ? 0.80 : 0.48, croma: scuro ? 0.13 : 0.15))
        sfumatoNome = (0...3).map { nome1.verso(nome2, Double($0) / 3) }.map { $0.dentro(luce: $0.l, croma: $0.c).colore }
        rilievo = (fonte?.dentro(luce: scuro ? 0.52 : 0.74, croma: 0.14) ?? grigio(scuro ? 0.45 : 0.8)).colore
        anello = (fonte?.dentro(luce: scuro ? 0.78 : 0.55, croma: 0.13) ?? grigio(scuro ? 0.95 : 0.22)).colore
        lampo = (fonte?.dentro(luce: scuro ? 0.97 : 0.66, croma: scuro ? 0.05 : 0.17) ?? grigio(scuro ? 1 : 0.55)).colore
    }
}

/// Il fondo della scheda: la sfumatura delle due tinte con un filo di grana sopra.
struct FondoScheda: View {
    let tinta: TintaProfilo

    var body: some View {
        LinearGradient(stops: tinta.fondo, startPoint: tinta.inizio, endPoint: tinta.fine)
            .overlay {
                Image(decorative: Grana.immagine, scale: 2)
                    .resizable(resizingMode: .tile)
                    .blendMode(.overlay)
                    .opacity(0.32)
            }
            .accessibilityHidden(true)
    }
}

/// La grana: un quadrato di rumore grigio fatto una volta sola e ripetuto.
@MainActor
enum Grana {
    static let immagine: CGImage = {
        let lato = 192
        var pixel = [UInt8](repeating: 0, count: lato * lato * 4)
        var seme: UInt64 = 0x9E3779B97F4A7C15
        for i in 0..<(lato * lato) {
            seme = seme &* 6364136223846793005 &+ 1442695040888963407
            let v = UInt8(truncatingIfNeeded: seme >> 56)
            let alfa = UInt8(truncatingIfNeeded: (seme >> 40) & 0x7F)
            pixel[i * 4] = v; pixel[i * 4 + 1] = v; pixel[i * 4 + 2] = v; pixel[i * 4 + 3] = alfa
        }
        let spazio = CGColorSpaceCreateDeviceRGB()
        let contesto = CGContext(data: &pixel, width: lato, height: lato, bitsPerComponent: 8, bytesPerRow: lato * 4, space: spazio,
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        return contesto!.makeImage()!
    }()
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

// MARK: - Foto

/// La foto del profilo con il bordo del colore della scheda che la stacca dal banner e, se scelto, l'anello nel suo
/// colore (scelto da chi è il profilo, di partenza quello delle tinte): una
/// linea, oppure due linee con lo stesso bordo in mezzo. Piatto, senza alone.
struct FotoProfilo: View {
    let profilo: Profilo
    let tinta: TintaProfilo
    var lato: CGFloat = 88

    @Environment(\.effettiSpenti) private var spenti

    var body: some View {
        Group {
            if let foto = profilo.foto {
                Immagine(url: foto, raggio: lato / 2, anima: !spenti).clipShape(.circle)
            } else {
                Avatar(url: nil, nome: profilo.nome, lato: lato, colore: Color(hex: profilo.tinta))
            }
        }
        .frame(width: lato, height: lato)
        .overlay { anelli }
        .accessibilityLabel("Photo of \(profilo.nome)")
    }

    /// Bande attorno alla foto, dall'interno verso l'esterno: (colore, da quanti punti, spessore).
    @ViewBuilder private var anelli: some View {
        switch profilo.anello {
        case nil:
            // il bordo serve a staccare la foto dal banner; senza banner la foto sta sulla scheda e basta
            if profilo.banner != nil { banda(tinta.bordo, 5, 5) }
        case let anello? where anello.doppio:
            let colore = Color(hex: anello.colore)
            banda(tinta.bordo, 3, 3); banda(colore, 4.5, 1.5); banda(tinta.bordo, 7, 2.5); banda(colore, 8.5, 1.5)
        case let anello?:
            banda(tinta.bordo, 4, 4); banda(Color(hex: anello.colore), 6.5, 2.5)
        }
    }

    private func banda(_ colore: Color, _ fuori: CGFloat, _ spessore: CGFloat) -> some View {
        Circle().strokeBorder(colore, lineWidth: spessore).padding(-fuori)
    }
}

// MARK: - Nome

extension Profilo.CarattereNome {
    var nome: String {
        switch self {
        case .jakarta: "Jakarta"
        case .grotesk: "Grotesk"
        case .serif: "Serif"
        case .wide: "Wide"
        }
    }

    /// Il carattere alla misura di base del nome: ognuno un po' più grande o più piccolo perché sembrino alti uguali.
    func font(_ misura: CGFloat) -> Font {
        switch self {
        case .jakarta: .custom("PlusJakartaSans-ExtraBold", fixedSize: misura)
        case .grotesk: .custom("BricolageGrotesque-Bold", fixedSize: misura * 1.1)
        case .serif: .custom("InstrumentSerif-Regular", fixedSize: misura * 1.38)
        // Unbounded (OFL) e non SF Pro espanso: SF Pro non si può portare fuori da Apple, e chi guarda il profilo da
        // Windows deve vedere lo stesso nome. Misura presa dalla tavola del profilo (19 px contro 25 di Grotesk).
        case .wide: .custom("Unbounded-ExtraBold", fixedSize: misura * 0.84)
        }
    }

    func spaziatura(_ misura: CGFloat) -> CGFloat {
        switch self {
        case .jakarta: -0.02 * misura
        case .grotesk: -0.033 * misura * 1.1
        case .serif: -0.01 * misura * 1.38
        case .wide: -0.01 * misura
        }
    }
}

extension Profilo.EffettoNome {
    var nome: String {
        switch self {
        case .nessuno: "Plain"
        case .tinta: "Tint"
        case .sfumato: "Gradient"
        case .onda: "Wave"
        case .luccichio: "Shine"
        case .macchina: "Type"
        case .rilievo: "Offset"
        }
    }

    /// Quelli che si muovono: col movimento ridotto restano semplici.
    var siMuove: Bool { self == .onda || self == .luccichio || self == .macchina }
}

/// Il nome sul profilo col suo carattere e il suo effetto. Gli effetti che si muovono ripartono passandoci sopra.
struct NomeProfilo: View {
    let testo: String
    var effetto: Profilo.EffettoNome = .nessuno
    var carattere: Profilo.CarattereNome = .jakarta
    let tinta: TintaProfilo
    var misura: CGFloat = 22

    @Environment(\.effettiSpenti) private var spenti
    @State private var battute = Int.max
    @State private var onda: Double = 1
    @State private var lampo: CGFloat = -0.6
    @State private var giri = 0

    private var attivo: Profilo.EffettoNome { spenti && effetto.siMuove ? .nessuno : effetto }

    var body: some View {
        contenuto
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .contentShape(.rect)
            .onHover { dentro in if dentro { riparti() } }
            .onAppear { riparti() }
            .onChange(of: effetto) { riparti() }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(testo)
    }

    @ViewBuilder private var contenuto: some View {
        switch attivo {
        case .nessuno:
            scritta.foregroundStyle(Tema.inchiostro)
        case .tinta:
            scritta.foregroundStyle(tinta.nome)
        case .sfumato:
            scritta.foregroundStyle(LinearGradient(colors: tinta.sfumatoNome, startPoint: .leading, endPoint: .trailing))
        case .onda:
            scritta.foregroundStyle(Tema.inchiostro)
                .textRenderer(OndaTesto(fase: onda, altezza: misura * 0.2, quante: max(1, testo.count)))
        case .luccichio:
            scritta.foregroundStyle(LinearGradient(stops: [.init(color: Tema.inchiostro, location: 0),
                                                           .init(color: tinta.lampo, location: 0.5),
                                                           .init(color: Tema.inchiostro, location: 1)],
                                                   startPoint: UnitPoint(x: lampo - 0.4, y: 0.5), endPoint: UnitPoint(x: lampo + 0.4, y: 0.5)))
                .task(id: giri) {
                    // una passata lenta ogni sei secondi, poi ferma
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(6))
                        guard !Task.isCancelled else { return }
                        lampo = -0.6
                        withAnimation(.easeInOut(duration: 1.4)) { lampo = 1.6 }
                    }
                }
        case .macchina:
            // il nome intero tiene il posto e le lettere non ancora battute sono trasparenti: niente salti, e un nome
            // lungo si stringe tutto insieme
            Text(battuto).font(carattere.font(misura)).tracking(carattere.spaziatura(misura))
        case .rilievo:
            let passo = max(1.5, misura * 0.09)
            scritta.foregroundStyle(Tema.inchiostro)
                .background(alignment: .topLeading) {
                    scritta.foregroundStyle(tinta.rilievo).offset(x: passo, y: passo)
                }
        }
    }

    private var battuto: AttributedString {
        var testo = AttributedString(self.testo)
        testo.foregroundColor = Tema.inchiostro
        let fatte = min(battute, self.testo.count)
        if fatte < self.testo.count {
            let da = testo.index(testo.startIndex, offsetByCharacters: fatte)
            testo[da...].foregroundColor = .clear
        }
        return testo
    }

    private var scritta: Text {
        Text(testo).font(carattere.font(misura)).tracking(carattere.spaziatura(misura))
    }

    /// Fa ripartire l'effetto da capo: l'onda passa sulle lettere, la macchina riscrive, il lampo ripassa.
    private func riparti() {
        guard !spenti else { battute = .max; onda = 1; return }
        switch effetto {
        case .onda:
            onda = 0
            withAnimation(.linear(duration: 0.8 + Double(testo.count) * 0.055)) { onda = 1 }
        case .macchina:
            giri += 1
            let giro = giri
            battute = 0
            Task {
                for lettera in 1...max(1, testo.count) {
                    try? await Task.sleep(for: .milliseconds(80))
                    guard giro == giri else { return }
                    battute = lettera
                }
            }
        case .luccichio:
            lampo = -0.6
            withAnimation(.easeInOut(duration: 1.4)) { lampo = 1.6 }
        default:
            battute = .max
        }
    }
}

/// L'onda sulle lettere: ognuna sale e scende un attimo dopo quella prima, come un'onda sonora che passa.
/// Disegna le lettere vere del testo, quindi la spaziatura del carattere resta quella giusta.
struct OndaTesto: TextRenderer, Animatable {
    var fase: Double
    let altezza: CGFloat
    let quante: Int

    var animatableData: Double {
        get { fase }
        set { fase = newValue }
    }

    func draw(layout: Text.Layout, in contesto: inout GraphicsContext) {
        // il ritardo fra una lettera e l'altra si stringe nei nomi lunghi: a fine corsa sono tutte ferme
        let ritardo = min(0.07, 0.6 / Double(max(1, quante - 1)))
        let durata = 1 - ritardo * Double(max(0, quante - 1))
        var indice = 0
        for riga in layout {
            for pezzo in riga {
                for lettera in pezzo {
                    let p = (fase - ritardo * Double(indice)) / durata
                    var copia = contesto
                    copia.translateBy(x: 0, y: -altezza * Self.salto(p))
                    copia.draw(lettera)
                    indice += 1
                }
            }
        }
    }

    /// Su, poi un filo giù, poi ferma.
    private static func salto(_ p: Double) -> CGFloat {
        guard p > 0, p < 1 else { return 0 }
        let onda = sin(2 * .pi * p)
        return CGFloat(p < 0.5 ? onda : onda * 0.25)
    }
}

extension Profilo {
    /// Le tinte di partenza di una scheda senza tinte scelte: la prima coppia, «Dusk».
    static let tinteDiBase: [UInt32] = [0x6E7FD8, 0xD07AA8]

    /// Le due tinte con cui si disegna la scheda: quelle scelte; senza, il colore della persona con la sua vicina;
    /// senza nemmeno quello, la prima coppia. Scheda, foto ed editor partono tutti da qui.
    var tinteScheda: [UInt32] {
        if sfumatura.count >= 2 { return Array(sfumatura.prefix(2)) }
        guard let primo = sfumatura.first ?? accento else { return Self.tinteDiBase }
        var vicina = Oklch(hex: primo)
        vicina.h = (vicina.h + 28).truncatingRemainder(dividingBy: 360)
        return [primo, vicina.dentro(luce: 0.7, croma: 0.13).hex]
    }
}
