#if os(macOS)
import AppKit
#else
import UIKit
#endif
import PlayerCloud
import SwiftUI

// I link del profilo sulla scheda: una pillola per link con il segno della piattaforma (disegnato, mai un marchio) e il
// nome utente o il titolo letto dall'indirizzo. Per YouTube, Spotify e SoundCloud, puntando la pillola compare un
// cartellino con la miniatura e il titolo, che si chiedono al server solo allora (e si tengono per la sessione). Un
// clic apre l'indirizzo nel browser di sistema. Niente viene scaricato dall'app per conto suo: la miniatura sta
// sull'host del sito stesso, ed è l'unica cosa che l'app scarica da lì, solo a cartellino aperto.

/// L'anteprima di un link come la mostra la scheda.
struct AnteprimaLegame: Hashable, Sendable {
    /// `YouTube`, `Spotify` o `SoundCloud`.
    var fornitore: String
    /// `video`, `track`, `playlist`...
    var tipo: String
    var titolo: String
    var autore: String?
    var miniatura: URL?

    init(fornitore: String, tipo: String, titolo: String, autore: String? = nil, miniatura: URL? = nil) {
        self.fornitore = fornitore; self.tipo = tipo; self.titolo = titolo; self.autore = autore; self.miniatura = miniatura
    }

    init(_ anteprima: LinkPreview) {
        let nome = LinkPlatform(rawValue: anteprima.provider.rawValue)?.displayName ?? anteprima.provider.rawValue.capitalized
        self.init(fornitore: nome, tipo: anteprima.type, titolo: anteprima.title, autore: anteprima.author, miniatura: anteprima.thumbnail)
    }

    /// Per esempio `YouTube video`, `Spotify track`.
    var sigla: String { tipo.isEmpty ? fornitore : "\(fornitore) \(tipo == "set" ? "playlist" : tipo)" }
}

/// Le anteprime già chieste in questa sessione: un link si chiede una volta sola.
@MainActor @Observable
final class AnteprimeLegami {
    static let comune = AnteprimeLegami()

    enum Esito: Equatable { case inCorso, trovata(AnteprimaLegame), nessuna }

    private(set) var esiti: [String: Esito] = [:]

    static func chiave(_ handle: String, _ url: URL) -> String { handle + "|" + url.absoluteString }

    func esito(_ handle: String, _ url: URL) -> Esito? { esiti[Self.chiave(handle, url)] }

    func chiedi(handle: String, url: URL, a servizio: any ServizioSociale) {
        let chiave = Self.chiave(handle, url)
        guard esiti[chiave] == nil else { return }
        esiti[chiave] = .inCorso
        Task {
            let trovata = await servizio.anteprimaLegame(handle: handle, url: url)
            esiti[chiave] = trovata.map(Esito.trovata) ?? .nessuna
        }
    }
}

extension Profilo.Legame {
    var visualizzazione: LinkDisplay { LinkInfo.describe(url) }
    /// Quello che si scrive sulla pillola: l'etichetta scelta da chi ha il profilo, se c'è, altrimenti il nome utente o il titolo.
    var testoPillola: String { etichetta ?? visualizzazione.text }
}

// MARK: - Il segno della piattaforma

/// Il segno di una piattaforma: semplici forme a tratto, tutte nella stessa griglia da 16, senza marchi.
struct GlifoPiattaforma: View {
    let piattaforma: LinkPlatform
    var lato: CGFloat = 15

