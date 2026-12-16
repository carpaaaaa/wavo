import SwiftUI

/// La classifica: una stagione è un mese. In cima il podio, sotto tutti gli altri; i badge dei primi dieci
/// arrivano solo quando il mese finisce. Ogni persona compare vestita come sul suo profilo (foto con anello e
/// decorazione, nome col suo carattere e il suo effetto); chi ha i bonus dei membri ha dietro la sua voce il banner e,
/// sul podio, il bordo della sua scheda. Con la finestra larga, a destra la lastra degli amici, come sulla Home.
struct VistaClassifica: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var fermo
    @AppStorage("riduciEffettiProfili") private var ridotti = false

    @State private var stagione: Stagione?
    @State private var passate: [String] = []
    /// `nil` è la stagione in corso.
    @State private var scelta: String?
    @State private var soloAmici = false
    @State private var avviso: String?

    private struct Richiesta: Hashable { var stagione: String?; var soloAmici: Bool }

    /// Il posto che la lastra degli amici (in alto a destra, sopra la pagina) occupa: lo stesso che le lascia la Home.
    private var destra: CGFloat { app.amiciInClassifica ? 286 : Tema.margine }
    /// Con la lastra accanto la classifica arriva fino a lei, senza vuoto in mezzo; da sola non va oltre i 1100 punti.
    private var larghezzaMassima: CGFloat { app.amiciInClassifica ? .infinity : 1100 }

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    testata
                    if let stagione {
                        if stagione.voci.isEmpty {
                            Text(soloAmici ? "None of your friends have listened this month yet." : "No one on the leaderboard yet.")
                                .carattere(13).foregroundStyle(Tema.inchiostro2)
                        } else {
                            podio(stagione)
                            elenco(stagione)
                        }
                    } else if let avviso {
                        RigaAvviso(avviso)
                    }
                }
                .frame(maxWidth: larghezzaMassima, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, Tema.margine)
                .padding(.trailing, destra)
                .padding(.top, 14)
                // se la mia riga è fissata in fondo, la lista le lascia il posto
                .padding(.bottom, Tema.sottoLettore + (fuoriLista == nil ? 0 : 64))
            }
            .scrollIndicators(.never)

            if let mia = fuoriLista { fissata(mia) }
        }
        // movimento ridotto del sistema o «Reduce profile effects» dell'app: anelli, neon, nomi e immagini fermi
        .environment(\.effettiSpenti, fermo || ridotti)
        .animation(Tema.molla, value: app.amiciInClassifica)
        .task(id: Richiesta(stagione: scelta, soloAmici: soloAmici)) { await carica() }
        .task {
            passate = (try? await app.servizi.sociale.stagioniPassate()) ?? []
            // per provare la pagina in uno stato preciso
            if let prova = Prova.valore("PROVA_STAGIONE") {
                if prova == "amici" { soloAmici = true } else { scelta = prova }
            }
        }
    }

    /// La mia voce quando non sono fra quelli elencati: resta in vista in fondo.
    private var fuoriLista: VoceClassifica? {
        guard let stagione, let mia = stagione.io, !stagione.voci.contains(where: { $0.persona.id == mia.persona.id }) else { return nil }
        return mia
    }

    // MARK: Testata

    /// Sul Mac titolo e comandi su una riga. Su iPhone i comandi vanno sotto: accanto al titolo gli lasciavano una
    /// colonna larga quasi zero, la frase diventava alta più di mille punti e la classifica finiva fuori dallo schermo.
    @ViewBuilder private var testata: some View {
        if Piattaforma.telefono {
            VStack(alignment: .leading, spacing: 16) {
                titoli
                HStack(spacing: 10) {
                    segmenti
                    Spacer(minLength: 0)
                    stagioniPassate
                }
            }
        } else {
            HStack(alignment: .bottom, spacing: 20) {
                titoli
                Spacer(minLength: 12)
                stagioniPassate
                segmenti
            }
        }
    }

    private var titoli: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(nomeMese).carattere(34, .extra, stretto: -0.03).foregroundStyle(Tema.inchiostro)
            Text(frase).carattere(13).foregroundStyle(Tema.inchiostro2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var stagioniPassate: some View {
        if !passate.isEmpty {
            MenuPillola(titolo: scelta == nil ? "Past seasons" : "Other seasons") {
                if scelta != nil {
                    Button("Back to this month") { scelta = nil }
                    Divider()
                }
                ForEach(passate, id: \.self) { id in
                    Button(Self.maiuscola(Badge.mese(id))) { scelta = id }
                }
            }
        }
    }

    private var segmenti: some View {
        SegmentiPiano(voci: [(false, "Everyone"), (true, "Friends")], scelta: $soloAmici)
            .frame(width: 168)
    }

    private var nomeMese: String {
        let id = stagione?.id ?? scelta ?? Self.questoMese()
        let intero = Self.maiuscola(Badge.mese(id))
        // l'anno si dice solo per le stagioni passate
        return stagione?.definitiva == true ? intero : String(intero.split(separator: " ").first ?? "")
    }

    private var frase: String {
        guard let stagione else { return " " }
        if stagione.definitiva {
            let primo = stagione.voci.first.map { $0.persona.amicizia == .io ? "You won" : "\($0.persona.nome) won" }
            return "Season closed. " + (primo.map { $0 + ": the top ten got their badges." } ?? "")
        }
        let giorni = max(0, Calendar.current.dateComponents([.day], from: Date(), to: stagione.fine).day ?? 0)
        let quanto = giorni == 0 ? "Last day." : (giorni == 1 ? "One day left." : "\(giorni) days left.")
        return quanto + " When the month ends the top ten get their badge, and keep it forever."
    }

    private static func maiuscola(_ testo: String) -> String { testo.prefix(1).uppercased() + testo.dropFirst() }

    /// `2026-11` per il mese di oggi: serve solo finché la stagione non è arrivata.
    private static func questoMese() -> String {
        let parti = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: Date())
        return String(format: "%04d-%02d", parti.year ?? 0, parti.month ?? 1)
    }

    // MARK: Podio

    /// Tre tessere piatte: il primo al centro, un po' più alto.
    private func podio(_ stagione: Stagione) -> some View {
        let primi = Array(stagione.voci.prefix(3))
        // lo spazio attorno alle foto che hanno una decorazione o un anello largo, uguale per le tre tessere: così il primo
        // resta il più alto anche quando il secondo o il terzo hanno una corona
        let spazio = primi.compactMap { voce in voce.aspetto.map { FotoVoce.sporge($0, lato: TesseraPodio.lato(voce)) } }.max() ?? 0
        return HStack(alignment: .bottom, spacing: 12) {
            if primi.count > 1 { gradino(primi[1], stagione, spazio) }
            if let primo = primi.first { gradino(primo, stagione, spazio) }
            if primi.count > 2 { gradino(primi[2], stagione, spazio) }
        }
    }

    private func gradino(_ voce: VoceClassifica, _ stagione: Stagione, _ spazio: CGFloat) -> some View {
        let badge = Badge(id: voce.posto == 1 ? "season_champion" : "season_podium", stagione: stagione.id, posto: voce.posto)
        // l'aura del bordo Shadow esce di una trentina di punti: passa dietro alle tessere accanto, non sopra
        return TesseraPodio(voce: voce, badge: badge, definitiva: stagione.definitiva, conBadge: !soloAmici, spazioFoto: spazio) { apri(voce.persona) }
            .zIndex(voce.aspetto?.bordoVisibile == .ombra ? 0 : 1)
    }

    // MARK: Elenco

    private func elenco(_ stagione: Stagione) -> some View {
        let resto = Array(stagione.voci.dropFirst(3).prefix(97))
        // pigra: le righe fuori dallo schermo non esistono, quindi i loro anelli e il neon non girano
        return LazyVStack(spacing: 2) {
            ForEach(resto) { voce in
                RigaClassifica(voce: voce) { apri(voce.persona) }
                // dopo il decimo finisce la zona dei badge
                if voce.posto == 10, resto.last?.posto != 10, !soloAmici {
                    Rectangle().fill(Tema.filo).frame(height: 1).padding(.vertical, 6).padding(.horizontal, 12)
                }
            }
        }
    }

    /// La mia riga, ferma in fondo sopra la barra del lettore; la lista le sfuma sotto.
    private func fissata(_ mia: VoceClassifica) -> some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [Tema.fondo.opacity(0), Tema.fondo], startPoint: .top, endPoint: .bottom).frame(height: 40)
            RigaClassifica(voce: mia) { app.vai(.profilo) }
                .frame(maxWidth: larghezzaMassima)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, Tema.margine)
                .padding(.trailing, destra)
                // sul Mac sopra la barra del lettore; su iPhone il bordo sicuro tiene già conto delle schede e del lettore
                .padding(.bottom, Piattaforma.telefono ? 10 : Tema.lettoreAltezza + 12)
                .background(Tema.fondo)
        }
        .allowsHitTesting(true)
    }

    private func apri(_ persona: Persona) {
        app.vai(persona.amicizia == .io ? .profilo : .persona(persona.handle))
    }

    private func carica() async {
        do {
            let nuova = try await app.servizi.sociale.classifica(stagione: scelta, soloAmici: soloAmici)
            withAnimation(Tema.breve) { stagione = nuova }
            avviso = nil
        } catch {
            avviso = error.localizedDescription
        }
    }
}

