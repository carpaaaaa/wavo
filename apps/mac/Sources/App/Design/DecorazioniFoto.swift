import PlayerCloud
import SwiftUI

// Le decorazioni della foto: figure piatte disegnate con le forme di SwiftUI, nel colore dell'anello. Niente alone,
// niente rilievo, nessuna immagine. Il catalogo e le regole di sblocco stanno in PlayerCloud (`AvatarDecoration`) e sul
// server, che le fa rispettare; qui ci sono i nomi e il disegno.
//
// Il disegno è in «unità da 88 punti» (la foto del profilo) e si scala con il lato: la stessa figura serve alla scheda
// e alle tessere del foglio. L'angolo 0 è in alto e cresce in senso orario.
//
// Movimento: un solo passaggio di luce, una volta, quando la scheda si apre e di nuovo passandoci sopra. Sono due
// fasce più chiare dello stesso colore che girano attorno alla foto; niente lampeggi, niente movimento continuo.
// Con il movimento ridotto non c'è nemmeno quello.
//
// Con un tema dei membri sull'anello (tavola design/tavola-neon, sezione 2) la figura prende i colori del tema, e il
// passaggio di luce non c'è più (si muove col tema):
// - Gold: la figura dipinta con la sfumatura d'oro dell'anello, che gira con lei (6 secondi);
// - Shadow: la figura viola, con un contorno nero e un alone nero e viola, e il viola gira come il filo (5 secondi, al
//   contrario);
// - Neon: la figura diventa una linea rossa accesa, col ritmo dell'insegna, e si accende per ultima; le forme piene
//   diventano il loro contorno.
// Il disegno è lo stesso (`DisegnoDecorazione.pezzi`), fatto una volta in immagini (`TelaInsegna`): ogni fotogramma
// cambia solo una rotazione o un'opacità. Il bagliore della figura non entra nella foto: si ferma sul suo bordo.

extension AvatarDecoration {
    /// Il nome come si legge.
    var nome: String {
        switch self {
        case .stitch: "Stitch"
        case .beads: "Beads"
        case .dial: "Dial"
        case .grooves: "Grooves"
        case .seal: "Seal"
        case .rays: "Rays"
        case .spectrum: "Spectrum"
        case .laurel: "Laurel"
        case .crown: "Crown"
        case .gems: "Gems"
        case .orbit: "Orbit"
        default: rawValue.capitalized
        }
    }

    /// Cosa serve per sbloccarla, a parole; nullo se è per tutti.
    var requisito: String? {
        switch self {
        case .seal: "Founder, GOAT, contributor or first hundred badge"
        case .rays: "A streak badge, from 7 days in a row"
        case .spectrum: "A listening badge, from 1,000 minutes"
        case .laurel: "A leaderboard badge"
        case .crown: "First place on the monthly leaderboard"
        case .gems: "Supporter, member or GOAT badge"
        case .orbit: "Member badge, tier 2 or 3, or GOAT badge"
        default: isFree ? nil : "A badge you don't have yet"
        }
    }
}

extension Profilo {
    /// I badge che ho, nella forma del server: le regole di sblocco stanno in PlayerCloud.
    private var badgePerRegole: [PlayerCloud.Badge] {
        (badgeOttenuti.isEmpty ? badge : badgeOttenuti).map {
            PlayerCloud.Badge(id: BadgeID(rawValue: $0.id), awardedAt: ServerTime(milliseconds: 0), season: $0.stagione, rank: $0.posto, tier: $0.livello)
        }
    }

    /// Vero se questa decorazione è aperta per me. Il server fa comunque la sua verifica quando si salva.
    func puoUsare(_ decorazione: AvatarDecoration) -> Bool { decorazione.isUnlocked(by: badgePerRegole) }
    func puoUsare(id: String) -> Bool { puoUsare(AvatarDecoration(rawValue: id)) }
}

/// Il disegno di una decorazione attorno a una foto di `lato` punti. Si disegna anche fuori dal riquadro della foto.
struct DisegnoDecorazione: View {
    let decorazione: AvatarDecoration
    let colore: Color
    var lato: CGFloat = 88
    /// Il passaggio della luce, da 0 a 1; nullo quando è ferma.
    var luce: Double?

