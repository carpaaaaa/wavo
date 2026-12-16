import PlayerModels
import SwiftUI

// I pezzi che tornano nelle pagine di persone, account e impostazioni: campi, tessere, righe con interruttore.

/// Come `Segmenti`, per quando la scelta sta direttamente sul fondo della pagina: la guida è il piano rialzato.
struct SegmentiPiano<Valore: Hashable>: View {
    let voci: [(Valore, String)]
    @Binding var scelta: Valore

    var body: some View {
        GeometryReader { geo in
            let largo = (geo.size.width - 6) / CGFloat(max(1, voci.count))
            let indice = voci.firstIndex { $0.0 == scelta } ?? 0
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Tema.inchiostro)
                    .frame(width: largo, height: geo.size.height - 6)
                    .offset(x: 3 + CGFloat(indice) * largo)
                HStack(spacing: 0) {
                    ForEach(Array(voci.enumerated()), id: \.offset) { posto, voce in
                        Button { withAnimation(Tema.molla) { scelta = voce.0 } } label: {
                            Text(voce.1).carattere(12, .semi)
                                .foregroundStyle(posto == indice ? Tema.fondo : Tema.inchiostro2)
                                .frame(width: largo, height: geo.size.height)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(posto == indice ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 3)
            }
        }
        .frame(height: 34)
        .background(Tema.piano, in: .rect(cornerRadius: 10, style: .continuous))
    }
}

/// Una sezione su una tessera quieta.
struct Tessera<Contenuto: View>: View {
    var spazio: CGFloat = 14
    @ViewBuilder var contenuto: Contenuto

    var body: some View {
        VStack(alignment: .leading, spacing: spazio) { contenuto }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Tema.piano, in: .rect(cornerRadius: Tema.raggio, style: .continuous))
    }
}

/// Il titolo dentro una tessera.
struct TitoloTessera: View {
    let testo: String
    init(_ testo: String) { self.testo = testo }

    var body: some View {
        Text(testo).carattere(15, .grassetto).foregroundStyle(Tema.inchiostro)
    }
}

/// Un campo di testo: semplice, dentro una pillola, con un filo d'accento quando ci si scrive.
struct Campo: View {
    let titolo: String
    @Binding var testo: String
    var sicuro = false
    /// Quello che sta fisso davanti al testo, come la chiocciola.
    var prefisso: String?
    var icona: String?
    /// Il colore della pillola: il piano sul fondo della pagina, il fondo dentro una tessera.
    var fondo: Color = Tema.piano
    var altezza: CGFloat = 38
    /// La grandezza del testo: 13 nelle lastre del Mac, più grande nei fogli del telefono.
    var misura: CGFloat = 13
    var invio: () -> Void = {}

    @Environment(Aspetto.self) private var aspetto
    @Environment(\.colorScheme) private var schema
    @FocusState private var fuoco: Bool

    var body: some View {
        HStack(spacing: 8) {
            if let icona { Icona(icona, misura: misura).foregroundStyle(Tema.inchiostro3) }
            if let prefisso { Text(prefisso).carattere(13, .semi).foregroundStyle(Tema.inchiostro3).padding(.trailing, -8) }
            Group {
                if sicuro { SecureField(titolo, text: $testo) } else { TextField(titolo, text: $testo) }
            }
            .textFieldStyle(.plain)
            .carattere(misura)
            .foregroundStyle(Tema.inchiostro)
            .focused($fuoco)
            .onSubmit(invio)
            .accessibilityLabel(titolo)
        }
        .padding(.horizontal, 14)
        .frame(height: altezza)
        .background(fondo, in: .capsule)
        .overlay { Capsule().strokeBorder(aspetto.accentoTesto(schema), lineWidth: 1.5).opacity(fuoco ? 1 : 0) }
        .contentShape(.capsule)
        .onTapGesture { fuoco = true }
        .animation(Tema.breve, value: fuoco)
    }
}

/// Una riga con un interruttore: il titolo e, se serve, una riga che dice cosa cambia.
struct RigaInterruttore: View {
    let titolo: String
    var sotto: String?
    @Binding var valore: Bool

    @Environment(Aspetto.self) private var aspetto
    @Environment(\.colorScheme) private var schema

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(titolo).carattere(13, .semi).foregroundStyle(Tema.inchiostro)
                if let sotto { Text(sotto).carattere(12).foregroundStyle(Tema.inchiostro2).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 0)
            Toggle(titolo, isOn: $valore).labelsHidden().toggleStyle(.switch).controlSize(.small).tint(aspetto.accentoTesto(schema))
        }
    }
}

/// Il pulsante largo dei moduli: pieno d'accento o quieto; mentre aspetta lo dice e non si preme.
struct PillolaLarga: View {
    let titolo: String
    var quieta = false
    var icona: String?
    /// Un marchio a colori dalle risorse (il «G» di Google), al posto dell'icona.
    var logo: String?
    /// Il colore del pulsante quieto: il piano sul fondo della pagina, il fondo dentro una tessera.
    var fondo: Color = Tema.piano
    var attesa = false
    let azione: () -> Void

    @Environment(Aspetto.self) private var aspetto

    var body: some View {
        Button(action: azione) {
            HStack(spacing: 8) {
                if let logo { Image(logo).resizable().scaledToFit().frame(width: 15, height: 15) }
                if let icona { Icona(icona, misura: 13) }
                Text(attesa ? "One moment" : titolo).carattere(13, .grassetto)
            }
            .foregroundStyle(quieta ? Tema.inchiostro : aspetto.sopraAccento)
            .frame(maxWidth: .infinity)
            .frame(height: 40)
            .background(quieta ? fondo : aspetto.accento, in: .capsule)
            .contentShape(.capsule)
            .opacity(attesa ? 0.7 : 1)
        }
        .buttonStyle(Premuto())
        .disabled(attesa)
        .accessibilityLabel(titolo)
    }
}

