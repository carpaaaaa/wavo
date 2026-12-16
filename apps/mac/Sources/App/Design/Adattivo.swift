import SwiftUI

// Il Mac e l'iPhone hanno le stesse pagine: cambia lo spazio. Qui le poche misure che sul telefono diventano altre,
// in un posto solo, così le pagine restano come sono.

enum Piattaforma {
    #if os(iOS)
    static let telefono = true
    #else
    static let telefono = false
    #endif
}

extension Piattaforma {
    /// Le colonne uguali di una griglia: quelle del Mac, o meno su iPhone dove le tessere sarebbero troppo strette.
    static func griglia(_ mac: Int, telefono: Int, spazio: CGFloat = 8) -> [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: spazio), count: Self.telefono ? telefono : mac)
    }
}

/// Due colonne affiancate sul Mac; su iPhone una sotto l'altra, larghe quanto lo schermo.
struct Colonne<Prima: View, Seconda: View>: View {
    var spazio: CGFloat = 20
    @ViewBuilder var prima: Prima
    @ViewBuilder var seconda: Seconda

    var body: some View {
        #if os(iOS)
        VStack(alignment: .leading, spacing: spazio) {
            prima
            seconda
        }
        #else
        HStack(alignment: .top, spacing: spazio) {
            prima
            seconda
        }
        #endif
    }
}

extension View {
    /// Larga così sul Mac; su iPhone quanto lo spazio che c'è.
    @ViewBuilder func larghezzaMac(_ lato: CGFloat, alignment: Alignment = .center) -> some View {
        #if os(iOS)
        frame(maxWidth: .infinity, alignment: alignment)
        #else
        frame(width: lato, alignment: alignment)
        #endif
    }

    /// I fogli disegnati come pannelli del Mac (titolo, contenuto, tasti in fondo) sull'iPhone: dall'alto e a tutta
    /// altezza, col colore pieno dell'app, la maniglia e lo scorrimento. Prima il pannello stava a metà di un foglio grigio,
    /// con due vuoti sopra e sotto (importazione e modifica di una playlist, 14 dic). Sul Mac non cambia niente.
    @ViewBuilder func foglioDelTelefono() -> some View {
        #if os(iOS)
        ScrollView {
            frame(maxWidth: .infinity, alignment: .top)
        }
        .scrollDismissesKeyboard(.interactively)
        .padding(.top, 8)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Tema.fondo)
        #else
        self
        #endif
    }

    /// La misura fissa di un foglio sul Mac; su iPhone il foglio è grande quanto lo schermo.
    @ViewBuilder func misuraMac(_ larghezza: CGFloat, _ altezza: CGFloat) -> some View {
        #if os(iOS)
        frame(maxWidth: .infinity, maxHeight: .infinity)
        #else
        frame(width: larghezza, height: altezza)
        #endif
    }
}

/// Un tasto in fondo a un foglio: la pillola del Mac, e sull'iPhone la pillola larga quanto il suo posto nella riga,
/// facile da prendere col dito.
struct TastoFoglio: View {
    let titolo: String
    var quieta = false
    let azione: () -> Void

    var body: some View {
        #if os(iOS)
        PillolaLarga(titolo: titolo, quieta: quieta, azione: azione)
        #else
        Pillola(titolo: titolo, quieta: quieta, azione: azione)
        #endif
    }
}

/// Lo spazio che sul Mac spinge i tasti a destra; sull'iPhone i tasti prendono tutta la riga.
struct SpazioMac: View {
    var body: some View {
        #if os(macOS)
        Spacer(minLength: 0)
        #endif
    }
}
