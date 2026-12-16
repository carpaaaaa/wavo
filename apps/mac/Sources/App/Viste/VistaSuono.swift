#if os(macOS)
import PlayerTap
#endif
import SwiftUI

/// Una curva pronta dell'equalizzatore, letta da `eq-presets.json` (lo stesso file su ogni piattaforma).
struct CurvaPronta: Identifiable, Decodable, Hashable {
    var id: String
    var it: String
    var en: String
    var db: [Double]
}

/// Le regolazioni del suono come le vede l'interfaccia.
@MainActor @Observable
final class Suono {
    enum Volume: String, CaseIterable {
        case no, basso, normale, alto

        var nome: String {
            switch self { case .no: "Off"; case .basso: "Quiet"; case .normale: "Normal"; case .alto: "Loud" }
        }
    }

    // si ricordano fra un avvio e l'altro: prima a ogni avvio tornavano quelle di serie
    var equalizzatore = true { didSet { salva() } }
    var guadagni: [Double] = Array(repeating: 0, count: 10) { didSet { salva() } }
    var curva: String? = "flat" { didSet { salva() } }
    /// Secondi di dissolvenza fra un brano e l'altro; zero è spenta davvero.
    var dissolvenza: Double = 6 { didSet { salva() } }
    var volume: Volume = .normale { didSet { salva() } }
    var albumSenzaPause = true { didSet { salva() } }
    var ricordaPerUscita = true { didSet { salva() } }
    /// L'equalizzatore anche sull'audio del lettore web: chiede il permesso di registrare l'audio del Mac. Spento di serie.
    var equalizzatoreWeb = UserDefaults.standard.bool(forKey: "eqWeb") {
        didSet { UserDefaults.standard.set(equalizzatoreWeb, forKey: "eqWeb") }
    }

    private(set) var curve: [CurvaPronta] = []
    static let bande = ["31", "62", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"]
    static let limite = 12.0

    init() {
        struct File: Decodable { var preset: [CurvaPronta] }
        if let url = Bundle.main.url(forResource: "eq-presets", withExtension: "json"),
           let dati = try? Data(contentsOf: url), let file = try? JSONDecoder().decode(File.self, from: dati) {
            curve = file.preset
        }
        carica()
    }

    /// Le regolazioni come stanno in UserDefaults (chiave `suono`).
    private struct Salvate: Codable {
        var equalizzatore: Bool
        var guadagni: [Double]
        var curva: String?
        var dissolvenza: Double
        var volume: String
        var albumSenzaPause: Bool
        var ricordaPerUscita: Bool
    }

    private static let chiave = "suono"
    /// Falso mentre si leggono quelle salvate: lì non si riscrive niente.
    @ObservationIgnored private var pronto = false

    private func carica() {
        defer { pronto = true }
        // gli scatti disegnano sempre con le regolazioni di serie
        guard !Server.fuoriSchermo, let dati = UserDefaults.standard.data(forKey: Self.chiave),
              let s = try? JSONDecoder().decode(Salvate.self, from: dati) else { return }
        equalizzatore = s.equalizzatore
        if s.guadagni.count == 10 { guadagni = s.guadagni.map { max(-Self.limite, min(Self.limite, $0)) } }
        curva = s.curva
        dissolvenza = max(0, min(12, s.dissolvenza))
        volume = Volume(rawValue: s.volume) ?? .normale
        albumSenzaPause = s.albumSenzaPause
        ricordaPerUscita = s.ricordaPerUscita
    }

    private func salva() {
        guard pronto, !Server.fuoriSchermo else { return }
        let s = Salvate(equalizzatore: equalizzatore, guadagni: guadagni, curva: curva, dissolvenza: dissolvenza,
                        volume: volume.rawValue, albumSenzaPause: albumSenzaPause, ricordaPerUscita: ricordaPerUscita)
        if let dati = try? JSONEncoder().encode(s) { UserDefaults.standard.set(dati, forKey: Self.chiave) }
    }

    func applica(_ pronta: CurvaPronta) {
        guadagni = pronta.db
        curva = pronta.id
    }

    func imposta(banda: Int, a valore: Double) {
        guadagni[banda] = (max(-Self.limite, min(Self.limite, valore)) * 2).rounded() / 2
        curva = nil
    }
}

/// La pagina del suono: equalizzatore con le curve pronte, dissolvenza, volume uniforme.
struct VistaSuono: View {
    @Environment(AppModel.self) private var app
    @Environment(Aspetto.self) private var aspetto
    @Environment(\.colorScheme) private var schema