    /// Quanto spazio serve attorno alla foto, in unità da 88.
    static let margine: CGFloat = 34

    var body: some View {
        let k = lato / 88
        let tela = lato + 2 * Self.margine * k
        Canvas { contesto, misura in
            var base = contesto
            let centro = CGPoint(x: misura.width / 2, y: misura.height / 2)
            Self.disegna(decorazione, in: &base, centro: centro, raggio: lato / 2, k: k, colore: colore)
            guard let luce, luce > 0, luce < 1 else { return }
            // la luce: la testa parte a sinistra e fa un giro intero; entra e esce piano
            let forza = min(1, luce / 0.12, (1 - luce) / 0.12)
            let testa = -Double.pi / 2 + luce * 2 * .pi
            for (apertura, quanto) in [(0.5, 0.42), (0.2, 0.82)] {
                var chiara = contesto
                var spicchio = Path()
                spicchio.move(to: centro)
                spicchio.addArc(center: centro, radius: misura.width, startAngle: .radians(testa - apertura - .pi / 2),
                                endAngle: .radians(testa + apertura - .pi / 2), clockwise: false)
                spicchio.closeSubpath()
                chiara.clip(to: spicchio)
                Self.disegna(decorazione, in: &chiara, centro: centro, raggio: lato / 2, k: k, colore: colore.mix(with: .white, by: quanto * forza))
            }
        }
        .frame(width: tela, height: tela)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: Le figure

    private static func punto(_ centro: CGPoint, _ angolo: Double, _ raggio: CGFloat) -> CGPoint {
        CGPoint(x: centro.x + CGFloat(sin(angolo)) * raggio, y: centro.y - CGFloat(cos(angolo)) * raggio)
    }

    private static func arco(_ centro: CGPoint, _ da: Double, _ a: Double, _ raggio: CGFloat) -> Path {
        var percorso = Path()
        percorso.addArc(center: centro, radius: raggio, startAngle: .radians(da - .pi / 2), endAngle: .radians(a - .pi / 2), clockwise: false)
        return percorso
    }

    private static func segmento(_ centro: CGPoint, _ angolo: Double, _ da: CGFloat, _ a: CGFloat) -> Path {
        var percorso = Path()
        percorso.move(to: punto(centro, angolo, da))
        percorso.addLine(to: punto(centro, angolo, a))
        return percorso
    }

    private static func tondo(_ centro: CGPoint, _ diametro: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: centro.x - diametro / 2, y: centro.y - diametro / 2, width: diametro, height: diametro))
    }

    /// Un pezzo di una figura, con tutto quello che serve per disegnarla piena (come sempre) o a tubo (Neon).
    struct Pezzo {
        var forma: Path
        /// Spostamento e rotazione del pezzo (una foglia, un rombo, l'orbita): si applicano al contesto, come prima.
        var trasformazione: CGAffineTransform = .identity
        var pieno = false
        var pariDispari = false
        var tratto: StrokeStyle?
        var opacita: Double = 1
        /// Un taglio chiaro sopra la figura (la fascia della corona, la faccia dei rombi): bianco, non del colore.
        var luce = false
        /// Una forma piccola (foglia, pallina, perlina): a tubo è un contorno più sottile e senza anima.
        var piccolo = false
    }

    /// La figura pezzo per pezzo, nell'ordine in cui si disegna.
    static func pezzi(_ decorazione: AvatarDecoration, centro: CGPoint, raggio r: CGFloat, k: CGFloat) -> [Pezzo] {
        let giro = 2 * Double.pi
        var pezzi: [Pezzo] = []
        switch decorazione {
        case .stitch:
            // un anello a trattini: 30 segmenti con un po' d'aria
            let R = r + 11 * k, passo = giro / 30
            for i in 0..<30 {
                pezzi.append(Pezzo(forma: arco(centro, Double(i) * passo, Double(i) * passo + passo * 0.56, R), tratto: StrokeStyle(lineWidth: 2.1 * k, lineCap: .round)))
            }
        case .beads:
            // 24 perline, ogni sesta più grande
            for i in 0..<24 {
                let grande = i % 6 == 0
                pezzi.append(Pezzo(forma: tondo(punto(centro, Double(i) * giro / 24, r + 11 * k), (grande ? 5.6 : 3.6) * k), pieno: true, piccolo: true))
            }
        case .dial:
            // le tacche di un quadrante: 60, ogni quinta più lunga
            for i in 0..<60 {
                let grande = i % 5 == 0
                pezzi.append(Pezzo(forma: segmento(centro, Double(i) * giro / 60, r + 9 * k, r + (grande ? 16 : 13) * k),
                                   tratto: StrokeStyle(lineWidth: (grande ? 2.1 : 1.3) * k, lineCap: .round), opacita: grande ? 1 : 0.62))
            }
        case .grooves:
            // i solchi di un disco: tre archi sempre più larghi, mai chiusi
            let solchi: [(Double, Double, CGFloat, CGFloat, Double)] = [(0.35, 5.2, 10, 2.5, 1), (2.1, 4.6, 14, 2, 0.75), (3.6, 3.8, 17.8, 1.6, 0.52)]
            for (da, quanto, fuori, spessore, opacita) in solchi {
                pezzi.append(Pezzo(forma: arco(centro, da, da + quanto, r + fuori * k), tratto: StrokeStyle(lineWidth: spessore * k, lineCap: .round), opacita: opacita))
            }
        case .seal:
            // un sigillo: una fascia con il bordo a smerli
            let smerli = 26, dentro = r + 7.5 * k, fuori = r + 9.5 * k, altezza = 4.2 * k
            var fascia = Path()
            for passo in 0...360 {
                let angolo = Double(passo) * giro / 360
                let onda = abs(sin(angolo * Double(smerli) / 2))
                let p = punto(centro, angolo, fuori + altezza * CGFloat(onda))
                if passo == 0 { fascia.move(to: p) } else { fascia.addLine(to: p) }
            }
            fascia.closeSubpath()
            fascia.addPath(tondo(centro, dentro * 2))
            pezzi.append(Pezzo(forma: fascia, pieno: true, pariDispari: true))
        case .rays:
            // sedici raggi corti: uno lungo, uno breve
            for i in 0..<16 {
                let lungo = i % 2 == 0
                pezzi.append(Pezzo(forma: segmento(centro, Double(i) * giro / 16, r + 10 * k, r + (lungo ? 19 : 14.5) * k),
                                   tratto: StrokeStyle(lineWidth: (lungo ? 2.5 : 2.1) * k, lineCap: .round)))
            }
        case .spectrum:
            // le barre di uno spettro tutt'attorno, ognuna di una lunghezza sua e sempre la stessa
            for i in 0..<48 {
                let onda = abs(sin(Double(i) * 0.9)) * (0.6 + 0.4 * cos(Double(i) * 0.31))
                pezzi.append(Pezzo(forma: segmento(centro, Double(i) * giro / 48, r + 9 * k, r + (12.5 + 8 * onda) * k),
                                   tratto: StrokeStyle(lineWidth: 2.2 * k, lineCap: .round)))
            }
        case .laurel:
            // due rami di alloro che salgono dal basso: foglie a coppie lungo un filo
            let R = r + 10.5 * k
            for lato in [-1.0, 1.0] {
                let inizio = Double.pi + lato * 0.34, fine = Double.pi + lato * 2.3
                pezzi.append(Pezzo(forma: arco(centro, min(inizio, fine), max(inizio, fine), R), tratto: StrokeStyle(lineWidth: 1.3 * k, lineCap: .round), opacita: 0.85))
                for i in 0..<9 {
                    let angolo = inizio + (fine - inizio) * Double(i) / 8
                    for verso in [-1.0, 1.0] {
                        // la foglia sta un po' dentro o un po' fuori dal filo, inclinata verso la cima del ramo
                        let p = punto(centro, angolo, R + CGFloat(verso) * 2.2 * k)
                        let foglia = CGAffineTransform(translationX: p.x, y: p.y).rotated(by: angolo + (lato < 0 ? 0 : Double.pi) + verso * 0.62)
                        pezzi.append(Pezzo(forma: Path(ellipseIn: CGRect(x: -4.3 * k, y: -2 * k, width: 8.6 * k, height: 4 * k)), trasformazione: foglia,
                                           pieno: true, piccolo: true))
                    }
                }
            }
        case .crown:
            // una corona sul bordo in alto: tre punte, una fascia e le palline in cima
            let base = centro.y - (r + 3.5 * k)
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: centro.x + x * k, y: base - y * k) }
            var corona = Path()
            corona.move(to: p(-16, 0))
            corona.addLine(to: p(-16, 16))
            corona.addLine(to: p(-8, 8.5))
            corona.addLine(to: p(0, 21))
            corona.addLine(to: p(8, 8.5))
            corona.addLine(to: p(16, 16))
            corona.addLine(to: p(16, 0))
            corona.closeSubpath()
            pezzi.append(Pezzo(forma: corona, pieno: true, tratto: StrokeStyle(lineWidth: 2.4 * k, lineJoin: .round)))
            for punta in [p(-16, 16), p(0, 21), p(16, 16)] {
                pezzi.append(Pezzo(forma: tondo(CGPoint(x: punta.x, y: punta.y - 0.6 * k), 5.2 * k), pieno: true, piccolo: true))
            }
            pezzi.append(Pezzo(forma: segmento2(p(-14, 4.8), p(14, 4.8)), tratto: StrokeStyle(lineWidth: 1.3 * k, lineCap: .round), opacita: 0.42, luce: true))
        case .gems:
            // quattro rombi ai punti cardinali e quattro puntini fra uno e l'altro
            for i in 0..<4 {
                let angolo = Double(i) * giro / 4
                let mezzo = punto(centro, angolo, r + 12.5 * k)
                let rombo = CGAffineTransform(translationX: mezzo.x, y: mezzo.y).rotated(by: angolo)
                // un rombo con un rombo più piccolo e chiaro dentro: due tagli, piatti
                var forma = Path()
                forma.move(to: CGPoint(x: 0, y: -7.4 * k)); forma.addLine(to: CGPoint(x: 5.2 * k, y: 0))
                forma.addLine(to: CGPoint(x: 0, y: 7.4 * k)); forma.addLine(to: CGPoint(x: -5.2 * k, y: 0)); forma.closeSubpath()
                pezzi.append(Pezzo(forma: forma, trasformazione: rombo, pieno: true))
                var faccia = Path()
                faccia.move(to: CGPoint(x: 0, y: -3.6 * k)); faccia.addLine(to: CGPoint(x: 2.5 * k, y: -0.4 * k))
                faccia.addLine(to: CGPoint(x: 0, y: 3.6 * k)); faccia.addLine(to: CGPoint(x: -2.5 * k, y: -0.4 * k)); faccia.closeSubpath()
                pezzi.append(Pezzo(forma: faccia, trasformazione: rombo, pieno: true, opacita: 0.38, luce: true))
                pezzi.append(Pezzo(forma: tondo(punto(centro, angolo + giro / 8, r + 10.5 * k), 3 * k), pieno: true, opacita: 0.62, piccolo: true))
            }
        case .orbit:
            // un'orbita inclinata tutta fuori dalla foto e un pianeta fermo sopra
            let orbita = CGAffineTransform(translationX: centro.x, y: centro.y).rotated(by: -20 * Double.pi / 180)
            let a = r + 19 * k, b = r + 8.5 * k
            pezzi.append(Pezzo(forma: Path(ellipseIn: CGRect(x: -a, y: -b, width: 2 * a, height: 2 * b)), trasformazione: orbita,
                               tratto: StrokeStyle(lineWidth: 1.5 * k), opacita: 0.55))
            let fase = 0.95
            pezzi.append(Pezzo(forma: tondo(CGPoint(x: a * CGFloat(cos(fase)), y: -b * CGFloat(sin(fase))), 7 * k), trasformazione: orbita, pieno: true))
        default:
            break
        }
        return pezzi
    }

    /// La figura piena, nel colore dato (com'è sempre stata): i tagli chiari in bianco sopra.
    static func disegna(_ decorazione: AvatarDecoration, in c: inout GraphicsContext, centro: CGPoint, raggio r: CGFloat, k: CGFloat, colore: Color) {
        let pieno = GraphicsContext.Shading.color(colore)
        for pezzo in pezzi(decorazione, centro: centro, raggio: r, k: k) {
            let tinta: GraphicsContext.Shading = pezzo.luce ? .color(.white.opacity(pezzo.opacita))
                : pezzo.opacita == 1 ? pieno : .color(colore.opacity(pezzo.opacita))
            if pezzo.trasformazione.isIdentity {
                disegna(pezzo, in: &c, tinta)
            } else {
                var spostato = c
                spostato.concatenate(pezzo.trasformazione)
                disegna(pezzo, in: &spostato, tinta)
            }
        }
    }

    private static func disegna(_ pezzo: Pezzo, in c: inout GraphicsContext, _ tinta: GraphicsContext.Shading) {
        if pezzo.pieno { c.fill(pezzo.forma, with: tinta, style: FillStyle(eoFill: pezzo.pariDispari)) }
        if let tratto = pezzo.tratto { c.stroke(pezzo.forma, with: tinta, style: tratto) }
    }

    private static func segmento2(_ da: CGPoint, _ a: CGPoint) -> Path {
        var percorso = Path()
        percorso.move(to: da)
        percorso.addLine(to: a)
        return percorso
    }
}

