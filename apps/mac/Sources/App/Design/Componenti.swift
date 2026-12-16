import SwiftUI

/// Una copertina (o una foto) presa dalla rete, ritagliata con gli angoli del disegno. Una già vista si disegna subito,
/// dal primo fotogramma (`MemoriaImmagini`); una nuova compare con una dissolvenza quando arriva.
struct Copertina: View {
    let url: URL?
    var raggio: CGFloat = Tema.raggioCopertina

    /// L'immagine arrivata per questa vista, con l'indirizzo per cui è arrivata (la vista può essere riusata per un altro).
    @State private var arrivata: (url: URL, immagine: CGImage)?

    var body: some View {
        let indirizzo = Indirizzi.permesso(url)
        let immagine = indirizzo.flatMap { indirizzo in
            arrivata?.url == indirizzo ? arrivata?.immagine : MemoriaImmagini.comune.subito(indirizzo)
        }
        // Color.clear + overlay: l'immagine non impone la sua misura al contenitore.
        Color.clear
            .overlay {
                if let immagine {
                    Image(decorative: immagine, scale: 1).resizable().scaledToFill()
                } else {
                    Tema.piano
                }
            }
            .clipShape(.rect(cornerRadius: raggio, style: .continuous))
            .task(id: indirizzo) {
                guard let indirizzo, MemoriaImmagini.comune.subito(indirizzo) == nil else { return }
                guard let nuova = await MemoriaImmagini.comune.carica(indirizzo), !Task.isCancelled else { return }
                withAnimation(Tema.breve) { arrivata = (indirizzo, nuova) }
            }
    }
}

/// Un'icona di sistema nella misura e nel peso dell'app: piccola, a tratto, mai piena e pesante.
struct Icona: View {
    let nome: String
    var misura: CGFloat = 14
    var peso: Font.Weight = .medium

    init(_ nome: String, misura: CGFloat = 14, peso: Font.Weight = .medium) {
        self.nome = nome; self.misura = misura; self.peso = peso
    }

    var body: some View {
        Image(systemName: nome).font(.system(size: misura, weight: peso))
    }
}

/// Un pulsante fatto di sola icona, con un'area comoda da premere e un'etichetta per chi non vede.
struct PulsanteIcona: View {
    let nome: String
    let etichetta: String
    var misura: CGFloat = 14
    var lato: CGFloat = 28
    var colore: Color = Tema.inchiostro2
    let azione: () -> Void

    @State private var sopra = false

    var body: some View {
        Button(action: azione) {
            Icona(nome, misura: misura)
                .foregroundStyle(colore)
                .frame(width: lato, height: lato)
                .contentShape(.rect)
                .opacity(sopra ? 1 : 0.86)
        }
        .buttonStyle(.plain)
        .onHover { sopra = $0 }
        .accessibilityLabel(etichetta)
        .help(etichetta)
    }
}

/// Il pulsante pieno, a pillola: accento con testo scuro, oppure quieto sul piano rialzato.
struct Pillola: View {
    let titolo: String
    var quieta = false
    let azione: () -> Void

    @Environment(Aspetto.self) private var aspetto

    var body: some View {
        Button(action: azione) {
            Text(titolo)
                .carattere(12.5, .grassetto)
                .foregroundStyle(quieta ? Tema.inchiostro : aspetto.sopraAccento)
                .padding(.horizontal, 16)
                .frame(height: 32)
                .background(quieta ? Tema.piano : aspetto.accento, in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(Premuto())
    }
}

/// Un pulsante che cede appena sotto il dito.
struct Premuto: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(Tema.breve, value: configuration.isPressed)
    }
}

/// La rotellina d'attesa, disegnata da noi: quella di sistema su macOS ignora il colore e segue il tema (bianca sullo
/// scuro), quindi sul tasto pieno del lettore spariva: un cerchio bianco con una rotellina bianca.
struct Rotella: View {
    var colore: Color
    var lato: CGFloat = 16
    var spessore: CGFloat = 2

    var body: some View {
        TimelineView(.animation) { tempo in
            let gradi = (tempo.date.timeIntervalSinceReferenceDate / 0.9).truncatingRemainder(dividingBy: 1) * 360
            Circle()
                .trim(from: 0.1, to: 0.8)
                .stroke(colore, style: StrokeStyle(lineWidth: spessore, lineCap: .round))
                .rotationEffect(.degrees(gradi))
                .frame(width: lato, height: lato)
        }
        .accessibilityHidden(true)
    }
}

/// Le tre barrette di «sta suonando». Ferme se il movimento è ridotto o se la musica è in pausa.
struct Barre: View {
    var attive = true
    var colore: Color

