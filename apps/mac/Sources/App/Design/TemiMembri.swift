import AppKit
import SwiftUI

// I temi dei membri (tavola design/tavola-membri, scelta di carpa del 30 novembre): Gold, Shadow e Dither, uguali per il
// bordo della scheda del profilo e per l'anello della foto, scelti separati. In più l'aura «Raggi» dietro la coppa del
// primo posto del mese.
//
// Come lavorano, per non pesare (regole imparate su questo Mac):
// - niente sfumature coniche o radiali ridisegnate a ogni fotogramma: i colori stanno in immagini disegnate una volta
//   (`TelaTemi`) che ruotano con `rotationEffect`, cioè solo una trasformazione per la scheda video;
// - attorno alla foto (un cerchio) l'anello, la sua sfumatura morbida e l'alone sono già dentro l'immagine: ruotarla non
//   cambia la forma, quindi niente maschera; solo il bordo della scheda (un rettangolo arrotondato) ruota dentro una
//   maschera ferma ad anello, grande quanto la scheda e non di più;
// - nessuna sfocatura sopra una cosa che gira: l'alone dell'ombra è un'immagine sfumata fatta una volta per misura;
// - il retino si disegna una volta per misura in un `Canvas`, e «respira» solo con l'opacità;
// - tutto fermo con «Reduce motion» del sistema o con «Reduce profile effects» dell'app (`effettiSpenti`), e quando la
//   finestra non è attiva (`scenePhase`);
// - le immagini si fanno sul thread principale la prima volta che servono (le ruote già all'avvio, fuori da lì), con
//   chiavi che non cambiano a ogni punto di altezza della scheda e cache col tetto.

/// Uno dei tre temi dei membri. Il valore grezzo è quello del server (`plate.style`, `avatar_ring.style`).
enum TemaMembro: String, CaseIterable, Hashable {
    case oro = "gold", ombra = "shadow", retino = "dither"

    var nome: String {
        switch self {
        case .oro: "Gold"
        case .ombra: "Shadow"
        case .retino: "Dither"
        }
    }
}

/// Le parole dei bonus dei membri e dove si diventa membri.
enum TestiMembri {
    /// La risposta a una scelta riservata senza il diritto (il 403 `members_only` del server).
    static let soloMembri = "That's for members. Support Wavo on Buy Me a Coffee to unlock it."
    /// La pagina di Buy Me a Coffee dove si diventa membri (qualsiasi livello).
    static let pagina = URL(string: "https://buymeacoffee.com/charstudio")!
}

// MARK: - Il giro

/// Fa girare piano una vista attorno al suo centro, all'infinito, con un'animazione sola. Ferma con il movimento ridotto.
/// Solo nelle prove, `PROVA_GIRO=<gradi>` la tiene ferma a quell'angolo (per le catture).
private struct Gira: ViewModifier {
    /// Secondi per un giro intero.
    let periodo: Double
    var inverso = false

    @Environment(\.effettiSpenti) private var effettiSpenti
    @Environment(\.accessibilityReduceMotion) private var movimentoRidotto
    @Environment(\.scenePhase) private var fase
    @State private var girato = false

    private static let fisso = Prova.valore("PROVA_GIRO").flatMap(Double.init)
    /// Fermo col movimento ridotto del sistema anche dove nessuno ha messo `effettiSpenti` (un foglio aperto da solo), e
    /// quando la finestra non è attiva (coperta, ridotta, l'app dietro): un giro che nessuno guarda costa lo stesso.
    private var spenti: Bool { effettiSpenti || movimentoRidotto || fase != .active }

    func body(content: Content) -> some View {
        content
            .rotationEffect(.degrees(Self.fisso.map { inverso ? -$0 : $0 } ?? (girato ? (inverso ? -360 : 360) : 0)))
            .onAppear(perform: avvia)
            .onChange(of: spenti) { avvia() }
    }

    private func avvia() {
        var ferma = Transaction()
        ferma.disablesAnimations = true
        withTransaction(ferma) { girato = false }
        guard !spenti, Self.fisso == nil else { return }
        withAnimation(.linear(duration: periodo).repeatForever(autoreverses: false)) { girato = true }
    }
}

