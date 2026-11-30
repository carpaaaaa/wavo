import SwiftUI

// «Insegna», il tema Neon dei membri (tavola design/tavola-neon, scelta di carpa del 30 novembre, al posto di Dither):
// un tubo rosso a pezzi, come un'insegna, attorno alla scheda del profilo e attorno alla foto. Si accende dall'alto
// verso il basso, a specchio sui due lati, resta acceso, poi si spegne nello stesso verso fino a una brace, mai nero.
// Un giro dura 7 secondi. La decorazione della foto, con l'anello Neon, diventa la stessa linea accesa e si accende per
// ultima.
//
// Come lavora, per non pesare (le regole dei temi, vedi TemiMembri.swift):
// - ogni pezzo acceso è un'immagine fatta una volta, con il suo bagliore dentro: a ogni fotogramma cambia solo
//   l'opacità delle immagini, nessun disegno e nessuna sfocatura;
// - il bordo della scheda usa due immagini sole (un pezzo dritto, che si stira fra i due capi, e un angolo, girato a
//   specchio): scrivere la bio cambia l'altezza della scheda ma non fa nascere immagini nuove;
// - l'orologio è uno per tutti (`Insegna.fase`), così bordo, anello e figura stanno al passo; i fotogrammi si chiedono
//   solo mentre un pezzo si accende o si spegne (`OrarioInsegna`), nelle tenute niente;
// - fermo e tutto acceso con «Reduce motion», con «Reduce profile effects», a finestra non attiva e fuori dallo
//   schermo; quando riparte, riparte dentro la tenuta accesa, così non scatta di colpo sulla brace.

/// I colori, i tempi e l'orologio dell'insegna. Le misure vengono dalla tavola (`tavola.html`, `.pezzo` e `insegna`).
enum Insegna {
    /// Il tubo acceso, il rosso fragola del bagliore, l'anima chiara dentro il tubo e il tubo spento (la brace).
    static let rosso: UInt32 = 0xFF2D4A
    static let fragola: UInt32 = 0xF71735
    static let anima: UInt32 = 0xFFD9DE
    static let spento: UInt32 = 0x5A1421

    /// Un giro intero, in secondi.
    static let giro = 7.0
    /// Si accende nel primo 5% del giro, resta acceso fino al 66%, è di nuovo brace al 74%.
    static let accesoA = 0.05 * giro
    static let tieneFino = 0.66 * giro
    static let braceA = 0.74 * giro
    /// L'opacità dei pezzi accesi quando sono spenti: sopra al tubo spento resta una brace.
    static let brace = 0.12

    /// I ritardi dei pezzi, come sulla tavola: il bordo della scheda va in sette passi da 0,2 secondi, l'anello in
    /// quattro da 0,4, la figura dopo tutti.
    static let passoScheda = 0.2
    static let passoAnello = 0.4
    static let ritardoFigura = 1.4

    /// Solo nelle prove: `PROVA_INSEGNA_T=<secondi>` tiene l'insegna ferma a quel punto del giro (da 0 a 7), anche dove
    /// di solito sarebbe ferma e tutta accesa (per le catture).
    static let fisso: Double? = Prova.valore("PROVA_INSEGNA_T").flatMap(Double.init)

    /// L'opacità dei pezzi accesi al punto `t` del giro per un pezzo con quel ritardo. Prima del ritardo vale la brace.
    static func opacita(_ t: Double, ritardo: Double) -> Double {
        let x = resto(t - ritardo)
        if x < accesoA { return brace + (1 - brace) * morbido(x / accesoA) }
        if x < tieneFino { return 1 }
        if x < braceA { return 1 - (1 - brace) * morbido((x - tieneFino) / (braceA - tieneFino)) }
        return brace
    }

    /// Il resto positivo nel giro.
    static func resto(_ x: Double) -> Double {
        let r = x.truncatingRemainder(dividingBy: giro)
        return r < 0 ? r + giro : r
    }

