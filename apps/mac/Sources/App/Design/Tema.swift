#if os(macOS)
import AppKit
#else
import UIKit
#endif
import SwiftUI

/// I colori, i caratteri e le misure dell'app, in un punto solo.
///
/// Un piano unico senza riquadri: il fondo e i contenuti hanno lo stesso colore; le lastre (amici, coda, jam) stanno
/// sul piano rialzato. Niente vetro: l'app deve essere uguale anche su Windows. Il colore arriva dalle copertine e da
/// un accento scelto da chi usa l'app.
enum Tema {
    static let fondo = Color.dinamico(chiaro: 0xFAFAF8, scuro: 0x0F0F0F)
    /// Il piano rialzato: campi, tessere, pulsanti quieti.
    static let piano = Color.dinamico(chiaro: 0xEFEEEB, scuro: 0x1C1C1B)
    static let inchiostro = Color.dinamico(chiaro: 0x131312, scuro: 0xF3F2F0)
    static let inchiostro2 = Color.dinamico(chiaro: 0x5F5E5A, scuro: 0xA5A39E)
    static let inchiostro3 = Color.dinamico(chiaro: 0x9C9A95, scuro: 0x6E6C68)
    static let filo = Color.dinamico(chiaro: 0x131312, scuro: 0xF3F2F0, alfa: 0.09)
    /// Il fondo delle righe scelte insieme (⌘-clic): più deciso del piano che compare passando sopra.
    static let scelta = Color.dinamico(chiaro: 0x131312, scuro: 0xF3F2F0, alfa: 0.12)
    /// Il testo scuro che sta sopra i colori tenui (badge, iniziali sugli avatar), in tutti e due i temi.
    static let sopraAccento = Color(hex: 0x161412)

    /// L'accento di base: rosso fragola, lo stesso dell'icona. Nelle pagine si usa sempre quello scelto (`Aspetto`).
    static let accentoBase: UInt32 = 0xF71735

    /// L'accento scelto da chi usa l'app, letto dalle preferenze: per i colori di riserva dei dati, che non vedono
    /// `Aspetto`. Nelle prove `PROVA_ACCENTO=RRGGBB` lo sostituisce senza scriverlo nelle preferenze.
    static var accentoScelto: UInt32 {
        if let prova = Prova.valore("PROVA_ACCENTO"), let hex = UInt32(prova.trimmingCharacters(in: CharacterSet(charactersIn: "# ")), radix: 16) {
            return hex & 0xFFFFFF
        }
        return (UserDefaults.standard.object(forKey: "accento") as? Int).map { UInt32($0) & 0xFFFFFF } ?? accentoBase
    }

    /// Un accento per testi e linee: com'è sullo scuro, scurito (stessa tinta) sul chiaro quando è troppo tenue.
    /// Tenue vuol dire chiaro alla misura del contrasto, non alla luminosità: il rosso pieno resta com'è.
    static func accentoTesto(_ hex: UInt32, _ schema: ColorScheme) -> Color {
        guard schema == .light, luminanza(hex) > 0.4 else { return Color(hex: hex) }
        let colore = NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                             blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        var tinta: CGFloat = 0, saturazione: CGFloat = 0, luce: CGFloat = 0, alfa: CGFloat = 0
        colore.getHue(&tinta, saturation: &saturazione, brightness: &luce, alpha: &alfa)
        return Color(hue: tinta, saturation: min(0.7, max(0.45, saturazione * 1.6)), brightness: 0.42)
    }

    /// La luminanza relativa di un colore `RRGGBB` (da 0, nero, a 1, bianco), come la misurano le regole di contrasto.
    static func luminanza(_ hex: UInt32) -> Double {
        func canale(_ v: UInt32) -> Double {
            let c = Double(v & 0xFF) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * canale(hex >> 16) + 0.7152 * canale(hex >> 8) + 0.0722 * canale(hex)
    }

    /// Il testo che sta sopra un fondo pieno di quel colore: scuro sui colori tenui, bianco sui colori pieni.
    static func sopra(_ hex: UInt32) -> Color {
        luminanza(hex) > 0.4 ? sopraAccento : .white
    }

    // Misure. Gli angoli annidati sono concentrici: raggio interno = raggio esterno meno la distanza dal bordo.
    static let binario: CGFloat = 72
    static let raggio: CGFloat = 18
    static let raggioCopertina: CGFloat = 12
    /// La barra del lettore, in basso, larga quanto la finestra.
    static let lettoreAltezza: CGFloat = 72
    /// Quanto spazio lasciano in fondo le pagine che scorrono sotto la barra.
    static let sottoLettore: CGFloat = 72 + 28
    static let margine: CGFloat = 26

    /// La molla dei movimenti: pronta, senza rimbalzo vistoso.
    static let molla = Animation.spring(response: 0.42, dampingFraction: 0.86)
    static let breve = Animation.easeOut(duration: 0.18)
}

extension Color {
    init(hex: UInt32, alfa: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: alfa)
    }