extension View {
    fileprivate func gira(_ periodo: Double, inverso: Bool = false) -> some View {
        modifier(Gira(periodo: periodo, inverso: inverso))
    }
}

/// Il respiro del retino: due opacità che si scambiano piano. Ferme col movimento ridotto.
private struct Respiro: ViewModifier {
    let da: Double
    let a: Double
    var ritardo = false

    @Environment(\.effettiSpenti) private var effettiSpenti
    @Environment(\.accessibilityReduceMotion) private var movimentoRidotto
    @Environment(\.scenePhase) private var fase
    @State private var su = false

    /// Fermo anche a finestra non attiva, come il giro.
    private var spenti: Bool { effettiSpenti || movimentoRidotto || fase != .active }

    func body(content: Content) -> some View {
        content
            .opacity(spenti ? a : (su != ritardo ? a : da))
            .onAppear(perform: avvia)
            .onChange(of: spenti) { avvia() }
    }

    private func avvia() {
        var ferma = Transaction()
        ferma.disablesAnimations = true
        withTransaction(ferma) { su = false }
        guard !spenti, Prova.valore("PROVA_GIRO") == nil else { return }
        withAnimation(.easeInOut(duration: 3.2).repeatForever(autoreverses: true)) { su = true }
    }
}

// MARK: - Le immagini, disegnate una volta

/// I colori dei temi e le immagini che ruotano. Le fermate sono quelle della tavola (`tavola.css`).
@MainActor
enum TelaTemi {
    typealias Fermata = (posto: Double, colore: UInt32)

    nonisolated static let oro: [Fermata] = [(0, 0x8A6418), (0.12, 0xE9C66A), (0.18, 0xFFF3C4), (0.24, 0xE9C66A), (0.40, 0xA9801F),
                                 (0.60, 0xF2CF74), (0.75, 0x8A6418), (0.88, 0xD9B24E), (1, 0x8A6418)]
    nonisolated static let ombraAura: [Fermata] = [(0, 0x000000), (0.18, 0x6D28D9), (0.34, 0x0B0414), (0.52, 0xA855F7), (0.68, 0x000000),
                                       (0.84, 0x4C1D95), (1, 0x000000)]
    nonisolated static let ombraFilo: [Fermata] = [(0, 0x0B0414), (0.25, 0x8B5CF6), (0.5, 0x0B0414), (0.75, 0x6D28D9), (1, 0x0B0414)]
    static let ombraAnelloAura: [Fermata] = [(0, 0x000000), (0.25, 0x7C3AED), (0.5, 0x0B0414), (0.75, 0xA855F7), (1, 0x000000)]
    static let ombraAnelloFilo: [Fermata] = [(0, 0x0B0414), (0.25, 0xA78BFA), (0.5, 0x0B0414), (0.75, 0x7C3AED), (1, 0x0B0414)]
    /// Il rosso fragola dell'app, quello del retino.
    static let fragola: UInt32 = 0xF71735

    /// Il colore di una sfumatura conica al punto `t` (da 0 a 1 lungo il giro).
    nonisolated static func colore(_ fermate: [Fermata], _ t: Double) -> (Double, Double, Double) {
        func canali(_ hex: UInt32) -> (Double, Double, Double) {
            (Double((hex >> 16) & 0xFF) / 255, Double((hex >> 8) & 0xFF) / 255, Double(hex & 0xFF) / 255)
        }
        let x = t - floor(t)
        var prima = fermate[0]
        for dopo in fermate.dropFirst() {
            if x <= dopo.posto {
                let tratto = max(0.0001, dopo.posto - prima.posto)
                let k = (x - prima.posto) / tratto
                let a = canali(prima.colore), b = canali(dopo.colore)
                return (a.0 + (b.0 - a.0) * k, a.1 + (b.1 - a.1) * k, a.2 + (b.2 - a.2) * k)
            }
            prima = dopo
        }
        return canali(fermate.last!.colore)
    }