    /// L'«ease-in-out» del CSS, cubic-bezier(0,42, 0, 0,58, 1): x da 0 a 1, risposta da 0 a 1.
    static func morbido(_ x: Double) -> Double {
        let x = min(1, max(0, x))
        func bx(_ s: Double) -> Double { 3 * (1 - s) * (1 - s) * s * 0.42 + 3 * (1 - s) * s * s * 0.58 + s * s * s }
        var basso = 0.0, alto = 1.0
        for _ in 0..<24 {
            let mezzo = (basso + alto) / 2
            if bx(mezzo) < x { basso = mezzo } else { alto = mezzo }
        }
        let s = (basso + alto) / 2
        return 3 * s * s - 2 * s * s * s
    }

    /// Le finestre del giro in cui un pezzo con quel ritardo cambia: [inizio, durata].
    static func finestre(_ ritardi: [Double]) -> [(Double, Double)] {
        ritardi.flatMap { [(resto($0), accesoA), (resto($0 + tieneFino), braceA - tieneFino)] }
    }

    /// Il punto del giro a quell'istante, con lo spostamento dell'orologio comune.
    static func fase(_ data: Date, spostamento: Double) -> Double {
        resto(data.timeIntervalSinceReferenceDate - spostamento)
    }
}

/// L'orologio comune: lo spostamento cambia solo quando un'insegna ferma riparte (vedi `riprendi`), per tutte insieme.
@MainActor @Observable
final class OrologioInsegna {
    static let comune = OrologioInsegna()

    private(set) var spostamento = 0.0
    @ObservationIgnored private var ultimaRipresa = -10.0

    /// Dove riparte il giro: dentro la tenuta accesa, dopo che tutti i pezzi (figura compresa) si sono accesi.
    private static let ripartenza = 1.8

    /// Un'insegna ferma (tutta accesa) riparte: se l'orologio comune adesso sta fuori dalla tenuta accesa, si sposta
    /// così che il giro riprenda da lì, e niente scatta sulla brace. Le parti che ripartono insieme (bordo, anello e
    /// figura, alla stessa ripresa della finestra) spostano l'orologio una volta sola.
    func riprendi() {
        let adesso = Date.timeIntervalSinceReferenceDate
        guard adesso - ultimaRipresa > 1 else { return }
        ultimaRipresa = adesso
        let t = Insegna.resto(adesso - spostamento)
        guard t < Self.ripartenza || t > Insegna.tieneFino - 0.1 else { return }
        spostamento = Insegna.resto(adesso - Self.ripartenza)
    }
}

/// I fotogrammi dell'insegna: uno ogni sessantesimo di secondo mentre un pezzo si accende o si spegne, e nelle tenute
/// un salto diretto all'inizio del prossimo cambio. Ferma, un fotogramma solo.
struct OrarioInsegna: TimelineSchedule {
    let ritardi: [Double]
    let spostamento: Double
    let fermo: Bool

    func entries(from inizio: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
        let finestre = Insegna.finestre(ritardi)
        let spostamento = spostamento
        var prossimo: Date? = inizio
        let fermo = fermo
        return AnyIterator {
            guard let adesso = prossimo else { return nil }
            prossimo = fermo ? nil : Self.dopo(adesso, finestre: finestre, spostamento: spostamento)
            return adesso
        }
    }

    /// Il fotogramma dopo `adesso`: fra un sessantesimo dentro un cambio (e la sua fine esatta), se no l'inizio del
    /// prossimo cambio.
    static func dopo(_ adesso: Date, finestre: [(Double, Double)], spostamento: Double) -> Date {
        let t = Insegna.fase(adesso, spostamento: spostamento)
        var salto = Insegna.giro
        for (inizio, durata) in finestre {
            let x = Insegna.resto(t - inizio)
            if x < durata - 0.0005 { return adesso.addingTimeInterval(max(0.001, min(1.0 / 60, durata - x))) }
            salto = min(salto, Insegna.giro - x)
        }
        return adesso.addingTimeInterval(max(0.001, salto))
    }
}

/// Il ritmo dell'insegna per una parte (bordo, anello o figura): dà al contenuto l'opacità dei pezzi accesi, una per
/// ogni ritardo. Fermo e tutto acceso (opacità 1) con il movimento ridotto, gli effetti ridotti, la finestra non attiva
/// o la parte fuori dallo schermo; con `PROVA_INSEGNA_T` fermo a quel punto del giro.
struct RitmoInsegna<Contenuto: View>: View {
    let ritardi: [Double]
    @ViewBuilder let contenuto: ([Double]) -> Contenuto