// MARK: - Le tessere del podio

/// Una tessera del podio: posto, foto, nome e @nome, ore, e il badge della stagione. La foto e il nome sono quelli del
/// profilo. Chi ha i bonus dei membri ha dietro il suo banner (fermo, con un velo scuro) e attorno il bordo della sua
/// scheda (Gold, Shadow o Neon, come sul profilo); il bordo dei membri prende il posto del filo che segna la mia
/// tessera, e allora sono io si legge dal numero del posto nel mio accento, come nelle righe.
struct TesseraPodio: View {
    let voce: VoceClassifica
    let badge: Badge
    let definitiva: Bool
    /// Il badge che avrà (o che ha avuto) lo dà la classifica di tutti, non quella fra amici.
    let conBadge: Bool
    /// Lo spazio sopra e sotto la foto (`FotoVoce.sporge`), lo stesso per le tre tessere.
    let spazioFoto: CGFloat
    let azione: () -> Void

    /// La foto: più grande per il primo.
    static func lato(_ voce: VoceClassifica) -> CGFloat { voce.posto == 1 ? 68 : 56 }

    @Environment(Aspetto.self) private var aspetto
    @Environment(\.colorScheme) private var schema

    private var primo: Bool { voce.posto == 1 }
    private var io: Bool { voce.persona.amicizia == .io }
    private var banner: URL? { voce.aspetto?.bannerInClassifica }
    private var bordo: TemaMembro? { voce.aspetto?.bordoVisibile }
    private var raggio: CGFloat { Tema.raggio }