    var body: some View {
        Canvas { c, misura in
            let k = misura.width / 16
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: y * k) }
            func tondo(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> Path { Path(ellipseIn: CGRect(x: (x - r) * k, y: (y - r) * k, width: 2 * r * k, height: 2 * r * k)) }
            func quadro(_ x: CGFloat, _ y: CGFloat, _ l: CGFloat, _ a: CGFloat, _ r: CGFloat) -> Path {
                Path(roundedRect: CGRect(x: x * k, y: y * k, width: l * k, height: a * k), cornerRadius: r * k, style: .continuous)
            }
            func linea(_ a: CGPoint, _ b: CGPoint) -> Path { var q = Path(); q.move(to: a); q.addLine(to: b); return q }
            let tratto = StrokeStyle(lineWidth: 1.5 * k, lineCap: .round, lineJoin: .round)
            let pieno = GraphicsContext.Shading.foreground
            switch piattaforma {
            case .instagram:
                c.stroke(quadro(1.6, 1.6, 12.8, 12.8, 4), with: pieno, style: tratto)
                c.stroke(tondo(8, 8, 3), with: pieno, style: tratto)
                c.fill(tondo(11.6, 4.4, 0.95), with: pieno)
            case .tiktok:
                c.stroke(linea(p(9.4, 2.2), p(9.4, 10.6)), with: pieno, style: tratto)
                c.stroke(tondo(6.9, 11, 2.5), with: pieno, style: tratto)
                var bandiera = Path()
                bandiera.move(to: p(9.4, 2.2))
                bandiera.addQuadCurve(to: p(13.2, 5.4), control: p(10, 5.2))
                c.stroke(bandiera, with: pieno, style: tratto)
            case .youtube:
                c.stroke(quadro(1.2, 3.2, 13.6, 9.6, 3), with: pieno, style: tratto)
                var gioca = Path()
                gioca.move(to: p(6.6, 5.9)); gioca.addLine(to: p(6.6, 10.1)); gioca.addLine(to: p(10.4, 8)); gioca.closeSubpath()
                c.fill(gioca, with: pieno)
            case .x:
                c.stroke(linea(p(3.4, 3.4), p(12.6, 12.6)), with: pieno, style: tratto)
                c.stroke(linea(p(12.6, 3.4), p(3.4, 12.6)), with: pieno, style: tratto)
            case .twitch:
                var finestra = Path()
                finestra.addPath(quadro(2, 2, 12, 9.4, 2.4))
                c.stroke(finestra, with: pieno, style: tratto)
                var coda = Path()
                coda.move(to: p(5, 11.4)); coda.addLine(to: p(5, 14)); coda.addLine(to: p(8, 11.4))
                c.stroke(coda, with: pieno, style: tratto)
                c.stroke(linea(p(6.2, 5), p(6.2, 8)), with: pieno, style: tratto)
                c.stroke(linea(p(9.8, 5), p(9.8, 8)), with: pieno, style: tratto)
            case .discord:
                c.stroke(quadro(1.5, 2.6, 13, 9.2, 4.4), with: pieno, style: tratto)
                var coda = Path()
                coda.move(to: p(5.6, 11.6)); coda.addLine(to: p(4.6, 14)); coda.addLine(to: p(8.4, 11.6))
                c.stroke(coda, with: pieno, style: tratto)
                c.fill(tondo(5.8, 7.2, 1.15), with: pieno)
                c.fill(tondo(10.2, 7.2, 1.15), with: pieno)
            case .github:
                c.stroke(tondo(4.5, 3.4, 1.7), with: pieno, style: tratto)
                c.stroke(tondo(4.5, 12.6, 1.7), with: pieno, style: tratto)
                c.stroke(tondo(11.5, 6, 1.7), with: pieno, style: tratto)
                c.stroke(linea(p(4.5, 5.1), p(4.5, 10.9)), with: pieno, style: tratto)
                var ramo = Path()
                ramo.move(to: p(11.5, 7.7))
                ramo.addQuadCurve(to: p(4.7, 10.7), control: p(11.5, 10.6))
                c.stroke(ramo, with: pieno, style: tratto)
            case .soundcloud:
                for (x, mezza) in zip([2.5, 5.25, 8, 10.75, 13.5], [2, 4.2, 5.8, 3.6, 2.2] as [CGFloat]) {
                    c.stroke(linea(p(x, 8 - mezza), p(x, 8 + mezza)), with: pieno, style: tratto)
                }
            case .spotify:
                c.stroke(tondo(8, 8, 6.4), with: pieno, style: tratto)
                c.stroke(tondo(8, 8, 3.2), with: pieno, style: StrokeStyle(lineWidth: 1.2 * k, lineCap: .round))
                c.fill(tondo(8, 8, 1.1), with: pieno)
            case .website:
                c.stroke(tondo(8, 8, 6.4), with: pieno, style: tratto)
                c.stroke(Path(ellipseIn: CGRect(x: 5.2 * k, y: 1.6 * k, width: 5.6 * k, height: 12.8 * k)), with: pieno, style: StrokeStyle(lineWidth: 1.2 * k))
                c.stroke(linea(p(1.8, 8), p(14.2, 8)), with: pieno, style: StrokeStyle(lineWidth: 1.2 * k, lineCap: .round))
            }
        }
        .frame(width: lato, height: lato)
        .accessibilityHidden(true)
    }
}

// MARK: - Disposizione