    @Environment(\.effettiSpenti) private var effettiSpenti
    @Environment(\.accessibilityReduceMotion) private var movimentoRidotto
    @Environment(\.scenePhase) private var fase
    @State private var visibile = true
    private let orologio = OrologioInsegna.comune

    private var fermo: Bool { effettiSpenti || movimentoRidotto || fase != .active || !visibile }

    var body: some View {
        Group {
            if let fisso = Insegna.fisso {
                contenuto(ritardi.map { Insegna.opacita(fisso, ritardo: $0) })
            } else {
                let spostamento = orologio.spostamento
                let fermo = fermo
                TimelineView(OrarioInsegna(ritardi: ritardi, spostamento: spostamento, fermo: fermo)) { tempo in
                    let t = Insegna.fase(tempo.date, spostamento: spostamento)
                    contenuto(ritardi.map { fermo ? 1 : Insegna.opacita(t, ritardo: $0) })
                }
            }
        }
        .onScrollVisibilityChange(threshold: 0.01) { visibile = $0 }
        .onChange(of: fermo) { if !fermo { orologio.riprendi() } }
    }
}

extension Path {
    /// Un arco come pezzo a sé, in senso orario sullo schermo: comincia con un salto al suo inizio, così non nasce una
    /// linea dal punto dove era arrivato il pezzo di prima (aggiungere un arco già fatto con `addPath` la disegnava).
    mutating func aggiungiArco(centro: CGPoint, raggio: CGFloat, da: Angle, a: Angle) {
        move(to: CGPoint(x: centro.x + raggio * CGFloat(cos(da.radians)), y: centro.y + raggio * CGFloat(sin(da.radians))))
        addArc(center: centro, radius: raggio, startAngle: da, endAngle: a, clockwise: false)
    }
}

// MARK: - Le immagini

/// Le immagini dei pezzi dell'insegna (e delle figure dei temi, in DecorazioniFoto.swift): fatte una volta per misura
/// e scala, in una cache loro col tetto. Si disegnano in punti, con l'asse y in giù come in SwiftUI.
@MainActor
enum TelaInsegna {
    private static var fatte: [String: CGImage] = [:]

    /// L'immagine con quella chiave, fatta la prima volta da `disegno`. `larghezza` e `altezza` in punti.
    static func immagine(_ chiave: String, larghezza: CGFloat, altezza: CGFloat, scala: CGFloat,
                         _ disegno: (CGContext) -> Void) -> CGImage? {
        let nome = "\(chiave)-\(larghezza)x\(altezza)@\(scala)"
        if let fatta = fatte[nome] { return fatta }
        let w = Int((larghezza * scala).rounded()), h = Int((altezza * scala).rounded())
        let spazio = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard w > 0, h > 0, let contesto = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: spazio,
                                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        contesto.translateBy(x: 0, y: CGFloat(h))
        contesto.scaleBy(x: scala, y: -scala)
        disegno(contesto)
        let fatta = contesto.makeImage()
        // un tetto largo: una scheda ne usa una decina, il foglio del profilo qualcuna in più cambiando figura e tema
        if fatte.count >= 96 { fatte.removeAll() }
        if let fatta { fatte[nome] = fatta }
        return fatta
    }