    /// Un'immagine fatta pixel per pixel: `pixel(x, y)` dà colore e opacità (da 0 a 1) al centro di ogni pixel.
    nonisolated static func dipingi(larghezza: Int, altezza: Int, _ pixel: (Double, Double) -> (Double, Double, Double, Double)) -> CGImage? {
        var dati = [UInt8](repeating: 0, count: larghezza * altezza * 4)
        for y in 0..<altezza {
            for x in 0..<larghezza {
                let (r, g, b, a) = pixel(Double(x) + 0.5, Double(y) + 0.5)
                guard a > 0.001 else { continue }
                let i = (y * larghezza + x) * 4
                let alfa = min(1, a)
                // premoltiplicati, come li vuole il contesto
                dati[i] = UInt8(min(255, r * alfa * 255).rounded())
                dati[i + 1] = UInt8(min(255, g * alfa * 255).rounded())
                dati[i + 2] = UInt8(min(255, b * alfa * 255).rounded())
                dati[i + 3] = UInt8((alfa * 255).rounded())
            }
        }
        let spazio = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let contesto = CGContext(data: &dati, width: larghezza, height: altezza, bitsPerComponent: 8, bytesPerRow: larghezza * 4,
                                       space: spazio, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        return contesto.makeImage()
    }

    /// Una ruota: un quadrato con la sfumatura conica che parte dall'alto e gira in senso orario. Liscia, quindi una
    /// misura piccola basta anche ingrandita: si vede solo il suo bordo, dentro la maschera del bordo della scheda.
    nonisolated static func ruota(_ fermate: [Fermata], lato: Int = 384) -> CGImage? {
        let centro = Double(lato) / 2
        return dipingi(larghezza: lato, altezza: lato) { x, y in
            let angolo = atan2(x - centro, centro - y) / (2 * .pi)
            let (r, g, b) = colore(fermate, angolo)
            return (r, g, b, 1)
        }
    }

    /// Le tre ruote, fatte una volta: da `preparaRuote` all'avvio, o qui la prima volta che servono se non sono pronte.
    private static var ruote: [String: CGImage] = [:]
    private static let fermateRuote: [(String, [Fermata])] = [("oro", oro), ("ombraAura", ombraAura), ("ombraFilo", ombraFilo)]

    private static func ruotaFatta(_ nome: String, _ fermate: [Fermata]) -> CGImage? {
        if let fatta = ruote[nome] { return fatta }
        let fatta = ruota(fermate)
        ruote[nome] = fatta
        return fatta
    }

    static var ruotaOro: CGImage? { ruotaFatta("oro", oro) }
    static var ruotaOmbraAura: CGImage? { ruotaFatta("ombraAura", ombraAura) }
    static var ruotaOmbraFilo: CGImage? { ruotaFatta("ombraFilo", ombraFilo) }

    /// Le ruote non cambiano più dopo fatte: passano dal lavoro di sfondo al thread principale senza rischi.
    private struct Ruote: @unchecked Sendable { let fatte: [(String, CGImage?)] }

    /// Disegna le tre ruote fuori dal thread principale, all'avvio: la prima scheda con un bordo non le aspetta. Se una
    /// scheda arriva prima se la fa da sé, e quella di sfondo non la sostituisce.
    static func preparaRuote() {
        guard ruote.isEmpty else { return }
        let elenco = fermateRuote
        Task.detached(priority: .utility) {
            let pronte = Ruote(fatte: elenco.map { ($0.0, ruota($0.1)) })
            await MainActor.run {
                for (nome, immagine) in pronte.fatte where ruote[nome] == nil { ruote[nome] = immagine }
            }
        }
    }

    private static var anelli: [String: CGImage] = [:]

    /// Un anello attorno a una foto di `lato` punti, con i colori del giro già dentro: `profilo(r)` dice l'opacità a
    /// `r` punti dal centro. L'immagine è quadrata, lato `tela` punti, alla scala dello schermo.
    static func anello(_ chiave: String, lato: CGFloat, tela: CGFloat, scala: CGFloat, fermate: [Fermata],
                       profilo: (Double) -> Double) -> CGImage? {
        let nome = "\(chiave)-\(lato)-\(tela)-\(scala)"
        if let fatto = anelli[nome] { return fatto }
        let px = Int((tela * scala).rounded())
        let centro = Double(px) / 2
        let fatto = dipingi(larghezza: px, altezza: px) { x, y in
            let dx = x - centro, dy = centro - y
            let r = (dx * dx + dy * dy).squareRoot() / Double(scala)
            let a = profilo(r)
            guard a > 0.001 else { return (0, 0, 0, 0) }
            let (rr, gg, bb) = colore(fermate, atan2(dx, dy) / (2 * .pi))
            return (rr, gg, bb, a)
        }
        // un tetto, come per gli aloni: le misure sono poche (la foto della scheda), ma la scala cambia fra gli schermi
        if anelli.count >= 12 { anelli.removeAll() }
        anelli[nome] = fatto
        return fatto
    }

    /// La parte di un pixel che cade dentro la fascia da `dentro` a `fuori` (in punti dal centro): bordi morbidi di un pixel.
    static func fascia(_ r: Double, _ dentro: Double, _ fuori: Double, scala: Double) -> Double {
        min(1, max(0, (r - dentro) * scala + 0.5)) * min(1, max(0, (fuori - r) * scala + 0.5))
    }

    private static var aloni: [String: CGImage] = [:]

    /// Quanto è alto, dall'alto e dal basso, il pezzo dell'alone che cambia con gli angoli (margine, raggio, la scheda
    /// allargata di 6 punti e la sfumatura dell'ombra, che arriva a circa 30): fra i due, ogni riga dell'immagine è uguale
    /// alle altre e si può stirare in altezza senza deformare niente (`resizable(capInsets:)`).
    static func bordoAlone(raggio: CGFloat, margine: CGFloat) -> CGFloat { (margine + raggio + 6 + 30).rounded(.up) }

    /// L'altezza per cui si disegna l'alone: quella della scheda arrotondata in su a passi di 32 punti. Scrivere la bio
    /// cambia l'altezza della scheda di qualche punto alla volta: così non nasce un'immagine nuova a ogni riga; l'immagine
    /// poi si adatta all'altezza vera stirando solo il pezzo di mezzo. Una scheda così bassa che il pezzo di mezzo non ci
    /// starebbe usa l'altezza vera.
    static func altezzaAlone(_ altezza: CGFloat, raggio: CGFloat, margine: CGFloat) -> Int {
        let h = Int(altezza.rounded())
        guard CGFloat(h) + margine * 2 > bordoAlone(raggio: raggio, margine: margine) * 2 + 1 else { return h }
        return (h + 31) / 32 * 32
    }

    /// L'alone dell'ombra attorno alla scheda: bianco pieno dentro la scheda, poi sfuma fuori. Fa da maschera ferma alla
    /// ruota che gira; disegnato una volta per misura, a un punto per pixel (è tutto morbido, ingrandito non si vede).
    /// L'altezza è quella di `altezzaAlone`: chi lo disegna lo stira all'altezza vera con `bordoAlone` come margini fissi.
    static func alone(larghezza: CGFloat, altezza: CGFloat, raggio: CGFloat, margine: CGFloat) -> CGImage? {
        let w = Int(larghezza.rounded()), h = altezzaAlone(altezza, raggio: raggio, margine: margine)
        let nome = "\(w)x\(h)-\(raggio)-\(margine)"
        if let fatto = aloni[nome] { return fatto }
        let tela = CGSize(width: CGFloat(w) + margine * 2, height: CGFloat(h) + margine * 2)
        let spazio = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let contesto = CGContext(data: nil, width: Int(tela.width), height: Int(tela.height), bitsPerComponent: 8, bytesPerRow: 0,
                                       space: spazio, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // la scheda allargata di 6 punti, con un'ombra larga: come l'aura della tavola (14 punti fuori, sfocata di 16)
        let scheda = CGRect(x: margine - 6, y: margine - 6, width: CGFloat(w) + 12, height: CGFloat(h) + 12)
        contesto.setShadow(offset: .zero, blur: 20, color: CGColor(gray: 1, alpha: 1))
        contesto.addPath(CGPath(roundedRect: scheda, cornerWidth: raggio + 6, cornerHeight: raggio + 6, transform: nil))
        contesto.setFillColor(CGColor(gray: 1, alpha: 1))
        contesto.fillPath()
        let fatto = contesto.makeImage()
        if let fatto {
            if aloni.count > 12 { aloni.removeAll() }
            aloni[nome] = fatto
        }
        return fatto
    }
}

// MARK: - Il bordo della scheda

/// Il bordo della scheda del profilo in uno dei tre temi. Sta dietro alla scheda (`background`) e si disegna tutto fuori
/// dal suo bordo; la scheda ha raggio `raggio`.
///
/// Misure, dalla tavola: Gold è un filo d'oro di 3 punti fuori dalla scheda, con la luce che fa un giro in 9 secondi, più
/// un filo chiaro di 1 punto dentro (`BordoSchedaSopra`). Shadow è un'aura nera e viola fino a circa 30 punti fuori,
/// che gira in 8 secondi, più un filo viola di 2 punti che gira al contrario. Dither è un filo fragola di 1,5 punti e
/// fuori i punti fragola, quadrati di 2 punti, che si diradano in 12 punti e respirano in 3,2 secondi.
struct BordoScheda: View {
    let tema: TemaMembro
    var raggio: CGFloat = 22

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let diagonale = (w * w + h * h).squareRoot()
            ZStack {
                switch tema {
                case .oro:
                    giro(TelaTemi.ruotaOro, diagonale + 12, periodo: 9)
                        .mask {
                            RoundedRectangle(cornerRadius: raggio + 3, style: .continuous)
                                .strokeBorder(lineWidth: 3)
                                .frame(width: w + 6, height: h + 6)
                        }
                case .ombra:
                    let margine: CGFloat = 40
                    if let alone = TelaTemi.alone(larghezza: w, altezza: h, raggio: raggio, margine: margine) {
                        // disegnato per un'altezza arrotondata: si stira solo fra gli angoli, che restano com'erano
                        let fisso = TelaTemi.bordoAlone(raggio: raggio, margine: margine)
                        giro(TelaTemi.ruotaOmbraAura, diagonale + margine * 2, periodo: 8)
                            .mask {
                                Image(decorative: alone, scale: 1)
                                    .resizable(capInsets: EdgeInsets(top: fisso, leading: 0, bottom: fisso, trailing: 0), resizingMode: .stretch)
                                    .frame(width: w + margine * 2, height: h + margine * 2)
                            }
                            .opacity(0.95)
                    }
                    giro(TelaTemi.ruotaOmbraFilo, diagonale + 8, periodo: 8, inverso: true)
                        .mask {
                            RoundedRectangle(cornerRadius: raggio + 2, style: .continuous)
                                .strokeBorder(lineWidth: 2)
                                .frame(width: w + 4, height: h + 4)
                        }
                case .retino:
                    RetinoBordo(forma: .scheda(raggio: raggio), dentro: 0, fuori: 6)
                        .frame(width: w + 24, height: h + 24)
                        .modifier(Respiro(da: 0.55, a: 1))
                    RetinoBordo(forma: .scheda(raggio: raggio), dentro: 6, fuori: 12)
                        .frame(width: w + 24, height: h + 24)
                        .modifier(Respiro(da: 0.4, a: 0.85, ritardo: true))
                    RoundedRectangle(cornerRadius: raggio + 1.5, style: .continuous)
                        .strokeBorder(Color(hex: TelaTemi.fragola), lineWidth: 1.5)
                        .frame(width: w + 3, height: h + 3)
                }
            }
            .frame(width: w, height: h)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Una ruota grande quanto serve, che gira attorno al centro della scheda.
    @ViewBuilder private func giro(_ ruota: CGImage?, _ lato: CGFloat, periodo: Double, inverso: Bool = false) -> some View {
        if let ruota {
            Image(decorative: ruota, scale: 1)
                .resizable()
                .interpolation(.medium)
                .frame(width: lato, height: lato)
                .gira(periodo, inverso: inverso)
        }
    }
}

/// Quello che il bordo mette sopra la scheda: per Gold un filo chiaro di 1 punto appena dentro il bordo.
struct BordoSchedaSopra: View {
    let tema: TemaMembro
    var raggio: CGFloat = 22

    var body: some View {
        if tema == .oro {
            RoundedRectangle(cornerRadius: raggio, style: .continuous)
                .strokeBorder(Color(hex: 0xFFECB4, alfa: 0.22), lineWidth: 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

// MARK: - Il retino

/// Il retino fragola: quadrati di 2 punti su una griglia di 2, accesi secondo una matrice di Bayer 4x4 e sempre più radi
/// lontano dal bordo, a pixel netti. Si disegna una volta per misura; si muove solo l'opacità (`Respiro`).
/// `dentro` e `fuori` sono i punti dal bordo della forma fra cui disegnare.
struct RetinoBordo: View {
    enum Forma: Hashable {
        /// Il bordo di una scheda col suo raggio: la vista è grande quanto la scheda e il retino sta fuori.
        case scheda(raggio: CGFloat)
        /// Un cerchio di quel raggio al centro della vista.
        case cerchio(raggio: CGFloat)
    }

    let forma: Forma
    let dentro: CGFloat
    let fuori: CGFloat
    /// Quanto è largo tutto il retino: la densità va da piena a zero in questa distanza.
    var ampiezza: CGFloat = 12

    private static let bayer: [Double] = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5].map { ($0 + 0.5) / 16 }

    var body: some View {
        Canvas { contesto, misura in
            var punti = Path()
            let cella: CGFloat = 2
            switch forma {
            case .scheda(let raggio):
                // la vista è più grande della scheda di `ampiezza` punti per lato: la scheda sta al centro
                let m = ampiezza
                let w = misura.width - 2 * m, h = misura.height - 2 * m
                let colonne = Int((misura.width / cella).rounded(.up)), righe = Int((misura.height / cella).rounded(.up))
                for riga in 0..<righe {
                    let y = CGFloat(riga) * cella
                    // le righe che toccano i bordi alto e basso, angoli compresi: lì si guardano tutte le colonne
                    let suFascia = y < m + raggio || y > m + h - raggio - cella
                    for colonna in 0..<colonne {
                        let x = CGFloat(colonna) * cella
                        // nelle altre righe la scheda copre tutto fra i due lati: si salta
                        if !suFascia, x >= m, x <= m + w - cella { continue }
                        let d = Self.distanza(x - m + cella / 2, y - m + cella / 2, w, h, raggio)
                        if accesa(d, riga, colonna) { punti.addRect(CGRect(x: x, y: y, width: cella, height: cella)) }
                    }
                }
            case .cerchio(let raggio):
                let centro = CGPoint(x: misura.width / 2, y: misura.height / 2)
                let estensione = raggio + fuori
                let primo = Int(((centro.x - estensione) / cella).rounded(.down)), ultimo = Int(((centro.x + estensione) / cella).rounded(.up))
                let primaRiga = Int(((centro.y - estensione) / cella).rounded(.down)), ultimaRiga = Int(((centro.y + estensione) / cella).rounded(.up))
                for riga in primaRiga...ultimaRiga {
                    for colonna in primo...ultimo {
                        let x = CGFloat(colonna) * cella, y = CGFloat(riga) * cella
                        let dx = x + cella / 2 - centro.x, dy = y + cella / 2 - centro.y
                        let d = (dx * dx + dy * dy).squareRoot() - raggio
                        if accesa(d, riga, colonna) { punti.addRect(CGRect(x: x, y: y, width: cella, height: cella)) }
                    }
                }
            }
            contesto.fill(punti, with: .color(Color(hex: TelaTemi.fragola)))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Vero se la cella a `d` punti dal bordo è accesa: dentro la fascia, e la densità a quella distanza supera la soglia
    /// della matrice. La densità parte da 0,6 sul bordo (quasi una scacchiera) e scende a zero a `ampiezza` punti.
    private func accesa(_ d: CGFloat, _ riga: Int, _ colonna: Int) -> Bool {
        guard d >= dentro, d < fuori else { return false }
        let t = Double(min(1, max(0, d / ampiezza)))
        let densita = 0.6 * pow(1 - t, 1.5)
        let soglia = Self.bayer[(abs(riga) % 4) * 4 + abs(colonna) % 4]
        return densita > soglia
    }

    /// La distanza di un punto dal bordo di un rettangolo arrotondato (positiva fuori), in punti.
    static func distanza(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ raggio: CGFloat) -> CGFloat {
        let px = abs(x - w / 2), py = abs(y - h / 2)
        let qx = px - (w / 2 - raggio), qy = py - (h / 2 - raggio)
        let fuori = (max(qx, 0) * max(qx, 0) + max(qy, 0) * max(qy, 0)).squareRoot()
        return fuori + min(max(qx, qy), 0) - raggio
    }
}

// MARK: - L'anello della foto

/// L'anello della foto in uno dei tre temi, attorno a una foto di `lato` punti. Il bordo del colore della scheda fra foto
/// e anello lo disegna `FotoProfilo` (4 punti); qui c'è il resto, già fuori da quel bordo.
///
/// Misure: Gold è un filo d'oro di 3 punti (da 4 a 7 punti fuori dalla foto) che gira in 6 secondi. Shadow è un'aura
/// nera e viola che sfuma fino a 16 punti fuori, in 5 secondi, più un filo viola di 1,5 punti che gira al contrario.
/// Dither sono i punti fragola da 4 a 14 punti fuori, densi vicino alla foto, che respirano in 3,2 secondi.
struct AnelloTema: View {
    let tema: TemaMembro
    var lato: CGFloat = 88

    @Environment(\.displayScale) private var scala

    var body: some View {
        let r = Double(lato / 2)
        ZStack {
            switch tema {
            case .oro:
                giro("oro", tela: lato + 18, fermate: TelaTemi.oro, periodo: 6) { TelaTemi.fascia($0, r + 4, r + 7, scala: Double(scala)) }
            case .ombra:
                giro("ombra-aura", tela: lato + 40, fermate: TelaTemi.ombraAnelloAura, periodo: 5) { d in
                    // da dentro il bordo (coperto) a 16 punti fuori, più forte appena fuori dal bordo
                    let x = d - (r + 4.5)
                    if x < 0 { return 0.95 * min(1, max(0, (x + 1.5) / 1.5)) }
                    return 0.95 * exp(-(x / 6.5) * (x / 6.5))
                }
                giro("ombra-filo", tela: lato + 14, fermate: TelaTemi.ombraAnelloFilo, periodo: 5, inverso: true) {
                    TelaTemi.fascia($0, r + 4, r + 5.5, scala: Double(scala))
                }
            case .retino:
                RetinoBordo(forma: .cerchio(raggio: lato / 2), dentro: 4, fuori: 9, ampiezza: 14)
                    .frame(width: lato + 32, height: lato + 32)
                    .modifier(Respiro(da: 0.55, a: 1))
                RetinoBordo(forma: .cerchio(raggio: lato / 2), dentro: 9, fuori: 14, ampiezza: 14)
                    .frame(width: lato + 32, height: lato + 32)
                    .modifier(Respiro(da: 0.4, a: 0.85, ritardo: true))
            }
        }
        .frame(width: lato, height: lato)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func giro(_ chiave: String, tela: CGFloat, fermate: [TelaTemi.Fermata], periodo: Double, inverso: Bool = false,
                      profilo: (Double) -> Double) -> some View {
        if let immagine = TelaTemi.anello(chiave, lato: lato, tela: tela, scala: scala, fermate: fermate, profilo: profilo) {
            Image(decorative: immagine, scale: scala)
                .frame(width: tela, height: tela)
                .gira(periodo, inverso: inverso)
        }
    }
}

// MARK: - I campioni del foglio

/// Il tondo di 14 punti che rappresenta un tema nelle scelte del foglio. Fermo, disegnato una volta.
struct CampioneTema: View {
    let tema: TemaMembro

    var body: some View {
        Group {
            switch tema {
            case .oro:
                Circle().fill(AngularGradient(colors: [0x8A6418, 0xFFF3C4, 0xA9801F, 0xF2CF74, 0x8A6418].map { Color(hex: $0) }, center: .center))
            case .ombra:
                Circle().fill(AngularGradient(colors: [0x000000, 0x7C3AED, 0x0B0414, 0xA855F7, 0x000000].map { Color(hex: $0) }, center: .center))
            case .retino:
                Canvas { contesto, misura in
                    var punti = Path()
                    var y: CGFloat = 0
                    var riga = 0
                    while y < misura.height {
                        var x: CGFloat = riga % 2 == 0 ? 0 : 1.5
                        while x < misura.width {
                            punti.addRect(CGRect(x: x, y: y, width: 1.5, height: 1.5))
                            x += 3
                        }
                        y += 1.5
                        riga += 1
                    }
                    contesto.clip(to: Path(ellipseIn: CGRect(origin: .zero, size: misura)))
                    contesto.fill(punti, with: .color(Color(hex: TelaTemi.fragola)))
                }
                .overlay { Circle().strokeBorder(Color(hex: TelaTemi.fragola), lineWidth: 1) }
            }
        }
        .frame(width: 14, height: 14)
        .accessibilityHidden(true)
    }
}

// MARK: - Raggi

/// L'aura «Raggi» del badge del primo posto del mese: un sole di 24 raggi sottili d'oro dietro la coppa, che gira piano
/// (un giro in 18 secondi), sempre. Piatto: i raggi sono una sola tinta (oro al 55%) e sfumano solo lungo la loro
/// lunghezza, da circa un quarto del lato fino al bordo della cella del badge, così non toccano i badge accanto.
/// È un'immagine disegnata una volta che ruota; col movimento ridotto resta ferma.
struct RaggiCoppa: View {
    var lato: CGFloat = 22

    @Environment(\.displayScale) private var scala

    var body: some View {
        let tela = lato * 1.28
        if let immagine = Self.immagine(lato: lato, tela: tela, scala: scala) {
            Image(decorative: immagine, scale: scala)
                .frame(width: tela, height: tela)
                .gira(18)
                .frame(width: lato, height: lato)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    @MainActor private static var fatte: [String: CGImage] = [:]

    @MainActor static func immagine(lato: CGFloat, tela: CGFloat, scala: CGFloat) -> CGImage? {
        let nome = "\(lato)-\(scala)"
        if let fatta = fatte[nome] { return fatta }
        let px = Int((tela * scala).rounded())
        let centro = Double(px) / 2
        let mezzo = Double(tela / 2)
        let fatta = TelaTemi.dipingi(larghezza: px, altezza: px) { x, y in
            let dx = x - centro, dy = centro - y
            let r = (dx * dx + dy * dy).squareRoot() / Double(scala)
            // lungo il raggio: entra fra il 30% e il 46% del mezzo lato della tela, esce dal 72% al 98%
            let k = r / mezzo
            let lungo = min(1, max(0, (k - 0.30) / 0.16)) * min(1, max(0, (0.98 - k) / 0.26))
            guard lungo > 0 else { return (0, 0, 0, 0) }
            // di traverso: 24 raggi, ognuno largo 3 gradi su 15, con un pixel di bordo morbido
            let gradi = (atan2(dx, dy) * 180 / .pi + 360).truncatingRemainder(dividingBy: 15)
            let distanza = min(gradi, 15 - gradi) // dal centro del raggio, che sta a 0
            let largoPx = 1.5 * .pi / 180 * r * Double(scala)
            let fuoriPx = distanza * .pi / 180 * r * Double(scala)
            let traverso = min(1, max(0, largoPx - fuoriPx + 0.5))
            return (0xF2 / 255.0, 0xBE / 255.0, 0x3C / 255.0, 0.55 * lungo * traverso)
        }
        if let fatta { fatte[nome] = fatta }
        return fatta
    }
}