/// La decorazione sulla foto di un profilo: ferma, con un passaggio di luce quando compare e passandoci sopra. Con un
/// tema dei membri sull'anello (`tema`, quello che si vede) prende i colori del tema (`DecorazioneTema`).
struct DecorazioneFoto: View {
    let decorazione: AvatarDecoration
    let colore: Color
    var tema: TemaMembro? = nil
    var lato: CGFloat = 88

    @Environment(\.effettiSpenti) private var spenti
    @State private var partenza: Date?
    @State private var corre = false

    private static let durata = 1.9
    /// Solo nelle prove: `PROVA_DECORAZIONE_T=0.4` ferma la luce a quel punto del passaggio (da 0 a 1).
    private let fissa = Prova.valore("PROVA_DECORAZIONE_T").flatMap(Double.init)

    var body: some View {
        if let tema {
            DecorazioneTema(decorazione: decorazione, tema: tema, lato: lato)
        } else {
            semplice
        }
    }

    /// Senza tema, com'è sempre stata.
    private var semplice: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !corre)) { tempo in
            DisegnoDecorazione(decorazione: decorazione, colore: colore, lato: lato, luce: luce(a: tempo.date))
        }
        .contentShape(.circle)
        .onAppear(perform: parte)
        .onHover { dentro in if dentro { parte() } }
        .onChange(of: decorazione) { parte() }
    }

    private func luce(a istante: Date) -> Double? {
        if let fissa { return spenti ? nil : fissa }
        guard corre, !spenti, let partenza else { return nil }
        return istante.timeIntervalSince(partenza) / Self.durata
    }

    private func parte() {
        guard !spenti, !corre, fissa == nil else { return }
        let adesso = Date()
        partenza = adesso
        corre = true
        Task {
            try? await Task.sleep(for: .seconds(Self.durata + 0.05))
            if partenza == adesso { corre = false }
        }
    }
}