    static func colore(_ hex: UInt32, _ alfa: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alfa)
    }

    /// Un'ombra della catena: sfocatura e spostamento in punti.
    struct Ombra {
        var sfocatura: CGFloat
        var colore: CGColor
        var spostamento: CGSize = .zero
    }

    /// Disegna con una catena di ombre come il `filter: drop-shadow(a) drop-shadow(b) ...` del CSS: ogni ombra è fatta
    /// da tutto quello che c'è prima, ombre comprese. Le ombre di Core Graphics si misurano in pixel, non in punti.
    static func conOmbre(_ contesto: CGContext, _ ombre: [Ombra], scala: CGFloat, _ disegno: () -> Void) {
        guard let ultima = ombre.last else { disegno(); return }
        contesto.saveGState()
        contesto.setShadow(offset: CGSize(width: ultima.spostamento.width * scala, height: -ultima.spostamento.height * scala),
                           blur: ultima.sfocatura * scala, color: ultima.colore)
        contesto.beginTransparencyLayer(auxiliaryInfo: nil)
        conOmbre(contesto, Array(ombre.dropLast()), scala: scala, disegno)
        contesto.endTransparencyLayer()
        contesto.restoreGState()
    }

    /// Il bagliore del tubo acceso, dalla tavola (`.insegna-vivo`): stretto, medio e largo. `u` porta i pixel della
    /// tavola in punti (1 per la scheda, 0,88 per la foto, disegnata a 100 sulla tavola e a 88 nell'app).
    static func bagliore(_ u: CGFloat) -> [Ombra] {
        [Ombra(sfocatura: 1.2 * u, colore: colore(Insegna.rosso, 0.95)),
         Ombra(sfocatura: 6 * u, colore: colore(Insegna.fragola, 0.6)),
         Ombra(sfocatura: 18 * u, colore: colore(Insegna.fragola, 0.24))]
    }

    /// Un tratto di tubo: il rosso pieno e, se acceso, l'anima chiara larga il 36%.
    static func tubo(_ contesto: CGContext, _ forma: Path, larghezza: CGFloat, acceso: Bool) {
        contesto.setLineCap(.round)
        contesto.setLineJoin(.round)
        contesto.addPath(forma.cgPath)
        contesto.setStrokeColor(colore(acceso ? Insegna.rosso : Insegna.spento))
        contesto.setLineWidth(larghezza)
        contesto.strokePath()
        guard acceso else { return }
        contesto.addPath(forma.cgPath)
        contesto.setStrokeColor(colore(Insegna.anima))
        contesto.setLineWidth(larghezza * 0.36)
        contesto.strokePath()
    }
}

// MARK: - L'anello della foto

/// L'anello Neon attorno a una foto di `lato` punti: un tubo a 5,5 punti dal bordo della foto (la fascia da 4 a 7 dei
/// temi), largo 2,6, in otto pezzi da un ottavo di giro con 5,3 punti d'aria fra uno e l'altro. I pezzi si accendono a
/// coppie, a specchio, dall'alto: quattro passi da 0,4 secondi. Sotto, i pezzi spenti in un'immagine sola.
struct AnelloInsegna: View {
    var lato: CGFloat = 88

    @Environment(\.displayScale) private var scala

    /// Le misure della tavola sono per una foto di 100: qui per una di 88.
    private static let u: CGFloat = 0.88
    private static let distanza: CGFloat = 5.5
    private static let larghezza: CGFloat = 2.6
    /// Il passo di ognuno degli otto pezzi, dall'alto in senso orario.
    private static let passi = [0, 1, 2, 3, 3, 2, 1, 0]

    var body: some View {
        let tela = lato + 64
        // le immagini si prendono qui, fuori dal ritmo: a ogni fotogramma cambiano solo le opacità
        let accesi = (0..<4).map { immagine(passo: $0, tela: tela) }
        let scala = scala
        ZStack {
            if let spento = immagine(passo: nil, tela: tela) { Image(decorative: spento, scale: scala) }
            RitmoInsegna(ritardi: (0..<4).map { Double($0) * Insegna.passoAnello }) { opacita in
                ZStack {
                    ForEach(0..<4, id: \.self) { passo in
                        if let acceso = accesi[passo] {
                            Image(decorative: acceso, scale: scala).opacity(opacita[passo])
                        }
                    }
                }
            }
        }
        .frame(width: tela, height: tela)
    }