/// Come `FlussoParole`, ma ogni riga sta al centro: sulla scheda il testo è centrato.
struct FlussoCentrato: Layout {
    var spazio: CGFloat = 6
    var interlinea: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let esito = disponi(larghezza: proposal.width ?? .infinity, subviews: subviews)
        return CGSize(width: esito.larghezza, height: esito.altezza)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let esito = disponi(larghezza: bounds.width, subviews: subviews)
        for (vista, punto) in zip(subviews, esito.punti) {
            vista.place(at: CGPoint(x: bounds.minX + punto.x, y: bounds.minY + punto.y), proposal: .unspecified)
        }
    }

    private func disponi(larghezza: CGFloat, subviews: Subviews) -> (larghezza: CGFloat, altezza: CGFloat, punti: [CGPoint]) {
        var righe: [[(Int, CGSize)]] = [[]]
        var corrente: CGFloat = 0
        for (posto, vista) in subviews.enumerated() {
            let m = vista.sizeThatFits(.unspecified)
            if !righe[righe.count - 1].isEmpty, corrente + spazio + m.width > larghezza { righe.append([]); corrente = 0 }
            corrente += (righe[righe.count - 1].isEmpty ? 0 : spazio) + m.width
            righe[righe.count - 1].append((posto, m))
        }
        var punti = [CGPoint](repeating: .zero, count: subviews.count)
        var y: CGFloat = 0, largo: CGFloat = 0
        for riga in righe where !riga.isEmpty {
            let totale = riga.reduce(0) { $0 + $1.1.width } + spazio * CGFloat(riga.count - 1)
            var x = max(0, (min(larghezza, .greatestFiniteMagnitude) - totale) / 2)
            if !larghezza.isFinite { x = 0 }
            for (posto, m) in riga { punti[posto] = CGPoint(x: x, y: y); x += m.width + spazio }
            y += (riga.map { $0.1.height }.max() ?? 0) + interlinea
            largo = max(largo, totale)
        }
        return (larghezza.isFinite ? min(largo, larghezza) : largo, max(0, y - interlinea), punti)
    }
}

// MARK: - Sulla scheda

/// Le pillole dei link e il cartellino dell'anteprima.
struct LegamiScheda: View {
    let profilo: Profilo
    /// La larghezza utile: quella della scheda meno i margini.
    let larghezza: CGFloat
    /// Falso nell'anteprima del foglio: i link non sono ancora salvati e il server non li conosce.
    var vivi = true

    @Environment(AppModel.self) private var app
    @Environment(\.effettiSpenti) private var spenti
    @State private var aperto: Int?
    @State private var posti: [Int: CGRect] = [:]
    @State private var attesa: Task<Void, Never>?
    @State private var copiato = false

    private static let larghezzaCartellino: CGFloat = 252
    private static let altezzaCartellino: CGFloat = 80

    /// Solo nelle prove: `PROVA_LEGAME_APERTO=<posto>` tiene aperto il cartellino di quel link.
    private var prova: Int? { Prova.valore("PROVA_LEGAME_APERTO").flatMap(Int.init) }