    var body: some View {
        // sul banner la tessera è scura qualunque sia il tema, come la scheda del profilo con l'immagine dietro
        let scuro = banner != nil
        Button(action: azione) {
            VStack(spacing: 10) {
                Text("\(voce.posto)").carattere(13, .extra).monospacedDigit()
                    .foregroundStyle(io ? FondoVoce.accento(aspetto, schema, sulBanner: scuro) : (scuro ? Tema.inchiostro2 : Tema.inchiostro3))
                FotoVoce(voce: voce, lato: Self.lato(voce), dietro: scuro ? FondoVoce.bordoSulBanner : Tema.piano, spazio: spazioFoto)
                VStack(spacing: 1) {
                    NomeVoce(voce: voce, misura: primo ? 16 : 14, peso: .grassetto, stretto: -0.01)
                    Text("@" + voce.persona.handle).carattere(12).foregroundStyle(Tema.inchiostro2).lineLimit(1)
                }
                Text(voce.secondi.comeOre).carattere(13, .semi).monospacedDigit().foregroundStyle(Tema.inchiostro)
                if conBadge {
                    DisegnoBadge(id: badge.id, lato: 24)
                        .frame(width: 26, height: 26)
                        .opacity(definitiva ? 1 : 0.55)
                        .help(definitiva ? badge.aspetto.nome : "At the end of the month: \(badge.aspetto.nome)")
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 12)
            .padding(.top, primo ? 22 : 16)
            .padding(.bottom, 16)
            .background {
                if let banner {
                    FondoVoce(url: banner, velo: FondoVoce.veloTessera, raggio: raggio)
                } else {
                    RoundedRectangle(cornerRadius: raggio, style: .continuous).fill(Tema.piano)
                }
            }
            // il bordo dei membri come sul profilo: fuori dalla tessera (dietro) e, per Gold e Neon, un pezzo sopra
            .overlay {
                if let bordo {
                    BordoSchedaSopra(tema: bordo, raggio: raggio)
                } else if io {
                    RoundedRectangle(cornerRadius: raggio, style: .continuous).strokeBorder(aspetto.accentoTesto(schema), lineWidth: 1.5)
                }
            }
            .background { if let bordo { BordoScheda(tema: bordo, raggio: raggio) } }
            .contentShape(.rect)
            .environment(\.colorScheme, scuro ? .dark : schema)
        }
        .buttonStyle(Premuto())
        .fermoFuoriVista()
        .accessibilityLabel("\(voce.posto.ordinale) place, \(voce.persona.nome), \(voce.secondi.comeOre)" + (io ? ", that's you" : ""))
    }
}

// MARK: - Le righe

/// Una riga della classifica: posto, foto, nome e @nome, ore di ascolto a destra. La mia è in evidenza. Foto e nome sono
/// quelli del profilo; chi ha i bonus dei membri ha dietro la riga il suo banner, fermo, con un velo scuro.
struct RigaClassifica: View {
    let voce: VoceClassifica
    let azione: () -> Void