    /// I pezzi di un passo, accesi col loro bagliore; senza passo tutti gli otto spenti.
    private func immagine(passo: Int?, tela: CGFloat) -> CGImage? {
        let lato = lato
        return TelaInsegna.immagine("anello-\(passo.map(String.init) ?? "spento")-\(lato)", larghezza: tela, altezza: tela, scala: scala) { contesto in
            let centro = CGPoint(x: tela / 2, y: tela / 2)
            let raggio = lato / 2 + Self.distanza
            // l'aria fra due pezzi, come sulla tavola: 6 pixel più i due mezzi capi tondi
            let varco = 6 * Self.u + Self.larghezza
            let mezzoVarco = Double(varco / 2 / raggio)
            var pezzi = Path()
            for (i, p) in Self.passi.enumerated() where passo == nil || p == passo {
                let da = Double(i) * .pi / 4 + mezzoVarco, a = Double(i + 1) * .pi / 4 - mezzoVarco
                pezzi.aggiungiArco(centro: centro, raggio: raggio, da: .radians(da - .pi / 2), a: .radians(a - .pi / 2))
            }
            if passo == nil {
                TelaInsegna.tubo(contesto, pezzi, larghezza: Self.larghezza, acceso: false)
            } else {
                TelaInsegna.conOmbre(contesto, TelaInsegna.bagliore(Self.u), scala: scala) {
                    TelaInsegna.tubo(contesto, pezzi, larghezza: Self.larghezza, acceso: true)
                }
            }
        }
    }
}

// MARK: - Il bordo della scheda

/// Il bordo Neon della scheda del profilo. Sta SOPRA la scheda (`BordoSchedaSopra`), come sulla tavola: il tubo è
/// tutto fuori dal bordo, ma il suo bagliore entra appena nella scheda, e dentro il bordo c'è un filo di riflesso.
///
/// Misure, dalla tavola: un tubo largo 2,6 a 3 punti fuori dalla scheda (raggio 22 + 3), con 6 punti d'aria (più i capi
/// tondi) fra un pezzo e l'altro. I pezzi: le due metà in alto, i quattro angoli, i due lati in tre, le due metà in
/// basso; si accendono a specchio dall'alto in sette passi da 0,2 secondi.
struct BordoInsegna: View {
    var raggio: CGFloat = 22

    @Environment(\.displayScale) private var scala

    private static let fuori: CGFloat = 3
    private static let larghezza: CGFloat = 2.6
    private static let varco: CGFloat = 6 + larghezza
    /// Quanto spazio lascia attorno al tubo l'immagine di un pezzo acceso: il bagliore largo (sfocatura 18) arriva lì.
    private static let margine: CGFloat = 28
    /// Il pezzo dritto disegnato una volta: i capi (tubo tondo e bagliore) restano com'erano, il tratto di mezzo si
    /// stira alla lunghezza vera. Più corto di così, il pezzo si disegna alla sua misura.
    private static let dritto: CGFloat = 80
    private static let capo: CGFloat = margine + larghezza + 32

    /// Un pezzo del bordo: dritto (con la sua lunghezza e il punto di mezzo) o un angolo (col centro dell'angolo e da
    /// che parte sta), e il passo in cui si accende.
    struct Pezzo {
        enum Forma { case orizzontale(CGFloat), verticale(CGFloat), angolo(x: CGFloat, y: CGFloat) }
        var forma: Forma
        var centro: CGPoint
        var passo: Int
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let pezzi = Self.pezzi(w, h, raggio)
            // le immagini si prendono qui, fuori dal ritmo: a ogni fotogramma cambiano solo le opacità
            let immagini = pezzi.map(immagine)
            ZStack(alignment: .topLeading) {
                riflesso
                // i pezzi spenti: una forma sola, ferma
                Self.tracciato(pezzi, raggio + Self.fuori)
                    .stroke(Color(hex: Insegna.spento), style: StrokeStyle(lineWidth: Self.larghezza, lineCap: .round))
                RitmoInsegna(ritardi: (0..<7).map { Double($0) * Insegna.passoScheda }) { opacita in
                    ZStack(alignment: .topLeading) {
                        ForEach(pezzi.indices, id: \.self) { i in
                            if let fatta = immagini[i] { acceso(pezzi[i], fatta).opacity(opacita[pezzi[i].passo]) }
                        }
                    }
                    .frame(width: w, height: h, alignment: .topLeading)
                }
            }
            .frame(width: w, height: h, alignment: .topLeading)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Il riflesso del neon dentro la scheda (`.scheda[data-neon]::after`): un filo rosa al 14% sul bordo e un velo
    /// fragola che sfuma in una decina di punti. Fermo, a fasce concentriche (raggio interno = raggio meno la distanza).
    private var riflesso: some View {
        ZStack {
            RoundedRectangle(cornerRadius: raggio, style: .continuous)
                .strokeBorder(Color(hex: 0xFF6074, alfa: 0.14), lineWidth: 1)
            ForEach(Array([(0.0, 2.0, 0.075), (2, 2, 0.05), (4, 3, 0.032), (7, 4, 0.016)].enumerated()), id: \.offset) { _, fascia in
                let (dentro, spessore, alfa) = fascia
                RoundedRectangle(cornerRadius: max(0, raggio - CGFloat(dentro)), style: .continuous)
                    .strokeBorder(Color(hex: Insegna.fragola, alfa: alfa), lineWidth: CGFloat(spessore))
                    .padding(CGFloat(dentro))
            }
        }
    }