    var body: some View {
        @Bindable var suono = app.suono
        ScrollView {
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text("Equalizer").carattere(15, .grassetto).foregroundStyle(Tema.inchiostro)
                        Spacer()
                        Toggle("Equalizer", isOn: $suono.equalizzatore)
                            .labelsHidden().toggleStyle(.switch).controlSize(.small).tint(aspetto.accentoTesto(schema))
                    }
                    FlussoParole(spazio: 6, interlinea: 6) {
                        ForEach(suono.curve) { pronta in
                            Button { withAnimation(Tema.molla) { suono.applica(pronta) } } label: {
                                Text(pronta.en)
                                    .carattere(12, .semi)
                                    .foregroundStyle(suono.curva == pronta.id ? Tema.fondo : Tema.inchiostro2)
                                    .padding(.horizontal, 12)
                                    .frame(height: 28)
                                    .background(suono.curva == pronta.id ? Tema.inchiostro : Tema.fondo, in: .capsule)
                                    .contentShape(.capsule)
                            }
                            .buttonStyle(Premuto())
                        }
                    }
                    Cursori(suono: suono, colore: aspetto.accentoTesto(schema))
                        .frame(height: 250)
                        .opacity(suono.equalizzatore ? 1 : 0.4)
                        .allowsHitTesting(suono.equalizzatore)
                }
                .padding(18)
                .background(Tema.piano, in: .rect(cornerRadius: Tema.raggio, style: .continuous))

                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Crossfade").carattere(13, .semi).foregroundStyle(Tema.inchiostro)
                            Spacer()
                            Text(suono.dissolvenza == 0 ? "Off" : "\(Int(suono.dissolvenza)) s")
                                .carattere(13).monospacedDigit().foregroundStyle(Tema.inchiostro2)
                        }
                        Slider(value: $suono.dissolvenza, in: 0...12, step: 1)
                            .controlSize(.small).tint(aspetto.accentoTesto(schema))
                            .accessibilityLabel("Crossfade")
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Normalize volume").carattere(13, .semi).foregroundStyle(Tema.inchiostro)
                        Segmenti(voci: Suono.Volume.allCases.map { ($0, $0.nome) }, scelta: $suono.volume)
                    }
                    riga("Gapless albums", "No crossfade within the same album", $suono.albumSenzaPause)
                    riga("Remember for each output", "Headphones and speakers each keep their own curve", $suono.ricordaPerUscita)
                    EqualizzatoreWeb(suono: suono, tap: app.tap, colore: aspetto.accentoTesto(schema))
                }
                .padding(18)
                .frame(width: 300)
                .background(Tema.piano, in: .rect(cornerRadius: Tema.raggio, style: .continuous))
            }
            .padding(.horizontal, Tema.margine)
            .padding(.top, 14)
            .padding(.bottom, Tema.sottoLettore)
        }
        .scrollIndicators(.never)
    }

    private func riga(_ titolo: String, _ sotto: String, _ valore: Binding<Bool>) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(titolo).carattere(13, .semi).foregroundStyle(Tema.inchiostro)
                Text(sotto).carattere(12).foregroundStyle(Tema.inchiostro2)
            }
            Spacer(minLength: 0)
            Toggle(titolo, isOn: valore).labelsHidden().toggleStyle(.switch).controlSize(.small).tint(aspetto.accentoTesto(schema))
        }
    }
}

/// I dieci cursori dell'equalizzatore, con la curva che li unisce.
struct Cursori: View {
    let suono: Suono
    let colore: Color