    @Environment(Aspetto.self) private var aspetto
    @Environment(\.colorScheme) private var schema
    @State private var sopra = false

    /// Il raggio della riga: quello del fondo che compare passandoci sopra, e del banner.
    static let raggio: CGFloat = 14

    var body: some View {
        let io = voce.persona.amicizia == .io
        let banner = voce.aspetto?.bannerInClassifica
        let scuro = banner != nil
        Button(action: azione) {
            HStack(spacing: 12) {
                Text("\(voce.posto)").carattere(13, .semi).monospacedDigit()
                    .foregroundStyle(io ? FondoVoce.accento(aspetto, schema, sulBanner: scuro) : (scuro ? Tema.inchiostro2 : Tema.inchiostro3))
                    .frame(width: 30, alignment: .trailing)
                FotoVoce(voce: voce, lato: 34, dietro: scuro ? FondoVoce.bordoSulBanner : (io || sopra ? Tema.piano : Tema.fondo))
                NomeVoce(voce: voce, misura: 13, peso: .semi)
                Text("@" + voce.persona.handle).carattere(12).foregroundStyle(Tema.inchiostro2).lineLimit(1)
                Spacer(minLength: 12)
                Text(voce.secondi.comeOre).carattere(13, io ? .semi : .medio).monospacedDigit()
                    .foregroundStyle(io || scuro ? Tema.inchiostro : Tema.inchiostro2)
            }
            .padding(.leading, 6).padding(.trailing, 14)
            .frame(height: 48)
            .background {
                if let banner {
                    // passandoci sopra il velo si apre appena, come il fondo delle altre righe che compare
                    FondoVoce(url: banner, velo: FondoVoce.veloRiga(sopra: sopra), raggio: Self.raggio, verso: .orizzontale)
                } else {
                    RoundedRectangle(cornerRadius: Self.raggio, style: .continuous).fill(Tema.piano.opacity(io || sopra ? 1 : 0))
                }
            }
            .contentShape(.rect)
            .environment(\.colorScheme, scuro ? .dark : schema)
        }
        .buttonStyle(.plain)
        .onHover { sopra = $0 }
        .fermoFuoriVista()
        .accessibilityLabel("\(voce.posto.ordinale) place, \(voce.persona.nome), \(voce.secondi.comeOre)" + (io ? ", that's you" : ""))
    }
}

// MARK: - L'aspetto delle voci

extension Profilo {
    /// Il banner dietro la voce in classifica: solo per chi ha i bonus dei membri (il server lo manda solo a loro; qui
    /// lo si controlla di nuovo, per i dati di prova e per la mia voce letta dal profilo).
    var bannerInClassifica: URL? { membro ? banner : nil }
}

extension TintaProfilo {
    /// Le stesse tinte con un altro bordo fra la foto e l'anello: nella classifica la foto non sta sulla scheda del
    /// profilo, ma sul piano, sul fondo o sul banner della voce, e il bordo prende quel colore.
    init(_ tinte: TintaProfilo, bordo: Color) {
        fondo = tinte.fondo
        inizio = tinte.inizio
        fine = tinte.fine
        schema = tinte.schema
        self.bordo = bordo
        nome = tinte.nome
        sfumatoNome = tinte.sfumatoNome
        rilievo = tinte.rilievo
        anello = tinte.anello
        lampo = tinte.lampo
    }
}

/// La foto di una voce com'è sul profilo (`FotoProfilo`): anello, temi dei membri e decorazione, alla misura della
/// classifica. `dietro` è il colore su cui sta la foto, per il bordo fra foto e anello. Senza l'aspetto (un server di
/// prima) la foto semplice di sempre.
struct FotoVoce: View {
    let voce: VoceClassifica
    let lato: CGFloat
    let dietro: Color
    /// Lo spazio sopra e sotto la foto; nullo, quello che chiede lei (`sporge`).
    var spazio: CGFloat? = nil