    /// I pezzi per una scheda larga `w` e alta `h`, nelle coordinate della scheda.
    static func pezzi(_ w: CGFloat, _ h: CGFloat, _ raggio: CGFloat) -> [Pezzo] {
        let o = fuori
        let mezzo = w / 2 - raggio          // mezzo lato dritto, in alto e in basso
        let lato = h - 2 * raggio           // il lato dritto, a destra e a sinistra
        var pezzi: [Pezzo] = []
        let lungo = mezzo - varco
        if lungo > 0 {
            for x in [w / 2 + mezzo / 2, w / 2 - mezzo / 2] {
                pezzi.append(Pezzo(forma: .orizzontale(lungo), centro: CGPoint(x: x, y: -o), passo: 0))
                pezzi.append(Pezzo(forma: .orizzontale(lungo), centro: CGPoint(x: x, y: h + o), passo: 6))
            }
        }
        let terzo = lato / 3 - varco
        if terzo > 0 {
            for i in 0..<3 {
                let y = raggio + (CGFloat(i) + 0.5) * lato / 3
                for x in [w + o, -o] { pezzi.append(Pezzo(forma: .verticale(terzo), centro: CGPoint(x: x, y: y), passo: 2 + i)) }
            }
        }
        pezzi.append(Pezzo(forma: .angolo(x: 1, y: 1), centro: CGPoint(x: w - raggio, y: raggio), passo: 1))
        pezzi.append(Pezzo(forma: .angolo(x: -1, y: 1), centro: CGPoint(x: raggio, y: raggio), passo: 1))
        pezzi.append(Pezzo(forma: .angolo(x: 1, y: -1), centro: CGPoint(x: w - raggio, y: h - raggio), passo: 5))
        pezzi.append(Pezzo(forma: .angolo(x: -1, y: -1), centro: CGPoint(x: raggio, y: h - raggio), passo: 5))
        return pezzi
    }

    /// Tutti i pezzi come linee (per il tubo spento). `r` è il raggio del tubo negli angoli.
    static func tracciato(_ pezzi: [Pezzo], _ r: CGFloat) -> Path {
        var forma = Path()
        let mezzoVarco = Double(varco / 2 / r) * 180 / .pi
        for pezzo in pezzi {
            let c = pezzo.centro
            switch pezzo.forma {
            case .orizzontale(let l):
                forma.move(to: CGPoint(x: c.x - l / 2, y: c.y)); forma.addLine(to: CGPoint(x: c.x + l / 2, y: c.y))
            case .verticale(let l):
                forma.move(to: CGPoint(x: c.x, y: c.y - l / 2)); forma.addLine(to: CGPoint(x: c.x, y: c.y + l / 2))
            case .angolo(let sx, let sy):
                // da che parte: destra in alto da -90 a 0 gradi, e gli altri a specchio
                let base: Double = switch (sx > 0, sy > 0) {
                case (true, true): -90
                case (true, false): 0
                case (false, false): 90
                case (false, true): 180
                }
                forma.aggiungiArco(centro: c, raggio: r, da: .degrees(base + mezzoVarco), a: .degrees(base + 90 - mezzoVarco))
            }
        }
        return forma
    }