    var body: some View {
        GeometryReader { geo in
            let alto = geo.size.height - 26
            let passo = geo.size.width / 10
            let y: (Double) -> CGFloat = { alto / 2 - CGFloat($0 / Suono.limite) * (alto / 2 - 9) }
            ZStack(alignment: .topLeading) {
                Rectangle().fill(Tema.filo).frame(height: 1).offset(y: alto / 2)
                // la curva
                Path { p in
                    let punti = suono.guadagni.enumerated().map { CGPoint(x: (CGFloat($0.offset) + 0.5) * passo, y: y($0.element)) }
                    guard let primo = punti.first, let ultimo = punti.last else { return }
                    p.move(to: CGPoint(x: 0, y: primo.y))
                    p.addLine(to: primo)
                    for (a, b) in zip(punti, punti.dropFirst()) {
                        let m = (a.x + b.x) / 2
                        p.addCurve(to: b, control1: CGPoint(x: m, y: a.y), control2: CGPoint(x: m, y: b.y))
                    }
                    p.addLine(to: CGPoint(x: geo.size.width, y: ultimo.y))
                }
                .stroke(colore, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))

                ForEach(0..<10, id: \.self) { banda in
                    let x = (CGFloat(banda) + 0.5) * passo
                    Capsule().fill(Tema.filo).frame(width: 4, height: alto).position(x: x, y: alto / 2)
                    Circle().fill(Tema.inchiostro)
                        .frame(width: 14, height: 14)
                        .overlay { Circle().strokeBorder(Tema.piano, lineWidth: 3).frame(width: 20, height: 20) }
                        .position(x: x, y: y(suono.guadagni[banda]))
                    Text(Suono.bande[banda]).carattere(10.5, .semi).foregroundStyle(Tema.inchiostro3)
                        .position(x: x, y: alto + 16)
                    // l'area che si trascina: tutta la colonna
                    Color.clear.contentShape(.rect)
                        .frame(width: passo, height: alto)
                        .position(x: x, y: alto / 2)
                        .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                            let valore = Double((alto / 2 - g.location.y) / (alto / 2 - 9)) * Suono.limite
                            suono.imposta(banda: banda, a: valore)
                        })
                        .onTapGesture(count: 2) { withAnimation(Tema.molla) { suono.imposta(banda: banda, a: 0) } }
                        .accessibilityElement()
                        .accessibilityLabel("\(Suono.bande[banda]) hertz")
                        .accessibilityValue("\(suono.guadagni[banda], specifier: "%.1f") decibels")
                        .accessibilityAdjustableAction { verso in
                            suono.imposta(banda: banda, a: suono.guadagni[banda] + (verso == .increment ? 0.5 : -0.5))
                        }
                }
            }
        }
    }
}

/// Una scelta fra poche voci: il segno scivola sotto quella scelta.
struct Segmenti<Valore: Hashable>: View {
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
                    }
                }
                .padding(.horizontal, 3)
            }
        }
        .frame(height: 34)
        .background(Tema.fondo, in: .rect(cornerRadius: 10, style: .continuous))
    }
}

/// L'interruttore dell'equalizzatore sull'audio del lettore web, con il suo stato in una riga.
/// Senza permesso l'audio resta com'è: lo si dice, e un tasto apre le Impostazioni di Sistema al punto giusto.
struct EqualizzatoreWeb: View {
    @Bindable var suono: Suono
    let tap: TapController
    let colore: Color

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Equalizer on the web player").carattere(13, .semi).foregroundStyle(Tema.inchiostro)
                Text(stato).carattere(12).foregroundStyle(Tema.inchiostro2)
                if tap.state == .needsPermission {
                    Button("Open System Settings") { _ = tap.openPrivacySettings() }
                        .buttonStyle(.plain)
                        .carattere(12, .semi)
                        .foregroundStyle(colore)
                        .padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
            Toggle("Equalizer on the web player", isOn: $suono.equalizzatoreWeb)
                .labelsHidden().toggleStyle(.switch).controlSize(.small).tint(colore)
        }
    }

    private var stato: String {
        guard suono.equalizzatoreWeb else { return "Asks to record this Mac's audio, only its own" }
        switch tap.state {
        case .off, .starting: return "Starts with the next song from the web player"
        case .active: return "On"
        case .needsPermission: return "Allow System Audio Recording, then play a song"
        case .unavailable(let motivo): return motivo.isEmpty ? "Not available on this Mac" : motivo
        }
    }
}