    @Environment(\.colorScheme) private var schema

    var body: some View {
        if let profilo = voce.aspetto {
            // le tinte col tema dell'app (o lo scuro del banner): qui il bianco e il nero non cambiano il tema della voce
            FotoProfilo(profilo: profilo, tinta: TintaProfilo(TintaProfilo(profilo, schema, seguiNeutri: false), bordo: dietro), lato: lato)
                .padding(.vertical, spazio ?? Self.sporge(profilo, lato: lato))
        } else {
            Avatar(url: voce.persona.foto, nome: voce.persona.nome, lato: lato, colore: Color(hex: voce.persona.colore))
        }
    }

    /// Quanto spazio in più chiede la foto sopra e sotto, oltre ai 10 punti fra lei e il testo del podio: le decorazioni
    /// escono fino a 20 unità da 88 (la corona 28, in alto, ma la si tratta uguale sopra e sotto), l'anello Shadow ha la
    /// parte forte dell'aura fino a una dozzina di punti, gli altri anelli 7. Nelle righe (34 punti) non serve: la foto
    /// sta nell'altezza della riga e quello che esce resta sopra al vuoto fra una riga e l'altra.
    static func sporge(_ profilo: Profilo, lato: CGFloat) -> CGFloat {
        guard lato > 40 else { return 0 }
        let k = lato / 88
        let figura: CGFloat = switch profilo.anello?.decorazione {
        case nil: 0
        case "crown": 28 * k
        default: 20 * k
        }
        let anello: CGFloat = profilo.temaAnelloVisibile == .ombra ? 12 : (profilo.anello == nil ? 0 : 7)
        return max(0, (max(figura, anello) - 10).rounded(.up))
    }
}

/// Il nome di una voce col carattere e l'effetto del profilo (`NomeProfilo`). Chi non li ha scelti tiene il nome di
/// sempre della classifica.
struct NomeVoce: View {
    let voce: VoceClassifica
    let misura: CGFloat
    let peso: Peso
    var stretto: CGFloat = 0

    @Environment(\.colorScheme) private var schema