    /// L'immagine accesa di un pezzo: il pezzo dritto (più corto di `dritto`, alla sua misura) o l'angolo.
    private func immagine(_ pezzo: Pezzo) -> CGImage? {
        switch pezzo.forma {
        case .orizzontale(let l): dritto(lunghezza: min(l, Self.dritto), verticale: false)
        case .verticale(let l): dritto(lunghezza: min(l, Self.dritto), verticale: true)
        case .angolo: angolo(raggio + Self.fuori)
        }
    }

    /// Un pezzo acceso al suo posto: l'immagine del pezzo dritto stirata, o quella dell'angolo girata a specchio.
    @ViewBuilder private func acceso(_ pezzo: Pezzo, _ immagine: CGImage) -> some View {
        let m = Self.margine, wTubo = Self.larghezza
        switch pezzo.forma {
        case .orizzontale(let l), .verticale(let l):
            let verticale = if case .verticale = pezzo.forma { true } else { false }
            let lungo = l + wTubo + 2 * m, largo = wTubo + 2 * m
            let capo = l < Self.dritto ? 0 : Self.capo
            Image(decorative: immagine, scale: scala)
                .resizable(capInsets: verticale ? EdgeInsets(top: capo, leading: 0, bottom: capo, trailing: 0)
                                                : EdgeInsets(top: 0, leading: capo, bottom: 0, trailing: capo), resizingMode: .stretch)
                .frame(width: verticale ? largo : lungo, height: verticale ? lungo : largo)
                .position(pezzo.centro)
        case .angolo(let sx, let sy):
            let r = raggio + Self.fuori
            let lato = r + wTubo / 2 + 2 * m
            // nell'immagine il centro dell'angolo sta a (m, r + w/2 + m); a specchio dall'altra parte
            let dx = (lato / 2 - m) * sx, dy = (lato / 2 - (r + wTubo / 2 + m)) * sy
            Image(decorative: immagine, scale: scala)
                .scaleEffect(x: sx, y: sy)
                .frame(width: lato, height: lato)
                .position(x: pezzo.centro.x + dx, y: pezzo.centro.y + dy)
        }
    }

    /// Il pezzo dritto acceso, lungo `lunghezza` (il tratto, senza i capi tondi), col bagliore attorno.
    private func dritto(lunghezza: CGFloat, verticale: Bool) -> CGImage? {
        let m = Self.margine, wTubo = Self.larghezza
        let lungo = lunghezza + wTubo + 2 * m, largo = wTubo + 2 * m
        let chiave = "scheda-dritto-\(verticale ? "v" : "o")-\((lunghezza * 2).rounded() / 2)"
        return TelaInsegna.immagine(chiave, larghezza: verticale ? largo : lungo, altezza: verticale ? lungo : largo, scala: scala) { contesto in
            let da = m + wTubo / 2, a = m + wTubo / 2 + lunghezza, mezzo = largo / 2
            var linea = Path()
            linea.move(to: verticale ? CGPoint(x: mezzo, y: da) : CGPoint(x: da, y: mezzo))
            linea.addLine(to: verticale ? CGPoint(x: mezzo, y: a) : CGPoint(x: a, y: mezzo))
            TelaInsegna.conOmbre(contesto, TelaInsegna.bagliore(1), scala: scala) {
                TelaInsegna.tubo(contesto, linea, larghezza: wTubo, acceso: true)
            }
        }
    }

    /// L'angolo in alto a destra acceso, col bagliore: l'arco di raggio `r` meno mezzo varco per parte.
    private func angolo(_ r: CGFloat) -> CGImage? {
        let m = Self.margine, wTubo = Self.larghezza
        let lato = r + wTubo / 2 + 2 * m
        return TelaInsegna.immagine("scheda-angolo-\(r)", larghezza: lato, altezza: lato, scala: scala) { contesto in
            let centro = CGPoint(x: m, y: r + wTubo / 2 + m)
            let mezzoVarco = Double(Self.varco / 2 / r)
            var arco = Path()
            arco.aggiungiArco(centro: centro, raggio: r, da: .radians(-.pi / 2 + mezzoVarco), a: .radians(-mezzoVarco))
            TelaInsegna.conOmbre(contesto, TelaInsegna.bagliore(1), scala: scala) {
                TelaInsegna.tubo(contesto, arco, larghezza: wTubo, acceso: true)
            }
        }
    }
}