// MARK: - La figura nei colori del tema

/// La decorazione attorno a una foto di `lato` punti nei colori del tema dell'anello (tavola design/tavola-neon,
/// sezione 2). Le misure della tavola sono per una foto di 100 punti: qui si scalano con `lato / 100`.
struct DecorazioneTema: View {
    let decorazione: AvatarDecoration
    let tema: TemaMembro
    var lato: CGFloat = 88

    @Environment(\.displayScale) private var scala

    /// Lo spazio attorno alla foto, in unità da 88: più largo di quello della figura piena, per il bagliore e l'alone.
    static let margine: CGFloat = 53

    var body: some View {
        let tela = lato + 2 * Self.margine * lato / 88
        ZStack {
            switch tema {
            case .oro:
                // la figura fa da maschera ferma alla stessa ruota d'oro dell'anello, che gira come lui
                giro(TelaTemi.ruotaOro, tela: tela, periodo: 6)
                immagine("tagli", tela: tela)
            case .ombra:
                // sotto il contorno nero e l'alone, fermi; sopra il viola che gira come il filo dell'anello
                immagine("ombra", tela: tela)
                giro(TelaTemi.ruotaOmbraFigura, tela: tela, periodo: 5, inverso: true)
                immagine("tagli", tela: tela)
            case .neon:
                // la figura spenta, ferma, e sopra quella accesa col bagliore, al ritmo dell'insegna, per ultima;
                // l'immagine accesa si prende fuori dal ritmo: a ogni fotogramma cambia solo l'opacità
                immagine("spenta", tela: tela)
                if let accesa = Self.immagine(decorazione, "accesa", lato: lato, tela: tela, scala: scala) {
                    let scala = scala
                    RitmoInsegna(ritardi: [Insegna.ritardoFigura]) { opacita in
                        Image(decorative: accesa, scale: scala).opacity(opacita[0])
                    }
                }
            }
        }
        .frame(width: tela, height: tela)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Una ruota che gira dentro la figura (la maschera, ferma).
    @ViewBuilder private func giro(_ ruota: CGImage?, tela: CGFloat, periodo: Double, inverso: Bool = false) -> some View {
        if let ruota, let maschera = Self.immagine(decorazione, "maschera", lato: lato, tela: tela, scala: scala) {
            Image(decorative: ruota, scale: 1)
                .resizable()
                .interpolation(.medium)
                .frame(width: tela, height: tela)
                .gira(periodo, inverso: inverso)
                .mask { Image(decorative: maschera, scale: scala) }
        }
    }

    @ViewBuilder private func immagine(_ parte: String, tela: CGFloat) -> some View {
        if let fatta = Self.immagine(decorazione, parte, lato: lato, tela: tela, scala: scala) {
            Image(decorative: fatta, scale: scala)
        }
    }

    /// Una parte della figura, fatta una volta: `maschera` (il corpo in bianco, con le sue opacità), `tagli` (i tagli
    /// chiari, sopra), `ombra` (il contorno nero e l'alone di Shadow), `spenta` e `accesa` (il tubo di Neon).
    /// Tutte col buco della foto: niente entra oltre il bordo di 4 punti attorno alla foto.
    static func immagine(_ decorazione: AvatarDecoration, _ parte: String, lato: CGFloat, tela: CGFloat, scala: CGFloat) -> CGImage? {
        TelaInsegna.immagine("figura-\(decorazione.rawValue)-\(parte)-\(lato)", larghezza: tela, altezza: tela, scala: scala) { contesto in
            let k = lato / 88
            // i pixel della tavola, disegnata con la foto a 100
            let u = lato / 100
            let centro = CGPoint(x: tela / 2, y: tela / 2)
            let pezzi = DisegnoDecorazione.pezzi(decorazione, centro: centro, raggio: lato / 2, k: k)
            let bianco = TelaInsegna.colore(0xFFFFFF)
            switch parte {
            case "maschera":
                pieni(pezzi.filter { !$0.luce }, contesto, bianco)
            case "tagli":
                pieni(pezzi.filter(\.luce), contesto, bianco)
            case "ombra":
                // la tavola: un contorno nero di 1 pixel nei quattro versi, un alone nero di 4 e uno viola di 8
                let nero = TelaInsegna.colore(0x000000)
                let ombre: [TelaInsegna.Ombra] = [
                    .init(sfocatura: 0, colore: nero, spostamento: CGSize(width: u, height: 0)),
                    .init(sfocatura: 0, colore: nero, spostamento: CGSize(width: -u, height: 0)),
                    .init(sfocatura: 0, colore: nero, spostamento: CGSize(width: 0, height: u)),
                    .init(sfocatura: 0, colore: nero, spostamento: CGSize(width: 0, height: -u)),
                    .init(sfocatura: 4 * u, colore: nero),
                    .init(sfocatura: 8 * u, colore: TelaInsegna.colore(0x6D28D9, 0.85)),
                ]
                TelaInsegna.conOmbre(contesto, ombre, scala: scala) { pieni(pezzi.filter { !$0.luce }, contesto, nero) }
            case "spenta":
                tubi(pezzi, contesto, u: u, colore: TelaInsegna.colore(Insegna.spento), anima: nil)
            default:
                TelaInsegna.conOmbre(contesto, TelaInsegna.bagliore(u), scala: scala) {
                    tubi(pezzi, contesto, u: u, colore: TelaInsegna.colore(Insegna.rosso), anima: TelaInsegna.colore(Insegna.anima))
                }
            }
            // il buco della foto: la figura sta sopra la foto, ma niente passa il bordo di 4 punti (tavola: da 53,5 a 54,5
            // pixel su 50 di raggio)
            let buco = lato / 2 + 3.5
            contesto.setBlendMode(.destinationOut)
            contesto.setFillColor(bianco)
            contesto.fillEllipse(in: CGRect(x: centro.x - buco, y: centro.y - buco, width: 2 * buco, height: 2 * buco))
            contesto.setBlendMode(.normal)
        }
    }

    /// I pezzi pieni come la figura di sempre, in un colore solo (con le loro opacità).
    private static func pieni(_ pezzi: [DisegnoDecorazione.Pezzo], _ contesto: CGContext, _ colore: CGColor) {
        for pezzo in pezzi {
            contesto.saveGState()
            contesto.concatenate(pezzo.trasformazione)
            contesto.setAlpha(pezzo.opacita)
            contesto.setFillColor(colore)
            contesto.setStrokeColor(colore)
            if pezzo.pieno {
                contesto.addPath(pezzo.forma.cgPath)
                contesto.fillPath(using: pezzo.pariDispari ? .evenOdd : .winding)
            }
            if let tratto = pezzo.tratto {
                contesto.setLineWidth(tratto.lineWidth)
                contesto.setLineCap(tratto.lineCap)
                contesto.setLineJoin(tratto.lineJoin)
                contesto.setMiterLimit(tratto.miterLimit)
                contesto.addPath(pezzo.forma.cgPath)
                contesto.strokePath()
            }
            contesto.restoreGState()
        }
    }

    /// La figura disegnata col tubo, come sulla tavola (`tubiFigura`): le linee restano linee, le forme piene diventano il
    /// loro contorno (1,5 pixel, 1,2 le piccole), i tagli chiari un filo sottile. Con l'anima, il tubo acceso.
    private static func tubi(_ pezzi: [DisegnoDecorazione.Pezzo], _ contesto: CGContext, u: CGFloat, colore: CGColor, anima: CGColor?) {
        contesto.setLineCap(.round)
        contesto.setLineJoin(.round)
        for pezzo in pezzi {
            contesto.saveGState()
            contesto.concatenate(pezzo.trasformazione)
            let linea = pezzo.tratto?.lineWidth ?? 0
            if pezzo.luce {
                contesto.setAlpha(anima == nil ? 0.7 : 0.95)
                contesto.setStrokeColor(anima ?? colore)
                contesto.setLineWidth(pezzo.pieno ? 0.9 * u : linea * 0.8)
                contesto.addPath(pezzo.forma.cgPath)
                contesto.strokePath()
            } else {
                let w = pezzo.pieno ? (pezzo.piccolo ? 1.2 : 1.5) * u : linea
                contesto.setAlpha(pezzo.opacita)
                contesto.setStrokeColor(colore)
                contesto.setLineWidth(w)
                contesto.addPath(pezzo.forma.cgPath)
                contesto.strokePath()
                if let anima, !pezzo.piccolo {
                    contesto.setStrokeColor(anima)
                    contesto.setLineWidth(w * 0.38)
                    contesto.addPath(pezzo.forma.cgPath)
                    contesto.strokePath()
                }
            }
            contesto.restoreGState()
        }
    }
}