    var body: some View {
        Group {
            if let profilo = voce.aspetto, profilo.effettoNome != .nessuno || profilo.carattereNome != .jakarta {
                NomeProfilo(testo: voce.persona.nome, effetto: profilo.effettoNome, carattere: profilo.carattereNome,
                            tinta: TintaProfilo(profilo, schema, seguiNeutri: false), misura: misura)
            } else {
                Text(voce.persona.nome).carattere(misura, peso, stretto: stretto).foregroundStyle(Tema.inchiostro).lineLimit(1)
            }
        }
        // un'altezza sola per tutti i caratteri: un nome in Serif o in Wide non fa più alta o più bassa la sua tessera
        .frame(height: (misura * 1.3).rounded(.up))
    }
}

/// Il fondo di una voce di chi ha i bonus: il suo banner, un fotogramma fermo (anche di un banner animato), ritagliato
/// per riempire, con un velo scuro perché posto, nome e minuti si leggano sopra qualunque immagine e in tutti e due i
/// temi. L'immagine si decodifica una volta alla misura della voce e resta in memoria per tutte le viste che la mostrano
/// (`Immagine`, `DepositoSequenze`). Angoli: quelli della voce, niente dentro con un raggio suo.
struct FondoVoce: View {
    let url: URL
    let velo: [Gradient.Stop]
    let raggio: CGFloat
    var verso: Verso = .verticale

    enum Verso { case verticale, orizzontale }

    /// Il colore del velo, lo stesso dell'immagine dietro tutta la scheda del profilo (`SfondoIntero`).
    static let colore = SfondoIntero.colore
    /// Il bordo fra la foto e il suo anello quando la foto sta sul banner: il velo quasi pieno, come sul profilo.
    static let bordoSulBanner = Color(hex: SfondoIntero.colore, alfa: 0.9)

    /// Il mio accento sul numero del posto: sul banner più chiaro, perché sul velo un accento pieno e scuro non si legge.
    static func accento(_ aspetto: Aspetto, _ schema: ColorScheme, sulBanner: Bool) -> Color {
        sulBanner ? aspetto.accentoTesto(.dark).mix(with: .white, by: 0.45) : aspetto.accentoTesto(schema)
    }

    /// La tessera del podio: il testo corre dall'alto in basso, quindi il velo si fa più scuro scendendo, dove stanno
    /// nome, ore e badge.
    static let veloTessera: [Gradient.Stop] = [.init(color: Color(hex: colore, alfa: 0.58), location: 0),
                                              .init(color: Color(hex: colore, alfa: 0.7), location: 0.3),
                                              .init(color: Color(hex: colore, alfa: 0.82), location: 1)]

    /// La riga: più scura a sinistra, dove stanno posto, foto e nome, e a destra sotto i minuti; più aperta in mezzo.
    static func veloRiga(sopra: Bool) -> [Gradient.Stop] {
        let meno = sopra ? 0.1 : 0
        return [.init(color: Color(hex: colore, alfa: 0.82 - meno), location: 0),
                .init(color: Color(hex: colore, alfa: 0.68 - meno), location: 0.5),
                .init(color: Color(hex: colore, alfa: 0.78 - meno), location: 1)]
    }

    var body: some View {
        Color(hex: Self.colore)
            .overlay { Immagine(url: url, anima: false) }
            .overlay {
                LinearGradient(stops: velo, startPoint: verso == .verticale ? .top : .leading,
                               endPoint: verso == .verticale ? .bottom : .trailing)
            }
            .clipShape(.rect(cornerRadius: raggio, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Gli effetti dei profili (il giro dei temi, la luce delle decorazioni, i nomi che si muovono, le immagini animate)
/// fermi quando la voce esce dallo scorrimento: il podio resta vivo anche scorrendo giù, e le righe che la lista tiene
/// pronte appena fuori dallo schermo non girano. Il neon si ferma già da sé.
private struct FermoFuoriVista: ViewModifier {
    @Environment(\.effettiSpenti) private var spenti
    @State private var inVista = true

    func body(content: Content) -> some View {
        content
            .environment(\.effettiSpenti, spenti || !inVista)
            .onScrollVisibilityChange(threshold: 0.01) { inVista = $0 }
    }
}

private extension View {
    func fermoFuoriVista() -> some View { modifier(FermoFuoriVista()) }
}