    @Environment(\.accessibilityReduceMotion) private var fermo

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !attive || fermo)) { tempo in
            let t = tempo.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<3, id: \.self) { i in
                    let fase = attive && !fermo ? 0.675 + 0.325 * sin(t * 5.7 + Double(i) * 2.2) : [0.5, 0.9, 0.65][i]
                    RoundedRectangle(cornerRadius: 1)
                        .fill(colore)
                        .frame(width: 2.5, height: 11 * fase)
                }
            }
            .frame(height: 11, alignment: .bottom)
        }
        .accessibilityHidden(true)
    }
}

/// La foto di una persona: tonda, con l'iniziale su un colore piatto quando la foto non c'è.
struct Avatar: View {
    let url: URL?
    let nome: String
    var lato: CGFloat = 34
    var colore: Color = Tema.piano

    var body: some View {
        ZStack {
            Circle().fill(colore)
            if let url {
                Copertina(url: url, raggio: lato / 2)
            } else {
                Text(nome.prefix(1).uppercased())
                    .carattere(lato * 0.38, .grassetto)
                    .foregroundStyle(Tema.sopra(colore.esadecimale))
            }
        }
        .frame(width: lato, height: lato)
        .clipShape(.circle)
    }
}

/// Il segno di Wavo in piccolo, dove di solito c'è la foto di una persona: il disco tagliato dall'onda dell'icona
/// (design/icona, «varco»), piatto, nei colori dell'accento. Nella coda di una jam dice «l'ha messo l'Autoplay».
struct SegnoWavo: View {
    @Environment(Aspetto.self) private var aspetto
    var lato: CGFloat = 20

    var body: some View {
        let sopra = aspetto.accento, sotto = aspetto.accento.opacity(0.5)
        Canvas { contesto, misura in
            // nell'icona il disco ha raggio 300 al centro di un quadrato di 1024: qui il disco riempie tutto
            let scala = misura.width / 600
            func punto(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: (x - 212) * scala, y: (y - 212) * scala) }
            // l'onda: valli a 332 e 692, cresta a 512; quella del pezzo di sotto è la stessa, 46 più giù
            func pezzo(da bordo: Double, giu: Double) -> Path {
                var p = Path()
                p.move(to: punto(150, bordo))
                p.addLine(to: punto(874, bordo))
                for x in stride(from: 874.0, through: 150.0, by: -8.0) {
                    p.addLine(to: punto(x, 529 + giu + 62 * cos(2 * .pi * (x - 332) / 360)))
                }
                p.closeSubpath()
                return p
            }
            contesto.clip(to: Path(ellipseIn: CGRect(origin: .zero, size: misura)))
            contesto.fill(pezzo(da: 150, giu: 0), with: .color(sopra))
            contesto.fill(pezzo(da: 874, giu: 46), with: .color(sotto))
        }
        .frame(width: lato, height: lato)
    }
}

/// Un titolo di sezione.
struct TitoloSezione: View {
    let testo: String

    init(_ testo: String) { self.testo = testo }

    var body: some View {
        Text(testo)
            .carattere(21, .grassetto, stretto: -0.02)
            .foregroundStyle(Tema.inchiostro)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Due righe: titolo e sotto chi suona. Usate ovunque compaia un brano.
struct DueRighe: View {
    let sopra: String
    let sotto: String
    var misura: CGFloat = 13
    var centrato = false

    var body: some View {
        VStack(alignment: centrato ? .center : .leading, spacing: 1) {
            Text(sopra).carattere(misura, .semi).foregroundStyle(Tema.inchiostro).lineLimit(1)
            Text(sotto).carattere(misura - 1, .medio).foregroundStyle(Tema.inchiostro2).lineLimit(1)
        }
    }
}

/// Una lastra piena sul piano rialzato, con un filo attorno: gli amici in Home, la coda e la jam. Niente vetro,
/// perché si legga sempre e sia uguale su ogni sistema. Quelle che si aprono sopra i contenuti hanno un'ombra.
struct Lastra<Contenuto: View>: View {
    var raggio: CGFloat = 22
    /// Vero per le lastre che galleggiano sopra i contenuti (coda, jam): un'ombra morbida le stacca.
    var galleggia = false
    @ViewBuilder var contenuto: Contenuto

    var body: some View {
        contenuto
            .background(Tema.piano, in: .rect(cornerRadius: raggio, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: raggio, style: .continuous).strokeBorder(Tema.filo) }
            .shadow(color: .black.opacity(galleggia ? 0.16 : 0), radius: 24, y: 10)
    }
}

extension Double {
    /// Minuti e secondi: `3:07`.
    var comeTempo: String {
        guard isFinite, self >= 0 else { return "0:00" }
        let secondi = Int(self.rounded(.down))
        return "\(secondi / 60):" + String(format: "%02d", secondi % 60)
    }
}