    var body: some View {
        let legami = Array(profilo.legami.prefix(6))
        FlussoCentrato(spazio: 6, interlinea: 6) {
            ForEach(Array(legami.enumerated()), id: \.element.id) { posto, legame in
                let vista = legame.visualizzazione
                Button { NSWorkspace.shared.open(legame.url) } label: {
                    PillolaLegame(piattaforma: vista.platform, testo: legame.testoPillola, sopra: aperto == posto)
                }
                .buttonStyle(Premuto())
                .onHover { dentro in cambia(posto, dentro, legame) }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("legami")) } action: { posti[posto] = $0 }
                .accessibilityLabel("\(legame.testoPillola), \(vista.platform.displayName). Opens in your browser")
                .help(vista.canPreview ? "" : "Opens \(vista.host)")
            }
            if let discord = profilo.discord {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(discord, forType: .string)
                    copiato = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.6))
                        copiato = false
                    }
                } label: {
                    PillolaLegame(piattaforma: .discord, testo: copiato ? "Copied" : discord, sopra: false)
                }
                .buttonStyle(Premuto())
                .accessibilityLabel("Discord: \(discord). Click to copy")
                .help("Discord: \(discord). Click to copy")
            }
        }
        // il riquadro è largo quanto lo spazio utile (le righe restano al centro): il cartellino si misura da qui
        .frame(maxWidth: .infinity)
        .coordinateSpace(name: "legami")
        .overlay(alignment: .topLeading) {
            if let posto = aperto ?? prova, legami.indices.contains(posto), let riquadro = posti[posto] {
                cartellino(legami[posto], riquadro)
                    .transition(.opacity.combined(with: .offset(y: 3)))
            }
        }
        .task {
            // nelle prove il cartellino si apre da solo, appena le pillole hanno una misura
            guard vivi, let posto = prova, legami.indices.contains(posto) else { return }
            try? await Task.sleep(for: .milliseconds(300))
            chiedi(legami[posto])
        }
    }

    private func cambia(_ posto: Int, _ dentro: Bool, _ legame: Profilo.Legame) {
        attesa?.cancel()
        guard legame.visualizzazione.canPreview else { return }
        if dentro {
            // un attimo di pazienza: passare sopra i link senza fermarsi non apre niente e non chiede niente
            attesa = Task {
                try? await Task.sleep(for: .milliseconds(260))
                guard !Task.isCancelled else { return }
                chiedi(legame)
                withAnimation(.easeOut(duration: 0.14)) { aperto = posto }
            }
        } else if aperto == posto {
            attesa = Task {
                try? await Task.sleep(for: .milliseconds(80))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.12)) { aperto = nil }
            }
        }
    }

    private func chiedi(_ legame: Profilo.Legame) {
        guard vivi else { return }
        AnteprimeLegami.comune.chiedi(handle: profilo.handle, url: legame.url, a: app.servizi.sociale)
    }

    /// Il cartellino sta sopra la pillola, dentro la scheda: largo e alto sempre uguali, così non salta quando arriva la risposta.
    private func cartellino(_ legame: Profilo.Legame, _ riquadro: CGRect) -> some View {
        let largo = Self.larghezzaCartellino
        let x = min(max(riquadro.midX - largo / 2, -10), larghezza - largo + 10)
        let esito = vivi ? AnteprimeLegami.comune.esito(profilo.handle, legame.url) : nil
        return CartellinoLegame(legame: legame, esito: esito)
            .frame(width: largo, height: Self.altezzaCartellino)
            .offset(x: x, y: riquadro.minY - Self.altezzaCartellino - 8)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Una pillola: il segno della piattaforma e il testo, sul velo dell'inchiostro come le altre cose della scheda.
struct PillolaLegame: View {
    let piattaforma: LinkPlatform
    let testo: String
    var sopra = false

    var body: some View {
        HStack(spacing: 6) {
            GlifoPiattaforma(piattaforma: piattaforma, lato: 15)
                .foregroundStyle(sopra ? Tema.inchiostro : Tema.inchiostro2)
            Text(testo).carattere(12.5, .semi).foregroundStyle(Tema.inchiostro).lineLimit(1).truncationMode(.tail)
        }
        .padding(.horizontal, 11)
        .frame(height: 28)
        .frame(maxWidth: 170)
        .fixedSize(horizontal: true, vertical: false)
        .background(Tema.inchiostro.opacity(sopra ? 0.15 : 0.08), in: .capsule)
        .contentShape(.capsule)
        .animation(Tema.breve, value: sopra)
    }
}

/// Il cartellino di un link con l'anteprima: miniatura, sito, titolo e autore. Mentre la risposta non c'è, le stesse righe
/// vuote; se non c'è un'anteprima, solo dove porta.
private struct CartellinoLegame: View {
    let legame: Profilo.Legame
    let esito: AnteprimeLegami.Esito?

    var body: some View {
        let vista = legame.visualizzazione
        // raggio 16 fuori, distanza 6, quindi 10 dentro
        HStack(spacing: 10) {
            Group {
                if case .trovata(let anteprima) = esito, anteprima.miniatura != nil {
                    Copertina(url: anteprima.miniatura, raggio: 10)
                } else {
                    ZStack {
                        Tema.piano
                        GlifoPiattaforma(piattaforma: vista.platform, lato: 20).foregroundStyle(Tema.inchiostro3)
                    }
                    .clipShape(.rect(cornerRadius: 10, style: .continuous))
                }
            }
            .frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: 3) {
                switch esito {
                case .trovata(let anteprima):
                    Text(anteprima.sigla).carattere(11, .semi).foregroundStyle(Tema.inchiostro3).lineLimit(1)
                    Text(anteprima.titolo).carattere(13, .semi).foregroundStyle(Tema.inchiostro).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    if let autore = anteprima.autore { Text(autore).carattere(12).foregroundStyle(Tema.inchiostro2).lineLimit(1) }
                case .nessuna:
                    Text(vista.platform.displayName).carattere(11, .semi).foregroundStyle(Tema.inchiostro3).lineLimit(1)
                    Text(legame.testoPillola).carattere(13, .semi).foregroundStyle(Tema.inchiostro).lineLimit(1)
                    Text("Opens \(vista.host)").carattere(12).foregroundStyle(Tema.inchiostro2).lineLimit(1)
                default:
                    // si aspetta la risposta: righe vuote della stessa misura
                    Text(vista.platform.displayName).carattere(11, .semi).foregroundStyle(Tema.inchiostro3).lineLimit(1)
                    Capsule().fill(Tema.piano).frame(width: 140, height: 11)
                    Capsule().fill(Tema.piano).frame(width: 90, height: 10)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(6)
        .frame(maxHeight: .infinity)
        .background(Tema.fondo, in: .rect(cornerRadius: 16, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Tema.filo) }
        .shadow(color: .black.opacity(0.18), radius: 18, y: 8)
    }
}