/// Una riga di brano, piccola: copertina, titolo e artista. Per la coda della jam, la canzone del profilo, le ricerche.
struct RigaBranoBreve: View {
    let brano: Track
    var lato: CGFloat = 36
    var raggio: CGFloat = 8

    var body: some View {
        HStack(spacing: 10) {
            Copertina(url: brano.artwork, raggio: raggio).frame(width: lato, height: lato)
            DueRighe(sopra: brano.title, sotto: brano.artistLine)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(brano.title), \(brano.artistLine)")
    }
}

/// Una riga che dice cosa non va, in parole semplici.
struct RigaAvviso: View {
    let testo: String
    var centrato = false
    init(_ testo: String, centrato: Bool = false) { self.testo = testo; self.centrato = centrato }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Icona("exclamationmark.circle", misura: 11.5)
            Text(testo).carattere(12, .semi).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(Tema.inchiostro)
        .frame(maxWidth: .infinity, alignment: centrato ? .center : .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Un pulsante di sole parole, quieto: per le azioni di contorno.
struct PulsanteParole: View {
    let titolo: String
    var colore: Color = Tema.inchiostro2
    let azione: () -> Void
    @State private var sopra = false

    var body: some View {
        Button(action: azione) {
            Text(titolo).carattere(12, .semi).foregroundStyle(colore).opacity(sopra ? 1 : 0.86).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { sopra = $0 }
    }
}

extension Int {
    /// Secondi di ascolto in ore e minuti: `64 h`, `64 h 12 min`, `12 min`.
    var comeOre: String {
        let ore = self / 3600, minuti = (self % 3600) / 60
        if ore == 0 { return "\(minuti) min" }
        return minuti == 0 ? "\(ore) h" : "\(ore) h \(minuti) min"
    }

    /// Il posto scritto in inglese: `1st`, `2nd`, `3rd`, `4th`, `11th`, `22nd`.
    var ordinale: String {
        let decine = abs(self) % 100, unita = abs(self) % 10
        if (11...13).contains(decine) { return "\(self)th" }
        switch unita { case 1: return "\(self)st"; case 2: return "\(self)nd"; case 3: return "\(self)rd"; default: return "\(self)th" }
    }
}

extension View {
    /// La riga sotto il cursore si alza appena sul piano: stessa risposta in tutte le liste.
    func rigaSensibile(_ sopra: Bool, raggio: CGFloat = 12) -> some View {
        background(Tema.piano.opacity(sopra ? 1 : 0), in: .rect(cornerRadius: raggio, style: .continuous))
    }
}

/// La scelta di un colore: campioni piatti e, in fondo, uno a piacere.
struct SceltaColore: View {
    @Binding var hex: UInt32
    var campioni: [UInt32] = SceltaColore.accenti
    let etichetta: String

    /// Gli accenti pronti: primo il rosso dell'app, poi colori tenui. Il testo sopra si sceglie da solo (`Tema.sopra`).
    static let accenti: [UInt32] = [0xF71735, 0xB7E0D2, 0x9FC2F5, 0xCDB8F0, 0xF4A9C0, 0xFFB199, 0xF2C66D, 0xE3D5B8]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(campioni, id: \.self) { campione in
                Button { withAnimation(Tema.breve) { hex = campione } } label: {
                    Campione(colore: Color(hex: campione), scelto: campione == hex)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(etichetta): color \(String(format: "%06X", campione))")
                .accessibilityAddTraits(campione == hex ? .isSelected : [])
            }
            PozzettoColore(hex: $hex, etichetta: "\(etichetta): custom color", scelto: !campioni.contains(hex), mostraSempre: false)
        }
    }
}

/// Un tondo di colore piatto; quello scelto ha un anello attorno.
struct Campione: View {
    let colore: Color
    var scelto = false

    var body: some View {
        Circle().fill(colore)
            .frame(width: 20, height: 20)
            .frame(width: 28, height: 28)
            .overlay { Circle().strokeBorder(Tema.inchiostro, lineWidth: 1.5).opacity(scelto ? 1 : 0) }
            .contentShape(.circle)
    }
}

/// Un colore a piacere: si vede come un campione, premendolo si apre la tavolozza di sistema.
struct PozzettoColore: View {
    @Binding var hex: UInt32
    let etichetta: String
    var scelto = false
    /// Falso mostra il colore solo quando è quello scelto, altrimenti un «più».
    var mostraSempre = true

    var body: some View {
        ZStack {
            if mostraSempre || scelto {
                Campione(colore: Color(hex: hex), scelto: scelto)
            } else {
                Icona("plus", misura: 10, peso: .semibold)
                    .foregroundStyle(Tema.inchiostro2)
                    .frame(width: 20, height: 20)
                    .background(Tema.fondo, in: .circle)
                    .frame(width: 28, height: 28)
            }
            // il controllo di sistema sta sopra, invisibile: prende il clic e apre la tavolozza
            ColorPicker(etichetta, selection: Binding(get: { Color(hex: hex) }, set: { hex = $0.esadecimale }), supportsOpacity: false)
                .labelsHidden()
                .frame(width: 28, height: 28)
                .clipped()
                .opacity(0.02)
        }
        .frame(width: 28, height: 28)
        .help(etichetta)
    }
}