    /// Un colore che cambia fra tema chiaro e scuro.
    static func dinamico(chiaro: UInt32, scuro: UInt32, alfa: Double = 1) -> Color {
        #if os(macOS)
        Color(nsColor: NSColor(name: nil) { aspetto in
            let hex = aspetto.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? scuro : chiaro
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: alfa)
        })
        #else
        Color(uiColor: UIColor { tratti in
            let hex = tratti.userInterfaceStyle == .dark ? scuro : chiaro
            return UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: alfa)
        })
        #endif
    }

    /// `#RRGGBB` → colore; `nil` se non è scritto bene.
    init?(esadecimale testo: String) {
        let pulito = testo.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard pulito.count == 6, let valore = UInt32(pulito, radix: 16) else { return nil }
        self.init(hex: valore)
    }
}

/// L'accento scelto e come usarlo. Pieno va bene per i fondi (pulsanti, interruttori), col testo sopra che si sceglie
/// da solo (`sopraAccento`); per testi, icone e linee sottili su fondo chiaro un accento tenue non si legge, e allora
/// si scurisce.
@MainActor @Observable
final class Aspetto {
    enum Modo: String, CaseIterable { case sistema, chiaro, scuro }

    var accentoHex: UInt32 { didSet { UserDefaults.standard.set(Int(accentoHex), forKey: "accento") } }
    var modo: Modo { didSet { UserDefaults.standard.set(modo.rawValue, forKey: "tema") } }

    init() {
        // dentro init `didSet` non parte: l'accento delle prove (`PROVA_ACCENTO`) non finisce nelle preferenze
        accentoHex = Tema.accentoScelto
        modo = Modo(rawValue: UserDefaults.standard.string(forKey: "tema") ?? "") ?? .sistema
    }

    var accento: Color { Color(hex: accentoHex) }

    /// Il testo sopra l'accento pieno: bianco sul rosso di base, scuro se chi usa l'app sceglie un accento tenue.
    var sopraAccento: Color { Tema.sopra(accentoHex) }

    var schema: ColorScheme? {
        switch modo { case .sistema: nil; case .chiaro: .light; case .scuro: .dark }
    }

    /// L'accento per testi e linee: com'è sullo scuro, scurito (stessa tinta) sul chiaro quando è troppo tenue.
    func accentoTesto(_ schema: ColorScheme) -> Color { Tema.accentoTesto(accentoHex, schema) }
}

/// I controlli di sistema senza un colore loro (il cursore del testo, per esempio) prendono l'accento scelto, non il
/// rosso dell'icona scritto nel pacchetto (`AccentColor`), che non può cambiare mentre l'app gira.
private struct TintaAccento: ViewModifier {
    @Environment(Aspetto.self) private var aspetto
    @Environment(\.colorScheme) private var schema

    func body(content: Content) -> some View { content.tint(aspetto.accentoTesto(schema)) }
}

extension View {
    /// L'accento scelto come tinta di tutto quello che sta dentro (`TintaAccento`). Va messo sotto `.environment(aspetto)`.
    func tintaAccento() -> some View { modifier(TintaAccento()) }
}

/// I pesi di Plus Jakarta Sans inclusi nell'app.
enum Peso {
    case regolare, medio, semi, grassetto, extra

    var nome: String {
        switch self {
        case .regolare: "PlusJakartaSans-Regular"
        case .medio: "PlusJakartaSans-Medium"
        case .semi: "PlusJakartaSans-SemiBold"
        case .grassetto: "PlusJakartaSans-Bold"
        case .extra: "PlusJakartaSans-ExtraBold"
        }
    }
}

extension Font {
    static func jakarta(_ misura: CGFloat, _ peso: Peso = .medio) -> Font {
        .custom(peso.nome, fixedSize: misura)
    }
}

extension View {
    /// Testo dell'app: carattere, peso e spaziatura stretta per i titoli (in em, come nel disegno).
    func carattere(_ misura: CGFloat, _ peso: Peso = .medio, stretto em: CGFloat = 0) -> some View {
        font(.jakarta(misura, peso)).tracking(em * misura)
    }
}
