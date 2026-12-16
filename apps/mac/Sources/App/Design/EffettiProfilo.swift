#if os(macOS)
import AppKit
#else
import UIKit
#endif
import ImageIO
import PlayerCloud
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
        #if os(macOS)
        guard let c = NSColor(self).usingColorSpace(.sRGB) else { return Tema.accentoBase }
        let r = UInt32((c.redComponent * 255).rounded()), g = UInt32((c.greenComponent * 255).rounded()), b = UInt32((c.blueComponent * 255).rounded())
        return (min(255, r) << 16) | (min(255, g) << 8) | min(255, b)
        #else
        var rosso: CGFloat = 0, verde: CGFloat = 0, blu: CGFloat = 0, alfa: CGFloat = 0
        guard UIColor(self).getRed(&rosso, green: &verde, blue: &blu, alpha: &alfa) else { return Tema.accentoBase }
        let canale = { (v: CGFloat) in UInt32(max(0, min(255, (v * 255).rounded()))) }
        return (canale(rosso) << 16) | (canale(verde) << 8) | canale(blu)
        #endif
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

    /// Sotto questa croma un colore è bianco, nero o un grigio: conta solo quanto è chiaro.
    static func neutro(_ colore: Oklch) -> Bool { colore.c < 0.03 }
    static func neutro(_ hex: UInt32) -> Bool { neutro(Oklch(hex: hex)) }

    /// Da questa luce in su un grigio (o il bianco) fa la scheda chiara; sotto, scura.
    static let sogliaGrigi = 0.6
    /// Le fasce di luce dei grigi sulla scheda scura e su quella chiara: dentro, l'inchiostro del tema si legge (ai bordi
    /// delle fasce, misurato: testo 8,2 e 8,7 a 1, secondario 3,7 e 3,0 a 1). Un grigio fuori fascia va al bordo della fascia.
    static let grigiScuri = 0.13...0.40
    static let grigiChiari = 0.76...0.975

    /// Quanto della scheda copre il primo colore lungo il verso della sfumatura (`mix`, da 0 a 1): la parte del secondo
    /// in un punto `p` (da 0 all'inizio a 1 alla fine). Il passaggio dura metà scheda a 0,5 e si stringe verso i bordi,
    /// così a 0 c'è solo il secondo colore e a 1 solo il primo; il primo copre circa `mix` della scheda.
    static func parteDelSecondo(_ p: Double, mix: Double) -> Double {
        let m = min(1, max(0, mix))
        let largo = min(0.5, 2 * m, 2 * (1 - m))
        // ai bordi niente passaggio: a 1 (mix 100) solo il primo colore fino all'ultima fermata compresa, a 0 solo il secondo
        guard largo > 0.001 else { return m >= 0.5 ? 0 : 1 }
        let x = min(1, max(0, (p - (m - largo / 2)) / largo))
        return x * x * (3 - 2 * x)
    }

    /// Dove mettere le fermate della sfumatura: sedici in fila su tutta la scheda, più nove dentro il passaggio, con
    /// i suoi due bordi esatti. Con un peso vicino a un bordo il passaggio è stretto (a 5 dura un decimo della scheda)
    /// e le sole fermate in fila ci cadrebbero dentro una o due: si vedrebbe a gradini. In ordine, senza doppioni.
    static func postiFermate(mix: Double) -> [Double] {
        let m = min(1, max(0, mix))
        let largo = min(0.5, 2 * m, 2 * (1 - m))
        var posti = (0...15).map { Double($0) / 15 }
        if largo > 0.001 {
            let inizio = m - largo / 2
            posti += (0...8).map { inizio + largo * Double($0) / 8 }
        }
        var visti = Set<Int>()
        return posti.map { min(1, max(0, $0)) }.sorted().filter { visti.insert(Int(($0 * 100_000).rounded())).inserted }
    }

    /// `seguiNeutri` falso tiene il tema dell'app anche col bianco e col nero: per le anteprime sul fondo del foglio.
    init(_ profilo: Profilo, _ schema: ColorScheme, seguiNeutri: Bool = true) {
        self.init(colori: profilo.tinteScheda, verso: profilo.verso, schema: schema, seguiNeutri: seguiNeutri, mix: Double(profilo.mix) / 100)
    }

    init(colori: [UInt32], verso: Double, schema temaApp: ColorScheme, seguiNeutri: Bool = true, mix: Double = 0.5) {
        let primo = Oklch(hex: colori.first ?? Profilo.tinteDiBase[0])
        var secondo = colori.count > 1 ? Oklch(hex: colori[1]) : primo
        if colori.count < 2 { secondo.h = (primo.h + 28).truncatingRemainder(dividingBy: 360) }
        let n1 = Self.neutro(primo), n2 = Self.neutro(secondo)

        // il tema della scheda: lo decide il primo colore neutro, se c'è (un grigio chiaro fa la scheda chiara, uno scuro scura)
        var tema = temaApp
        if seguiNeutri {
            if n1 { tema = primo.l < Self.sogliaGrigi ? .dark : .light } else if n2 { tema = secondo.l < Self.sogliaGrigi ? .dark : .light }
        }
        schema = tema
        let scuro = tema == .dark
        // un colore accanto a un grigio (rosso e bianco, per esempio) tiene più croma: con le luci tenui delle due tinte
        // sarebbe un rosa quasi bianco e la scheda sembrerebbe tutta bianca
        let forte = n1 != n2

        /// Un colore del fondo nella fascia di luce del tema. I grigi restano il grigio scelto, dentro la fascia del tema:
        /// il nero sulla scheda chiara e il bianco su quella scura diventano grigi che lasciano leggere l'inchiostro.
        func diFondo(_ c: Oklch, primo: Bool) -> Oklch {
            if Self.neutro(c) {
                let fascia = scuro ? Self.grigiScuri : Self.grigiChiari
                return Oklch(l: min(fascia.upperBound, max(fascia.lowerBound, c.l)), c: 0, h: c.h)
            }
            if forte {
                // luce 0,78 sul chiaro e 0,42 sullo scuro: il colore si riconosce (un rosso resta rosso, non un rosa quasi
                // bianco). Misurato sul rosso F71735: testo 8,8 a 1 e testo secondario 3,1 a 1 sul chiaro, 8,2 e 3,7 sullo scuro
                return c.dentro(luce: scuro ? 0.42 : 0.78, croma: 0.16)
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
        // sedici fermate in fila più quelle del passaggio: morbido anche quando il peso lo stringe verso un bordo
        fondo = Self.postiFermate(mix: mix).map { p in
            let punto = da.verso(a, Self.parteDelSecondo(p, mix: mix))
            return Gradient.Stop(color: punto.dentro(luce: punto.l, croma: punto.c).colore, location: p)
        }
        // come nel CSS: 0 gradi va verso l'alto, 90 verso destra, 180 verso il basso
        let radianti = verso * .pi / 180
        let dx = sin(radianti) / 2, dy = -cos(radianti) / 2
        inizio = UnitPoint(x: 0.5 - dx, y: 0.5 - dy)
        fine = UnitPoint(x: 0.5 + dx, y: 0.5 + dy)
        // dove cade sulla sfumatura il centro della foto, a circa un quinto dell'altezza della scheda
        let lungo = (2 * dx) * (2 * dx) + (2 * dy) * (2 * dy)
        let t = lungo > 0 ? min(1, max(0, ((0.5 - inizio.x) * 2 * dx + (0.22 - inizio.y) * 2 * dy) / lungo)) : 0
        let alto = da.verso(a, Self.parteDelSecondo(t, mix: mix))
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

/// L'immagine dietro tutta la scheda (solo membri, «Whole card»): copre la scheda come il banner copre il suo posto, con
/// un velo scuro dall'alto in basso perché il testo chiaro si legga. `opacita` (da 0,2 a 1, `card.opacity` del server)
/// è quanto è scuro il velo: in alto 0,45 × opacità, al 12% dell'altezza 0,8 ×, al 30% 0,9 ×, in fondo 0,95 ×, colore 0C0A10.
/// `sfocatura` (da 0 a 40, `card.blur`) diventa una sfocatura di metà di quei punti, già dentro l'immagine decodificata.
struct SfondoIntero: View {
    let url: URL
    let opacita: Double
    let sfocatura: Double

    @Environment(\.effettiSpenti) private var spenti

    static let colore: UInt32 = 0x0C0A10
    /// Il velo di partenza, quando chi è membro sceglie «Whole card» la prima volta: scuro abbastanza anche per
    /// un'immagine chiara (il testo secondario resta leggibile), poi lo si schiarisce col cursore.
    static let veloDiBase = 0.9

    static func velo(_ opacita: Double) -> [Gradient.Stop] {
        let o = min(1, max(0.2, opacita))
        // le schede sono alte (canzoni, legami): nome e @nome stanno nel primo quinto, quindi il velo si fa scuro presto
        return [.init(color: Color(hex: colore, alfa: 0.45 * o), location: 0),
                .init(color: Color(hex: colore, alfa: 0.8 * o), location: 0.12),
                .init(color: Color(hex: colore, alfa: 0.9 * o), location: 0.3),
                .init(color: Color(hex: colore, alfa: 0.95 * o), location: 1)]
    }

    var body: some View {
        Color(hex: Self.colore)
            .overlay { Immagine(url: url, anima: !spenti, sfocatura: CGFloat(min(40, max(0, sfocatura)) / 2)) }
            .overlay { LinearGradient(stops: Self.velo(opacita), startPoint: .top, endPoint: .bottom) }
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

// Le immagini (ferme e animate) stanno in ImmagineAnimata.swift.

// MARK: - Foto

/// La foto del profilo con il bordo del colore della scheda che la stacca dal banner e, se scelto, l'anello nel suo
/// colore (scelto da chi è il profilo, di partenza quello delle tinte): una
/// linea, oppure due linee con lo stesso bordo in mezzo. Piatto, senza alone.
struct FotoProfilo: View {
    private let foto: URL?
    private let nome: String
    /// Il colore dietro l'iniziale senza foto, e quello di riserva dell'anello.
    private let tinta: UInt32
    private let anello: Profilo.Anello?
    /// Il tema dei membri che si vede (nullo senza il diritto: l'anello torna una linea).
    private let tema: TemaMembro?
    /// Il bordo fra la foto e quello che c'è dietro: il colore della scheda dove sta la foto, o, con l'immagine dietro
    /// tutta la scheda, un quasi nero del velo. Trasparente fuori dalla scheda (una jam): fa da bordo la lastra.
    private let bordo: Color
    /// Vero se dietro la foto c'è un'immagine (il banner o quella di tutta la scheda): allora serve il bordo.
    private let suImmagine: Bool
    var lato: CGFloat = 88

    @Environment(\.effettiSpenti) private var spenti

    init(profilo: Profilo, tinta: TintaProfilo, lato: CGFloat = 88) {
        foto = profilo.foto
        nome = profilo.nome
        self.tinta = profilo.tinta
        anello = profilo.anello
        tema = profilo.temaAnelloVisibile
        bordo = profilo.schedaIntera ? Color(hex: SfondoIntero.colore, alfa: 0.9) : tinta.bordo
        suImmagine = profilo.banner != nil || profilo.schedaIntera
        self.lato = lato
    }

    /// La foto di una persona fuori dal suo profilo (le persone di una jam), con l'anello, la decorazione e il tema come
    /// sulla scheda. L'anello arriva già con le regole del server (`Persona.anello`): il tema c'è solo per chi è membro.
    init(persona: Persona, lato: CGFloat = 88) {
        foto = persona.foto
        nome = persona.nome
        tinta = persona.colore
        anello = persona.anello
        tema = persona.anello?.tema
        bordo = .clear
        suImmagine = false
        self.lato = lato
    }

    var body: some View {
        Group {
            if let foto {
                Immagine(url: foto, raggio: lato / 2, anima: !spenti).clipShape(.circle)
            } else {
                Avatar(url: nil, nome: nome, lato: lato, colore: Color(hex: tinta))
            }
        }
        .frame(width: lato, height: lato)
        // il tema dei membri sta dietro: la foto e il suo bordo lo coprono vicino al centro
        .background { if let tema { AnelloTema(tema: tema, lato: lato) } }
        .overlay { anelli }
        .overlay {
            if let id = anello?.decorazione {
                // con un tema dei membri sull'anello la figura ne prende i colori (DecorazioniFoto.swift)
                DecorazioneFoto(decorazione: AvatarDecoration(rawValue: id), colore: Color(hex: anello?.colore ?? tinta),
                                tema: tema, lato: lato)
            }
        }
        .accessibilityLabel("Photo of \(nome)")
    }

    /// Bande attorno alla foto, dall'interno verso l'esterno: (colore, da quanti punti, spessore).
    @ViewBuilder private var anelli: some View {
        switch anello {
        case nil:
            // il bordo serve a staccare la foto dal banner; senza banner la foto sta sulla scheda e basta
            if suImmagine { banda(bordo, 5, 5) }
        case _? where tema != nil:
            // un tema dei membri: il bordo di 4 punti, poi il tema (dietro, in `AnelloTema`)
            banda(bordo, 4, 4)
        case let anello? where !anello.linea:
            // solo la decorazione: la foto ha il suo bordo, senza la linea colorata
            if suImmagine { banda(bordo, 5, 5) }
        case let anello? where anello.doppio:
            let colore = Color(hex: anello.colore)
            banda(bordo, 3, 3); banda(colore, 4.5, 1.5); banda(bordo, 7, 2.5); banda(colore, 8.5, 1.5)
        case let anello?:
            banda(bordo, 4, 4); banda(Color(hex: anello.colore), 6.5, 2.5)
        }
    }

    private func banda(_ colore: Color, _ fuori: CGFloat, _ spessore: CGFloat) -> some View {
        Circle().strokeBorder(colore, lineWidth: spessore).padding(-fuori)
    }
}

/// La foto di una persona di una jam, con la sua decorazione e il tema del suo anello, come sul profilo ma piccola.
/// Si disegna la foto del profilo intera (88 punti) e la si rimpicciolisce: bordo, linee, tema e figura restano nelle
/// proporzioni della scheda (le bande e i temi sono in punti fissi, le figure in unità da 88), e le immagini dei temi
/// sono le stesse già in memoria per i profili. Lo spazio che occupa è `lato`; la figura e il tema escono dal riquadro
/// (fino a circa 0,4 lato per parte): chi la mette in fila le lascia aria.
struct FotoPersona: View {
    let persona: Persona
    var lato: CGFloat = 34

    var body: some View {
        if persona.anello == nil {
            // senza anello basta la foto di sempre, alla sua misura
            Avatar(url: persona.foto, nome: persona.nome, lato: lato, colore: Color(hex: persona.colore))
        } else {
            FotoProfilo(persona: persona, lato: 88)
                .scaleEffect(lato / 88)
                .frame(width: lato, height: lato)
        }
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
