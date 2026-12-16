#if os(macOS)
import AppKit
#else
import UIKit
#endif
import PlayerCloud
import PlayerModels
import SwiftUI
import UniformTypeIdentifiers

/// Modificare il profilo: a sinistra la scheda com'è mentre la si cambia, a destra i comandi, divisi per argomento.
struct FoglioModificaProfilo: View {
    enum Scheda: String, CaseIterable, Hashable {
        case identita, stato, aspetto, musica, badge, legami, riservatezza

        var nome: String {
            switch self {
            case .identita: "Identity"
            case .stato: "Note"
            case .aspetto: "Look"
            case .musica: "Music"
            case .badge: "Badges"
            case .legami: "Links"
            case .riservatezza: "Privacy"
            }
        }
    }

    /// Un legame mentre lo si scrive: l'indirizzo è ancora testo.
    struct LegameBozza: Identifiable, Hashable {
        let id = UUID()
        var tipo: String
        var testo: String
    }

    @Environment(AppModel.self) private var app
    @Environment(Aspetto.self) private var aspetto
    @Environment(\.colorScheme) private var schema
    @Environment(\.accessibilityReduceMotion) private var fermo
    @AppStorage("riduciEffettiProfili") private var ridotti = false

    /// La scheda con cui aprirsi la prossima volta (la finestra dei badge apre direttamente «Badges»).
    static var prossimaScheda: Scheda?

    @State private var scheda: Scheda = .identita
    @State private var pronto = false
    @State private var originale: Profilo?
    @State private var bozza = Profilo(nome: "", handle: "", bio: "", sfumatura: Coppia.tutte[0].tinte, badge: [], vetrina: [],
                                       amici: 0, oreStagione: 0, giorniDiFila: 0)
    @State private var riservatezza = Riservatezza()
    /// Le scelte come le ha date il server; nil se la lettura non è riuscita (allora `riservatezza` sono i valori di serie).
    @State private var riservatezzaLetta: Riservatezza?
    @State private var legami: [LegameBozza] = []
    @State private var discord = ""
    @State private var esitoHandle: EsitoHandle?
    @State private var avviso: String?
    @State private var attesa = false
    @State private var cercaBrano = ""
    @State private var brani: [Track] = []
    @State private var cercaDisco = ""
    @State private var dischi: [Album] = []
    @State private var indizio: String?
    /// Il file appena scelto che si sta ritagliando (foto, banner o immagine della scheda).
    @State private var daRitagliare: ImmagineDaRitagliare?
    /// «Whole card» scelto ma senza immagine ancora: si vedono la scelta dell'immagine e i cursori.
    @State private var interaScelta = false
    /// Cosa dire a chi non è membro dopo aver toccato un bonus chiuso.
    @State private var indizioMembri: String?

    var body: some View {
        HStack(spacing: 0) {
            // su iPhone l'anteprima non ci sta accanto: il profilo si vede salvando
            if !Piattaforma.telefono {
                anteprima
                    .frame(width: 336)
                Rectangle().fill(Tema.filo).frame(width: 1)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text("Edit profile").carattere(21, .grassetto, stretto: -0.02).foregroundStyle(Tema.inchiostro)
                    .padding(.bottom, 14)
                SegmentiPiano(voci: Scheda.allCases.map { ($0, $0.nome) }, scelta: $scheda)
                ScrollViewReader { riga in
                    ScrollView {
                        Group {
                            switch scheda {
                            case .identita: identita
                            // la nota veloce di 24 ore (lo stato con l'emoji non c'è più)
                            case .stato: ModificaVivo(vivo: $bozza.vivo)
                            case .aspetto: aspettoScheda
                            case .musica: musica
                            case .badge: badge
                            case .legami: legamiScheda
                            case .riservatezza: riservatezzaScheda
                            }
                        }
                        .padding(.vertical, 18)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Color.clear.frame(height: 1).id("fondo")
                    }
                    .scrollIndicators(.never)
                    // solo nelle prove (`PROVA_SCORRI=1`): il foglio si scorre fino in fondo, per vedere la parte che sta sotto;
                    // `PROVA_SCORRI=membri` si ferma ai bonus dei membri (bordo, anello, immagine dietro la scheda)
                    .task {
                        guard let dove = Prova.valore("PROVA_SCORRI") else { return }
                        try? await Task.sleep(for: .seconds(1.2))
                        if dove == "membri" { riga.scrollTo("membri", anchor: .top) } else { riga.scrollTo("fondo", anchor: .bottom) }
                    }
                }
                HStack(spacing: 8) {
                    if let avviso { RigaAvviso(avviso) }
                    Spacer(minLength: 8)
                    Pillola(titolo: "Cancel", quieta: true) { app.foglio = nil }
                    Pillola(titolo: attesa ? "One moment" : "Save", azione: salva)
                        .disabled(attesa || !pronto)
                }
                .padding(.top, 12)
            }
            .padding(20)
        }
        .misuraMac(880, 620)
        .background(Tema.fondo)
        // il ritaglio sta sopra il foglio, dentro di lui: un foglio sopra un foglio non si vedrebbe nelle prove
        .overlay {
            if let daRitagliare {
                RitaglioImmagine(immagine: daRitagliare, annulla: { self.daRitagliare = nil }) { file in
                    switch daRitagliare.forma {
                    case .foto: bozza.foto = file
                    case .banner: bozza.banner = file
                    case .scheda: bozza.sfondo = file
                    }
                    self.daRitagliare = nil
                }
                .transition(.opacity)
            }
        }
        .animation(fermo ? nil : Tema.breve, value: daRitagliare?.id)
        // le immagini animate si fermano con il movimento ridotto, anche quelle dei selettori
        .environment(\.effettiSpenti, fermo || ridotti)
        .task { await carica() }
        // il diritto ai bonus può cambiare col foglio aperto (membership presa nel browser, o finita): `Server.rileggiDiritto`
        // rimette il profilo nell'app, il foglio lo prende senza perdere quello che si sta cambiando
        .onChange(of: app.profilo?.membro) { _, _ in
            if let nuovo = app.profilo { prendiDiritto(da: nuovo) }
        }
    }

    /// Apre il ritaglio per un file appena scelto. Se il file non si legge come immagine, si usa così com'è.
    private func ritaglia(_ file: URL, _ forma: FormaRitaglio) {
        if let aperta = ImmagineDaRitagliare(file: file, forma: forma) { daRitagliare = aperta; return }
        switch forma {
        case .foto: bozza.foto = file
        case .banner: bozza.banner = file
        case .scheda: bozza.sfondo = file
        }
    }

    // MARK: Anteprima

    /// La scheda dal vivo: quello che si cambia a destra si vede subito qui. Il margine lascia posto all'aura del bordo.
    private var anteprima: some View {
        ScrollView {
            SchedaProfilo(profilo: bozza, larghezza: 290, legamiVivi: false)
                .environment(\.anteprimaScheda, true)
                .padding(.horizontal, 23)
                .padding(.vertical, 26)
        }
        .scrollIndicators(.never)
        .environment(\.effettiSpenti, fermo || ridotti)
        .clipped()
    }

    // MARK: Identità

    private var identita: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                SceltaImmagine(titolo: "Photo", url: $bozza.foto, tonda: true, ritaglia: { ritaglia($0, .foto) })
                    .frame(width: 96, alignment: .leading)
                SceltaImmagine(titolo: "Banner", url: $bozza.banner, ritaglia: { ritaglia($0, .banner) })
            }
            Text("Animated GIF, WebP and PNG work too. Photo up to 4 MB, banner up to 8 MB.")
                .carattere(12).foregroundStyle(Tema.inchiostro2).fixedSize(horizontal: false, vertical: true)
            voce("Name") { Campo(titolo: "The name others see", testo: $bozza.nome) }
            voce("@name", alto: true) {
                VStack(alignment: .leading, spacing: 6) {
                    Campo(titolo: "name", testo: $bozza.handle, prefisso: "@")
                    statoHandle.padding(.horizontal, 14)
                }
            }
            voce("Pronouns") { Campo(titolo: "How you'd like to be referred to", testo: $bozza.pronomi) }
            voce("Location") { Campo(titolo: "Where you are", testo: $bozza.luogo) }
            voce("Bio", alto: true) {
                TextField("A couple of lines about you and what you listen to", text: $bozza.bio, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(3...4)
                    .carattere(13)
                    .foregroundStyle(Tema.inchiostro)
                    .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 24)
                    .background(Tema.piano, in: .rect(cornerRadius: 16, style: .continuous))
                    .overlay(alignment: .bottomTrailing) {
                        Text("\(bozza.bio.count) of 190").carattere(11).monospacedDigit()
                            .foregroundStyle(bozza.bio.count >= 190 ? Tema.inchiostro : Tema.inchiostro3)
                            .padding(.trailing, 14).padding(.bottom, 8)
                    }
                    .accessibilityLabel("Bio")
            }
        }
        .onChange(of: bozza.bio) { _, nuova in if nuova.count > 190 { bozza.bio = String(nuova.prefix(190)) } }
        .onChange(of: bozza.handle) { _, nuovo in
            let pulito = nuovo.lowercased().filter { !$0.isWhitespace }
            if pulito != nuovo { bozza.handle = pulito }
        }
        .task(id: bozza.handle) { await controllaHandle() }
    }

    /// Sotto il nome con la chiocciola: le regole, oppure se quello nuovo è libero.
    @ViewBuilder private var statoHandle: some View {
        if bozza.handle == originale?.handle || bozza.handle.isEmpty {
            Text(RegoleHandle.inBreve).carattere(12).foregroundStyle(Tema.inchiostro2).fixedSize(horizontal: false, vertical: true)
        } else {
            switch esitoHandle {
            case .none: Text("Checking").carattere(12).foregroundStyle(Tema.inchiostro3)
            case .libero:
                HStack(spacing: 6) {
                    Icona("checkmark", misura: 10.5, peso: .bold).foregroundStyle(aspetto.accentoTesto(schema))
                    Text("@\(bozza.handle) is available. Two changes every 14 days.").carattere(12, .semi).foregroundStyle(Tema.inchiostro)
                }
            case .occupato: RigaAvviso("@\(bozza.handle) is already taken")
            case .riservato: RigaAvviso("This name can't be used")
            case .nonValido(let difetto): RigaAvviso(difetto)
            }
        }
    }

    // MARK: Aspetto

    /// Colore della scheda, nome e anello. Il colore si sceglie solo come tinta: la luce la mette l'app, per tema.
    private var aspettoScheda: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 10) {
                titoletto("Color")
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 8), spacing: 8) {
                    ForEach(Coppia.tutte) { coppia in
                        TesseraCoppia(coppia: coppia, scelta: bozza.sfumatura == coppia.tinte) {
                            withAnimation(Tema.breve) { bozza.sfumatura = coppia.tinte }
                        }
                    }
                }
                HStack(spacing: 8) {
                    Text("Direction").carattere(12.5).foregroundStyle(Tema.inchiostro2)
                    Spacer(minLength: 8)
                    ForEach([90.0, 135, 180, 225], id: \.self) { gradi in
                        let scelto = Int(bozza.verso.rounded()) == Int(gradi)
                        Button { withAnimation(Tema.breve) { bozza.verso = gradi } } label: {
                            // la freccia di base punta in basso a destra: 135 gradi
                            Icona("arrow.down.right", misura: 12, peso: .semibold)
                                .rotationEffect(.degrees(gradi - 135))
                                .foregroundStyle(scelto ? Tema.fondo : Tema.inchiostro2)
                                .frame(width: 32, height: 32)
                                .background(scelto ? Tema.inchiostro : Tema.piano, in: .rect(cornerRadius: 10, style: .continuous))
                                .contentShape(.rect)
                        }
                        .buttonStyle(Premuto())
                        .accessibilityLabel("Direction \(Int(gradi)) degrees")
                        .accessibilityAddTraits(scelto ? .isSelected : [])
                    }
                }
                rigaColore("From", 0)
                rigaColore("To", 1)
                rigaPeso
            }

            VStack(alignment: .leading, spacing: 10) {
                titoletto("Name")
                SegmentiPiano(voci: Profilo.CarattereNome.allCases.map { ($0, $0.nome) }, scelta: $bozza.carattereNome)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 7), spacing: 6) {
                    ForEach(Profilo.EffettoNome.allCases, id: \.self) { effetto in
                        TesseraEffetto(effetto: effetto, carattere: bozza.carattereNome, tinta: TintaProfilo(bozza, schema, seguiNeutri: false),
                                       scelto: bozza.effettoNome == effetto) {
                            withAnimation(Tema.breve) { bozza.effettoNome = effetto }
                        }
                    }
                }
            }

            bordoScheda.id("membri")
            anelloFoto
            sfondoScheda
            decorazioniFoto
        }
        .animation(Tema.breve, value: indizioMembri)
    }

    // MARK: Bonus dei membri

    /// Il bordo della scheda: None e i tre temi dei membri. Per chi non è membro i temi hanno il lucchetto.
    private var bordoScheda: some View {
        VStack(alignment: .leading, spacing: 10) {
            titoloMembri("Plate border")
            HStack(spacing: 8) {
                ChipScelta(titolo: "None", scelta: bozza.bordo == nil) { withAnimation(Tema.breve) { bozza.bordo = nil } }
                ForEach(TemaMembro.allCases, id: \.self) { tema in
                    ChipScelta(titolo: tema.nome, tema: tema, scelta: bozza.bordo == tema, chiusa: !bozza.membro) {
                        guard soloMembri(tema.nome) else { return }
                        withAnimation(Tema.breve) { bozza.bordo = tema }
                    }
                }
            }
        }
    }

    /// L'anello della foto: None, Line, Double col loro colore, e sotto i tre temi dei membri, scelti a parte dal bordo.
    private var anelloFoto: some View {
        let anello = bozza.anello
        let modo = anello?.tema != nil ? -1 : (anello == nil || anello?.linea == false ? 0 : (anello?.doppio == true ? 2 : 1))
        return VStack(alignment: .leading, spacing: 10) {
            titoletto("Photo ring")
            HStack(spacing: 8) {
                ChipScelta(titolo: "None", scelta: modo == 0) { sceglieAnello(0) }
                ChipScelta(titolo: "Line", scelta: modo == 1) { sceglieAnello(1) }
                ChipScelta(titolo: "Double", scelta: modo == 2) { sceglieAnello(2) }
                if modo > 0 {
                    SceltaAnello(hex: Binding(get: { bozza.anello?.colore ?? coloreAnelloProfilo },
                                              set: { nuovo in bozza.anello?.colore = nuovo }),
                                 diProfilo: coloreAnelloProfilo)
                        .padding(.leading, 4)
                }
            }
            HStack(spacing: 8) {
                ForEach(TemaMembro.allCases, id: \.self) { tema in
                    ChipScelta(titolo: tema.nome, tema: tema, scelta: anello?.tema == tema, chiusa: !bozza.membro) {
                        guard soloMembri(tema.nome) else { return }
                        withAnimation(Tema.breve) {
                            var nuovo = bozza.anello ?? Profilo.Anello(colore: coloreAnelloProfilo)
                            nuovo.tema = tema
                            nuovo.linea = true
                            nuovo.doppio = false
                            bozza.anello = nuovo
                        }
                    }
                }
                if !bozza.membro { CartellinoMembri() }
            }
        }
    }

    private func sceglieAnello(_ modo: Int) {
        withAnimation(Tema.breve) {
            if modo == 0 {
                // senza linea, ma con una decorazione scelta, l'anello resta per il colore
                if bozza.anello?.decorazione != nil { bozza.anello?.linea = false; bozza.anello?.tema = nil } else { bozza.anello = nil }
            } else {
                var anello = bozza.anello ?? Profilo.Anello(colore: coloreAnelloProfilo)
                anello.tema = nil
                anello.linea = true
                anello.doppio = modo == 2
                bozza.anello = anello
            }
        }
    }

    /// L'immagine dietro tutta la scheda: «Banner only» (com'è oggi) o «Whole card», con l'immagine, il velo e la sfocatura.
    private var sfondoScheda: some View {
        let intera = interaScelta || bozza.sfondo != nil
        return VStack(alignment: .leading, spacing: 10) {
            titoloMembri("Background")
            HStack(spacing: 8) {
                ChipScelta(titolo: "Banner only", scelta: !intera) {
                    withAnimation(Tema.breve) { interaScelta = false; bozza.sfondo = nil }
                }
                ChipScelta(titolo: "Whole card", scelta: intera, chiusa: !bozza.membro) {
                    guard soloMembri("The whole card image") else { return }
                    withAnimation(Tema.breve) {
                        interaScelta = true
                        if bozza.sfondo == nil, bozza.schedaOpacita >= 0.99 { bozza.schedaOpacita = SfondoIntero.veloDiBase }
                    }
                }
            }
            if intera, bozza.membro {
                HStack(alignment: .top, spacing: 14) {
                    SceltaImmagine(titolo: "Image", url: $bozza.sfondo, altezza: 112, ritaglia: { ritaglia($0, .scheda) })
                        .frame(width: 112)
                    VStack(alignment: .leading, spacing: 12) {
                        rigaCursore("Veil", valore: $bozza.schedaOpacita, in: 0.2...1, testo: "\(Int((bozza.schedaOpacita * 100).rounded()))%")
                        rigaCursore("Blur", valore: $bozza.schedaSfocatura, in: 0...40, testo: "\(Int(bozza.schedaSfocatura.rounded()))")
                        Text(bozza.sfondo == nil ? "Choose an image: it covers the whole card. Animated GIF and WebP work too, up to 8 MB."
                                                 : "The veil keeps your name and bio easy to read.")
                            .carattere(12).foregroundStyle(Tema.inchiostro2).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .transition(.opacity)
            }
            notaMembri
        }
    }

    /// Una riga con un nome, il cursore piatto e il valore.
    private func rigaCursore(_ titolo: String, valore: Binding<Double>, in intervallo: ClosedRange<Double>, testo: String) -> some View {
        HStack(spacing: 10) {
            Text(titolo).carattere(12.5).foregroundStyle(Tema.inchiostro2).frame(width: 40, alignment: .leading)
            CursorePiatto(valore: valore, intervallo: intervallo, etichetta: titolo)
            Text(testo).carattere(12, .semi).monospacedDigit().foregroundStyle(Tema.inchiostro2).frame(width: 38, alignment: .trailing)
        }
    }

    /// Un titolo di sezione con, per chi non è membro, il cartellino «Members».
    private func titoloMembri(_ testo: String) -> some View {
        HStack(spacing: 8) {
            titoletto(testo)
            if !bozza.membro { CartellinoMembri() }
        }
    }

    /// Sotto i bonus: per chi li ha da dove vengono, per chi non li ha come averli (Buy Me a Coffee).
    @ViewBuilder private var notaMembri: some View {
        if bozza.membro {
            Text(bozza.badgeOttenuti.contains { $0.id == "founder" } ? "Unlocked: you're a founder."
                 : bozza.badgeOttenuti.contains { $0.id == "founder_friend" } ? "Unlocked: you're a GOAT."
                 : "Unlocked with your membership. Thank you.")
                .carattere(12.5, .semi).foregroundStyle(CartellinoMembri.oro)
        } else {
            HStack(alignment: .center, spacing: 10) {
                Text(indizioMembri ?? "Borders, ring themes and the whole card image come with a Buy Me a Coffee membership, any tier.")
                    .carattere(12.5).foregroundStyle(Tema.inchiostro2).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Pillola(titolo: "Become a member", quieta: true) { app.apriPaginaMembri() }
            }
        }
    }

    /// Vero se si può scegliere un bonus; se no lo dice e apre Buy Me a Coffee.
    private func soloMembri(_ cosa: String) -> Bool {
        guard !bozza.membro else { return true }
        indizioMembri = "\(cosa) is for members. Opening Buy Me a Coffee."
        if Prova.valore("PROVA_SCHEDA") == nil { app.apriPaginaMembri() }
        return false
    }

    // MARK: Decorazioni

    /// Le decorazioni della foto: una griglia di tessere, quelle chiuse con il lucchetto e, toccandole, cosa serve per aprirle.
    private var decorazioniFoto: some View {
        let scelta = bozza.anello?.decorazione
        return VStack(alignment: .leading, spacing: 10) {
            titoletto("Photo decoration")
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                TesseraDecorazione(decorazione: nil, aperta: true, scelta: scelta == nil) { sceglieDecorazione(nil) }
                ForEach(AvatarDecoration.catalogue, id: \.rawValue) { decorazione in
                    TesseraDecorazione(decorazione: decorazione, aperta: bozza.puoUsare(decorazione), scelta: scelta == decorazione.rawValue) {
                        sceglieDecorazione(decorazione)
                    }
                }
            }
            if let indizio {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Icona("lock", misura: 11, peso: .semibold)
                    Text(indizio).carattere(12.5, .semi).fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(Tema.inchiostro)
                .transition(.opacity)
            }
        }
        .animation(Tema.breve, value: indizio)
    }

    private func sceglieDecorazione(_ decorazione: AvatarDecoration?) {
        guard let decorazione else {
            indizio = nil
            if bozza.anello?.linea == false { bozza.anello = nil } else { bozza.anello?.decorazione = nil }
            return
        }
        guard bozza.puoUsare(decorazione) else {
            // chiusa: non si sceglie, si dice cosa serve
            indizio = "\(decorazione.nome) needs: \(decorazione.requisito ?? "a badge")."
            return
        }
        indizio = nil
        withAnimation(Tema.breve) {
            var anello = bozza.anello ?? Profilo.Anello(colore: coloreAnelloProfilo, linea: false)
            anello.decorazione = decorazione.rawValue
            bozza.anello = anello
        }
    }

    /// Il colore dell'anello che viene dalle tinte, come lo disegnava la scheda prima della scelta: il primo campione.
    private var coloreAnelloProfilo: UInt32 { TintaProfilo(bozza, schema).anello.esadecimale }

    private func titoletto(_ testo: String) -> some View {
        Text(testo).carattere(13, .semi).foregroundStyle(Tema.inchiostro)
    }

    /// Una riga del colore: il cursore della tinta e, accanto, il bianco e il nero, che non sono tinte.
    private func rigaColore(_ titolo: String, _ posto: Int) -> some View {
        let attuale = bozza.sfumatura.indices.contains(posto) ? Oklch(hex: bozza.sfumatura[posto]) : nil
        let neutro = attuale.map(TintaProfilo.neutro) ?? false
        return HStack(spacing: 12) {
            CursoreTinta(titolo: titolo, tinta: tintaScelta(posto), spento: neutro)
            // accanto alla tinta i grigi: dal bianco al nero, passando per tutti quelli in mezzo
            CursoreGrigio(titolo: titolo, grigio: grigioScelto(posto), spento: !neutro)
                .frame(width: 124)
        }
    }

    /// Il grigio di uno dei due colori, da 0 (bianco) a 1 (nero), per il cursore dei grigi.
    private func grigioScelto(_ posto: Int) -> Binding<Double> {
        Binding(
            get: {
                guard bozza.sfumatura.indices.contains(posto) else { return 0 }
                let hex = bozza.sfumatura[posto]
                return 1 - Double((hex >> 8) & 0xFF) / 255
            },
            set: { posizione in
                let v = UInt32((min(1, max(0, 1 - posizione)) * 255).rounded())
                imposta((v << 16) | (v << 8) | v, posto, anima: false)
            })
    }

    /// Il peso dei due colori: quanta parte della scheda copre il primo (`theme.mix`).
    private var rigaPeso: some View {
        let tinta = TintaProfilo(bozza, schema, seguiNeutri: false)
        let colori = [tinta.fondo.first?.color ?? .clear, tinta.fondo.last?.color ?? .clear]
        return HStack(spacing: 12) {
            Text("Balance").carattere(12.5).foregroundStyle(Tema.inchiostro2).frame(width: 52, alignment: .leading)
            CursorePeso(mix: $bozza.mix, colori: colori)
            Text("\(bozza.mix) / \(100 - bozza.mix)").carattere(12, .semi).monospacedDigit().foregroundStyle(Tema.inchiostro2)
                .frame(width: 58, alignment: .trailing)
        }
    }

    private func imposta(_ colore: UInt32, _ posto: Int, anima: Bool = true) {
        var colori = bozza.sfumatura
        while colori.count < 2 { colori.append(colori.last ?? Coppia.tutte[0].tinte[0]) }
        colori[posto] = colore
        withAnimation(anima ? Tema.breve : nil) { bozza.sfumatura = Array(colori.prefix(2)) }
    }

    /// La tinta di uno dei due colori, per i cursori: girandola si sceglie un colore a mano.
    private func tintaScelta(_ posto: Int) -> Binding<Double> {
        Binding(
            get: {
                let colori = bozza.sfumatura
                return colori.indices.contains(posto) ? Oklch(hex: colori[posto]).h : 0
            },
            set: { tinta in
                var colori = bozza.sfumatura
                while colori.count < 2 { colori.append(colori.last ?? Coppia.tutte[0].tinte[0]) }
                colori[posto] = Oklch.campione(tinta).hex
                bozza.sfumatura = Array(colori.prefix(2))
            })
    }

    // MARK: Musica

    private var musica: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Profile songs").carattere(13, .semi).foregroundStyle(Tema.inchiostro)
                if !bozza.inni.isEmpty {
                    // le canzoni scelte, nell'ordine in cui compaiono sulla scheda
                    VStack(spacing: 0) {
                        ForEach(Array(bozza.inni.enumerated()), id: \.element.id) { posto, inno in
                            if posto > 0 { Rectangle().fill(Tema.filo).frame(height: 1).padding(.leading, 52) }
                            HStack(spacing: 6) {
                                RigaBranoBreve(brano: inno, lato: 36, raggio: 8)
                                PulsanteIcona(nome: "chevron.up", etichetta: "Move \(inno.title) up", misura: 11, lato: 24,
                                              colore: posto == 0 ? Tema.inchiostro3.opacity(0.5) : Tema.inchiostro2) { spostaInno(posto, di: -1) }
                                    .disabled(posto == 0)
                                PulsanteIcona(nome: "chevron.down", etichetta: "Move \(inno.title) down", misura: 11, lato: 24,
                                              colore: posto == bozza.inni.count - 1 ? Tema.inchiostro3.opacity(0.5) : Tema.inchiostro2) { spostaInno(posto, di: 1) }
                                    .disabled(posto == bozza.inni.count - 1)
                                PulsanteIcona(nome: "xmark", etichetta: "Remove \(inno.title)", misura: 10, lato: 24) {
                                    withAnimation(Tema.molla) { bozza.inni.removeAll { $0.id == inno.id } }
                                }
                            }
                            .padding(.leading, 6).padding(.trailing, 8).padding(.vertical, 6)
                        }
                    }
                    .background(Tema.piano, in: .rect(cornerRadius: 14, style: .continuous))
                }
                if bozza.inni.count < 3 {
                    Campo(titolo: bozza.inni.isEmpty ? "Search for a song" : "Search for another song", testo: $cercaBrano, icona: "magnifyingglass")
                    ForEach(brani.filter { brano in !bozza.inni.contains { $0.id == brano.id } }.prefix(4)) { brano in
                        HStack(spacing: 10) {
                            RigaBranoBreve(brano: brano, lato: 36, raggio: 8)
                            pillolina("Add") {
                                withAnimation(Tema.breve) { bozza.inni.append(brano); cercaBrano = ""; brani = [] }
                            }
                            .accessibilityLabel("Add \(brano.title) to your profile songs")
                        }
                        .padding(.horizontal, 6)
                    }
                } else {
                    Text("Three songs is the limit. Remove one to add another.").carattere(12.5).foregroundStyle(Tema.inchiostro2)
                }
            }
            .task(id: cercaBrano) {
                guard let trovati = await cerca(cercaBrano) else { return }
                brani = trovati.brani
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("Showcase").carattere(13, .semi).foregroundStyle(Tema.inchiostro)
                if !bozza.vetrina.isEmpty {
                    HStack(spacing: 10) {
                        ForEach(bozza.vetrina.prefix(6)) { album in
                            DiscoInVetrina(album: album) {
                                withAnimation(Tema.breve) { bozza.vetrina.removeAll { $0.id == album.id } }
                            }
                        }
                    }
                    .padding(.top, 4)
                }
                if bozza.vetrina.count < 6 {
                    Campo(titolo: "Search for an album to showcase", testo: $cercaDisco, icona: "magnifyingglass")
                    ForEach(dischi.filter { disco in !bozza.vetrina.contains { $0.id == disco.id } }.prefix(4)) { disco in
                        HStack(spacing: 10) {
                            Copertina(url: disco.artwork, raggio: 8).frame(width: 36, height: 36)
                            DueRighe(sopra: disco.title, sotto: disco.artistLine).frame(maxWidth: .infinity, alignment: .leading)
                            pillolina("Add") { withAnimation(Tema.breve) { bozza.vetrina.append(disco) } }
                                .accessibilityLabel("Add \(disco.title) to the showcase")
                        }
                        .padding(.horizontal, 6)
                    }
                } else {
                    Text("The showcase is full: six albums. Remove one to add another.").carattere(12.5).foregroundStyle(Tema.inchiostro2)
                }
            }
            .task(id: cercaDisco) {
                guard let trovati = await cerca(cercaDisco) else { return }
                dischi = trovati.album
            }
        }
    }

    /// Cerca nel catalogo quando la scrittura si ferma. `nil` se nel frattempo si è scritto altro.
    private func cerca(_ testo: String) async -> RisultatiRicerca? {
        let pulito = testo.trimmingCharacters(in: .whitespaces)
        guard pulito.count >= 2 else { return RisultatiRicerca() }
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return nil }
        let trovati = (try? await app.servizi.catalogo.cerca(pulito)) ?? RisultatiRicerca()
        return Task.isCancelled ? nil : trovati
    }

    private func pillolina(_ titolo: String, _ azione: @escaping () -> Void) -> some View {
        Button(action: azione) {
            Text(titolo).carattere(12, .grassetto)
                .foregroundStyle(Tema.inchiostro)
                .padding(.horizontal, 12).frame(height: 28)
                .background(Tema.piano, in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(Premuto())
    }

    // MARK: Badge

    private var badge: some View {
        let tutti = bozza.badgeOttenuti.isEmpty ? bozza.badge : bozza.badgeOttenuti
        let altri = tutti.filter { uno in !bozza.badge.contains { $0.chiave == uno.chiave } }
        return VStack(alignment: .leading, spacing: 10) {
            Text("Shown on your profile").carattere(13, .semi).foregroundStyle(Tema.inchiostro)
            if bozza.badge.isEmpty {
                Text("None. Choose below which ones to show, up to six.").carattere(12.5).foregroundStyle(Tema.inchiostro2)
            }
            ForEach(Array(bozza.badge.enumerated()), id: \.element.chiave) { posto, uno in
                rigaBadge(uno) {
                    PulsanteIcona(nome: "chevron.up", etichetta: "Move \(uno.aspetto.nome) up", misura: 11, lato: 24,
                                  colore: posto == 0 ? Tema.inchiostro3.opacity(0.5) : Tema.inchiostro2) { spostaBadge(posto, di: -1) }
                        .disabled(posto == 0)
                    PulsanteIcona(nome: "chevron.down", etichetta: "Move \(uno.aspetto.nome) down", misura: 11, lato: 24,
                                  colore: posto == bozza.badge.count - 1 ? Tema.inchiostro3.opacity(0.5) : Tema.inchiostro2) { spostaBadge(posto, di: 1) }
                        .disabled(posto == bozza.badge.count - 1)
                    PulsanteIcona(nome: "xmark", etichetta: "Hide \(uno.aspetto.nome)", misura: 10, lato: 24) {
                        withAnimation(Tema.molla) { bozza.badge.removeAll { $0.chiave == uno.chiave } }
                    }
                }
            }
            if !altri.isEmpty {
                Text("Your other badges").carattere(13, .semi).foregroundStyle(Tema.inchiostro).padding(.top, 10)
                ForEach(altri, id: \.chiave) { uno in
                    rigaBadge(uno) {
                        pillolina("Show") { withAnimation(Tema.molla) { bozza.badge.append(uno) } }
                            .disabled(bozza.badge.count >= 6)
                            .opacity(bozza.badge.count >= 6 ? 0.4 : 1)
                            .accessibilityLabel("Show \(uno.aspetto.nome)")
                    }
                }
            }
        }
    }

    private func rigaBadge(_ uno: Badge, @ViewBuilder _ azioni: () -> some View) -> some View {
        HStack(spacing: 10) {
            DisegnoBadge(id: uno.id, livello: uno.livello, lato: 24)
                .frame(width: 28, height: 28)
            DueRighe(sopra: uno.aspetto.nome + (uno.stagione.map { ", " + Badge.mese($0) } ?? ""), sotto: uno.aspetto.spiegazione)
                .frame(maxWidth: .infinity, alignment: .leading)
            azioni()
        }
        .frame(height: 38)
    }

    private func spostaInno(_ posto: Int, di passo: Int) {
        let arrivo = posto + passo
        guard bozza.inni.indices.contains(posto), bozza.inni.indices.contains(arrivo) else { return }
        withAnimation(Tema.molla) { bozza.inni.swapAt(posto, arrivo) }
    }

    private func spostaBadge(_ posto: Int, di passo: Int) {
        let arrivo = posto + passo
        guard bozza.badge.indices.contains(posto), bozza.badge.indices.contains(arrivo) else { return }
        withAnimation(Tema.molla) { bozza.badge.swapAt(posto, arrivo) }
    }

    // MARK: Legami

    /// L'indirizzo scritto, se è un https che si può aprire.
    private func indirizzo(_ testo: String) -> URL? {
        guard let url = URL(string: testo.trimmingCharacters(in: .whitespaces)), url.scheme == "https", url.host() != nil else { return nil }
        return url
    }

    private var legamiScheda: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach($legami) { $legame in
                let url = indirizzo(legame.testo)
                let vista = url.map(LinkInfo.describe)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        // il segno cambia da solo mentre si scrive: la piattaforma si legge dall'indirizzo
                        GlifoPiattaforma(piattaforma: vista?.platform ?? .website, lato: 16)
                            .foregroundStyle(vista == nil ? Tema.inchiostro3 : Tema.inchiostro)
                            .frame(width: 34, height: 34)
                            .background(Tema.piano, in: .circle)
                        Campo(titolo: "https://", testo: $legame.testo)
                        PulsanteIcona(nome: "xmark", etichetta: "Remove this link", misura: 10, lato: 24) {
                            withAnimation(Tema.molla) { legami.removeAll { $0.id == legame.id } }
                        }
                    }
                    // come comparirà sulla scheda
                    if let vista {
                        Text(vista.handle.map { "\($0) on \(vista.platform.displayName)" } ?? (vista.platform == .website ? vista.host
                             : vista.canPreview ? "\(vista.platform.displayName), with a preview" : "\(vista.platform.displayName) link"))
                            .carattere(12).foregroundStyle(Tema.inchiostro2).lineLimit(1)
                            .padding(.leading, 42)
                    } else if !legame.testo.trimmingCharacters(in: .whitespaces).isEmpty {
                        Text("Needs an address that starts with https://").carattere(12).foregroundStyle(Tema.inchiostro2).padding(.leading, 42)
                    }
                }
            }
            if legami.count < 6 {
                Pillola(titolo: "Add a link", quieta: true) {
                    withAnimation(Tema.molla) { legami.append(LegameBozza(tipo: "sito", testo: "")) }
                }
            }
            Text("Up to six, only addresses that start with https. YouTube, Spotify and SoundCloud links show a preview when someone points at them.")
                .carattere(12.5).foregroundStyle(Tema.inchiostro2).fixedSize(horizontal: false, vertical: true)
            voce("Discord") { Campo(titolo: "Your name on Discord", testo: $discord, icona: "bubble.left") }
                .padding(.top, 12)
        }
    }

    // MARK: Riservatezza

    private var riservatezzaScheda: some View {
        VStack(alignment: .leading, spacing: 16) {
            RigaInterruttore(titolo: "Share what I listen to", sotto: "Friends see the current song", valore: $riservatezza.condividiAscolto)
            RigaInterruttore(titolo: "Private session", sotto: "For a while nothing shows or counts toward the leaderboard", valore: $riservatezza.sessionePrivata)
            RigaInterruttore(titolo: "Appear on the leaderboard", sotto: "Without it you still listen, but your name isn't there", valore: $riservatezza.inClassifica)
            RigaInterruttore(titolo: "Show profile views", sotto: "Everyone sees the number next to the eye", valore: $riservatezza.mostraVisite)
            RigaInterruttore(titolo: "Appear in search", sotto: "Without it, only people who know your @name can add you", valore: $riservatezza.trovabile)
            RigaInterruttore(titolo: "Share my taste", sotto: "People see how much your music matches theirs: top artists and genres, nothing else", valore: $riservatezza.condividiGusti)
            VStack(alignment: .leading, spacing: 8) {
                Text("Who sees my taste").carattere(13, .semi).foregroundStyle(Tema.inchiostro)
                SegmentiPiano(voci: [(false, "Friends"), (true, "Everyone")], scelta: $riservatezza.gustiATutti)
                    .frame(width: 260)
            }
            .disabled(!riservatezza.condividiGusti)
            .opacity(riservatezza.condividiGusti ? 1 : 0.45)
            VStack(alignment: .leading, spacing: 8) {
                Text("Who can send you friend requests").carattere(13, .semi).foregroundStyle(Tema.inchiostro)
                SegmentiPiano(voci: [(Riservatezza.Richieste.tutti, "Everyone"), (.amiciDiAmici, "Friends of friends"), (.nessuno, "No one")],
                              scelta: $riservatezza.richieste)
                    .frame(width: 390)
            }
        }
    }

    // MARK: Pezzi

    /// Una riga del modulo: il nome a sinistra, sempre nella stessa colonna, il comando a destra.
    private func voce(_ titolo: String, alto: Bool = false, @ViewBuilder _ comando: () -> some View) -> some View {
        HStack(alignment: alto ? .top : .center, spacing: 12) {
            Text(titolo).carattere(13, .semi).foregroundStyle(Tema.inchiostro)
                // il nome sta su una riga anche quando è un filo più largo della colonna: sporge nello spazio accanto
                .fixedSize(horizontal: true, vertical: false)
                .frame(width: 76, alignment: .leading)
                .padding(.top, alto ? 10 : 0)
            comando().frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Azioni

    private func carica() async {
        if let prova = Prova.valore("PROVA_SCHEDA"), let voluta = Scheda(rawValue: prova) { scheda = voluta }
        if let voluta = Self.prossimaScheda { scheda = voluta; Self.prossimaScheda = nil }
        if let subito = app.profilo { prepara(subito) }
        if let profilo = try? await app.servizi.sociale.profilo(handle: nil) { prepara(profilo) }
        if let scelte = try? await app.servizi.sociale.riservatezza() { riservatezza = scelte; riservatezzaLetta = scelte }
        pronto = true
        // solo nelle prove: `PROVA_INDIZIO=<id>` fa come se si toccasse quella decorazione
        if let id = Prova.valore("PROVA_INDIZIO") { sceglieDecorazione(AvatarDecoration(rawValue: id)) }
        // `PROVA_RITAGLIO=<file>` apre il ritaglio su quel file (`PROVA_RITAGLIO_FORMA=foto|banner|scheda`)
        if let file = Prova.valore("PROVA_RITAGLIO") {
            ritaglia(URL(fileURLWithPath: file), FormaRitaglio(rawValue: Prova.valore("PROVA_RITAGLIO_FORMA") ?? "") ?? .foto)
        }
        // `PROVA_INTERA=1`: «Whole card» scelto, anche senza immagine (si vedono i cursori)
        if Prova.valore("PROVA_INTERA") != nil { interaScelta = true }
    }

    private func prepara(_ profilo: Profilo) {
        originale = profilo
        bozza = profilo
        // le schede salvate prima potevano avere nessun colore, uno o tre: qui si lavora sempre con le due che si vedono
        bozza.sfumatura = profilo.tinteScheda
        legami = profilo.legami.map { LegameBozza(tipo: $0.tipo, testo: $0.url.absoluteString) }
        discord = profilo.discord ?? ""
        interaScelta = profilo.schedaIntera
    }

    /// Il diritto ai bonus è cambiato mentre il foglio è aperto: lucchetti, cartellini e la riga sotto i bonus seguono da
    /// soli. Quello che il server manda solo a chi ha il diritto (bordo, anello coi temi, immagine dietro la scheda, velo,
    /// sfocatura) e i badge diventano quelli nuovi nell'originale, e nella bozza solo dove non sono stati toccati: le
    /// modifiche in corso restano, e un «Save» dopo non cancella sul server il tema o l'immagine appena tornati.
    private func prendiDiritto(da nuovo: Profilo) {
        guard var vecchio = originale, vecchio.membro != nuovo.membro else { return }
        let interaToccata = interaScelta != vecchio.schedaIntera
        func prendi<T: Equatable>(_ campo: WritableKeyPath<Profilo, T>) {
            if bozza[keyPath: campo] == vecchio[keyPath: campo] { bozza[keyPath: campo] = nuovo[keyPath: campo] }
            vecchio[keyPath: campo] = nuovo[keyPath: campo]
        }
        withAnimation(fermo ? nil : Tema.breve) {
            prendi(\.membro)
            prendi(\.badgeOttenuti)
            prendi(\.bordo)
            prendi(\.anello)
            prendi(\.sfondo)
            prendi(\.schedaOpacita)
            prendi(\.schedaSfocatura)
            originale = vecchio
            if !interaToccata { interaScelta = vecchio.schedaIntera }
            indizioMembri = nil
        }
    }

    private func controllaHandle() async {
        esitoHandle = nil
        guard !bozza.handle.isEmpty, bozza.handle != originale?.handle else { return }
        try? await Task.sleep(for: .milliseconds(280))
        guard !Task.isCancelled else { return }
        let esito = await app.servizi.account.handleLibero(bozza.handle)
        guard !Task.isCancelled else { return }
        esitoHandle = esito
    }

    private func salva() {
        guard let originale, !attesa else { return }
        var pronti: [Profilo.Legame] = []
        for legame in legami {
            let testo = legame.testo.trimmingCharacters(in: .whitespaces)
            if testo.isEmpty { continue }
            guard let url = URL(string: testo), url.scheme == "https", url.host() != nil else {
                withAnimation(Tema.molla) { scheda = .legami }
                avviso = "Links must start with https://"
                return
            }
            pronti.append(Profilo.Legame(tipo: legame.tipo, url: url, etichetta: nil))
        }
        // il colore che rappresenta la persona negli elenchi è la prima tinta della scheda; l'accento dell'app non si tocca
        var modifica = ModificaProfilo(nome: bozza.nome, handle: bozza.handle, bio: bozza.bio, accento: bozza.tinta,
                                       sfumatura: bozza.sfumatura, verso: bozza.verso, badgeInVista: bozza.badge)
        modifica.pronomi = bozza.pronomi.trimmingCharacters(in: .whitespaces)
        modifica.luogo = bozza.luogo.trimmingCharacters(in: .whitespaces)
        // un'immagine nuova è un file del disco; se prima c'era e ora non c'è più, va tolta
        if bozza.foto != originale.foto { modifica.nuovaFoto = bozza.foto; modifica.togliFoto = bozza.foto == nil }
        if bozza.banner != originale.banner { modifica.nuovoBanner = bozza.banner; modifica.togliBanner = bozza.banner == nil }
        // l'immagine dietro tutta la scheda (membri): un file nuovo la carica, «Banner only» la toglie
        if bozza.sfondo != originale.sfondo { modifica.nuovoSfondo = bozza.sfondo; modifica.togliSfondo = bozza.sfondo == nil }
        modifica.schedaOpacita = bozza.schedaOpacita
        modifica.schedaSfocatura = bozza.schedaSfocatura
        modifica.mix = bozza.mix
        modifica.bordo = bozza.bordo
        modifica.effettoNome = bozza.effettoNome
        modifica.carattereNome = bozza.carattereNome
        modifica.anello = bozza.anello
        modifica.inni = Array(bozza.inni.prefix(3))
        modifica.vetrina = bozza.vetrina
        modifica.legami = pronti
        modifica.discord = discord
        let toccate = riservatezza
        let letta = riservatezzaLetta
        let vivoPrima = originale.vivo, vivoDopo = bozza.vivo
        // quello che parte adesso: i passi riusciti lo fanno diventare l'originale, uno alla volta
        let inviata = bozza
        attesa = true
        avviso = nil
        Task {
            var fatti: Set<PassoSalvataggio> = []
            do {
                // prima la riservatezza: il profilo che torna dal salvataggio la segue già (le visite nascoste, per esempio)
                // mai lette: si riprova adesso, e vale solo quello che la persona ha toccato; se ancora non si leggono,
                // la riservatezza resta com'è sul server invece di tornare ai valori di serie
                let vere: Riservatezza? = if let letta { letta } else { try? await app.servizi.sociale.riservatezza() }
                if let vere {
                    let scelte = letta == nil ? Riservatezza.unite(vere: vere, toccate: toccate) : toccate
                    try await app.servizi.sociale.salva(scelte)
                    await app.gusti.impostato(scelte.condividiGusti, app)
                    riservatezzaLetta = scelte
                }
                var salvato = try await app.servizi.sociale.salva(modifica) { passo in
                    fatti.insert(passo)
                    avanza(passo, inviata: inviata)
                }
                // la nota veloce solo se è cambiata: così le sue 24 ore non ripartono a ogni salvataggio
                if try await ModificaVivo.salva(da: vivoPrima, a: vivoDopo, servizio: app.servizi.sociale),
                   let nuovo = try? await app.servizi.sociale.profilo(handle: nil) { salvato = nuovo }
                app.profilo = salvato
                app.foglio = nil
            } catch {
                avviso = error.localizedDescription
                // salvato a metà (il resto sì, un'immagine no): la pagina del profilo prende quello che è sul server, e le
                // immagini già caricate puntano alle sue (il file del ritaglio, caricato, non c'è più)
                if !fatti.isEmpty, let nuovo = try? await app.servizi.sociale.profilo(handle: nil) {
                    app.profilo = nuovo
                    allinea(fatti, a: nuovo, inviata: inviata)
                }
            }
            attesa = false
        }
    }

    /// Un passo del salvataggio è arrivato al server: quella parte dell'originale diventa quella inviata, così un nuovo
    /// «Save» dopo un errore non la rimanda (un'immagine già caricata non si ricarica).
    private func avanza(_ passo: PassoSalvataggio, inviata: Profilo) {
        guard var nuovo = originale else { return }
        switch passo {
        case .profilo:
            // tutto quello che va col resto del profilo (nome, @nome, tinte, anello, legami, ...) è salvato; le immagini
            // sono passi a parte, la nota si salva dopo
            let (foto, banner, sfondo, vivo) = (nuovo.foto, nuovo.banner, nuovo.sfondo, nuovo.vivo)
            nuovo = inviata
            nuovo.foto = foto
            nuovo.banner = banner
            nuovo.sfondo = sfondo
            nuovo.vivo = vivo
        case .foto: nuovo.foto = inviata.foto
        case .banner: nuovo.banner = inviata.banner
        case .sfondo: nuovo.sfondo = inviata.sfondo
        }
        originale = nuovo
    }

    /// Dopo un salvataggio a metà, riletto il profilo: le immagini caricate (o tolte) prendono l'indirizzo del server,
    /// nella bozza solo se nel frattempo non è stata cambiata di nuovo.
    private func allinea(_ fatti: Set<PassoSalvataggio>, a server: Profilo, inviata: Profilo) {
        if fatti.contains(.foto) {
            originale?.foto = server.foto
            if bozza.foto == inviata.foto { bozza.foto = server.foto }
        }
        if fatti.contains(.banner) {
            originale?.banner = server.banner
            if bozza.banner == inviata.banner { bozza.banner = server.banner }
        }
        if fatti.contains(.sfondo) {
            originale?.sfondo = server.sfondo
            if bozza.sfondo == inviata.sfondo { bozza.sfondo = server.sfondo }
        }
    }
}

/// Un disco della vetrina nel foglio: passandoci sopra compare la croce per toglierlo.
struct DiscoInVetrina: View {
    let album: Album
    let togli: () -> Void
    @State private var sopra = false

    var body: some View {
        Copertina(url: album.artwork, raggio: 10)
            .frame(width: 64, height: 64)
            .overlay {
                Button(action: togli) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Tema.fondo.opacity(0.6))
                        Icona("xmark", misura: 13, peso: .semibold).foregroundStyle(Tema.inchiostro)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .opacity(sopra ? 1 : 0)
                .accessibilityLabel("Remove \(album.title) from the showcase")
            }
            .onHover { sopra = $0 }
            .animation(Tema.breve, value: sopra)
            .help(album.title)
    }
}

/// La scelta di un'immagine: si preme o ci si lascia cadere un file. Vanno bene anche quelle animate.
struct SceltaImmagine: View {
    let titolo: String
    @Binding var url: URL?
    var tonda = false
    var altezza: CGFloat = 64
    /// Se c'è, il file scelto passa da qui (il ritaglio) invece di finire subito in `url`.
    var ritaglia: ((URL) -> Void)? = nil

    @Environment(Aspetto.self) private var aspetto
    @Environment(\.colorScheme) private var schema
    @State private var sopra = false
    @State private var bersaglio = false

    var body: some View {
        let raggio: CGFloat = tonda ? altezza / 2 : 14
        VStack(alignment: .leading, spacing: 6) {
            Button(action: scegli) {
                ZStack {
                    Tema.piano
                    if let url {
                        Immagine(url: url, raggio: raggio)
                    } else {
                        Icona("photo", misura: 14).foregroundStyle(Tema.inchiostro3)
                    }
                    if sopra, url != nil {
                        Tema.fondo.opacity(0.6)
                        Icona("pencil", misura: 13).foregroundStyle(Tema.inchiostro)
                    }
                }
                .frame(width: tonda ? altezza : nil, height: altezza)
                .frame(maxWidth: tonda ? nil : .infinity)
                .clipShape(.rect(cornerRadius: raggio, style: tonda ? .circular : .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: raggio, style: tonda ? .circular : .continuous)
                        .strokeBorder(aspetto.accentoTesto(schema), lineWidth: 1.5).opacity(bersaglio ? 1 : 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(Premuto())
            .onHover { sopra = $0 }
            .onDrop(of: [.fileURL], isTargeted: $bersaglio) { arrivi in
                guard let primo = arrivi.first else { return false }
                _ = primo.loadObject(ofClass: URL.self) { file, _ in
                    guard let file, UTType(filenameExtension: file.pathExtension)?.conforms(to: .image) == true else { return }
                    Task { @MainActor in usa(file) }
                }
                return true
            }
            .accessibilityLabel(url == nil ? "Choose: \(titolo)" : "Change: \(titolo)")
            .animation(Tema.breve, value: sopra)
            .animation(Tema.breve, value: bersaglio)
            HStack(spacing: 8) {
                Text(titolo).carattere(12, .semi).foregroundStyle(Tema.inchiostro2).lineLimit(1)
                if url != nil {
                    PulsanteParole(titolo: "Remove", colore: Tema.inchiostro) { withAnimation(Tema.breve) { url = nil } }
                        .accessibilityLabel("Remove: \(titolo)")
                }
            }
        }
    }

    private func scegli() {
        #if os(macOS)
        let pannello = NSOpenPanel()
        pannello.allowedContentTypes = [.image]
        pannello.allowsMultipleSelection = false
        pannello.canChooseDirectories = false
        pannello.prompt = "Choose"
        if pannello.runModal() == .OK, let scelto = pannello.url { usa(scelto) }
        #else
        SceltaFoto.comune.chiedi { usa($0) }
        #endif
    }

    private func usa(_ file: URL) {
        Indirizzi.scelto(file)
        if let ritaglia { ritaglia(file) } else { url = file }
    }
}

/// Una coppia di tinte pronta. Conta solo la tinta dei due colori: la luce la mette l'app.
struct Coppia: Identifiable, Hashable {
    let nome: String
    let tinte: [UInt32]
    var id: String { nome }

    static let tutte: [Coppia] = [
        Coppia(nome: "Dusk", tinte: [0x6E7FD8, 0xD07AA8]), Coppia(nome: "Tide", tinte: [0x3E9BA8, 0x6E7FD8]),
        Coppia(nome: "Moss", tinte: [0x6FA06A, 0x2F7C74]), Coppia(nome: "Clay", tinte: [0xD0784E, 0xB85A6E]),
        Coppia(nome: "Honey", tinte: [0xE0A63C, 0xD0784E]), Coppia(nome: "Plum", tinte: [0x8D5BC4, 0xC45B8A]),
        Coppia(nome: "Tea", tinte: [0x8CCB98, 0xC2D86A]), Coppia(nome: "Ash", tinte: [0x8A8F98, 0x5D6B7A]),
    ]
}

/// Una coppia pronta: la sfumatura com'è a luce di campione, il nome sotto. Scelta, ha un filo d'inchiostro attorno
/// a 3 punti (raggio 8 dentro, 11 fuori).
private struct TesseraCoppia: View {
    let coppia: Coppia
    let scelta: Bool
    let azione: () -> Void

    var body: some View {
        Button(action: azione) {
            VStack(spacing: 6) {
                let da = Oklch(hex: coppia.tinte[0]), a = Oklch(hex: coppia.tinte[1])
                LinearGradient(colors: (0...4).map { passo in
                    let punto = da.dentro(luce: 0.7, croma: 0.13).verso(a.dentro(luce: 0.62, croma: 0.13), Double(passo) / 4)
                    return punto.dentro(luce: punto.l, croma: punto.c).colore
                }, startPoint: .leading, endPoint: .trailing)
                .frame(height: 26)
                .clipShape(.rect(cornerRadius: 8, style: .continuous))
                .padding(3)
                .overlay {
                    RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Tema.inchiostro, lineWidth: 1.5).opacity(scelta ? 1 : 0)
                }
                Text(coppia.nome).carattere(10, .semi).foregroundStyle(scelta ? Tema.inchiostro : Tema.inchiostro2)
            }
            .contentShape(.rect)
        }
        .buttonStyle(Premuto())
        .accessibilityLabel(coppia.nome)
        .accessibilityAddTraits(scelta ? .isSelected : [])
    }
}

/// Un cursore per la tinta: la guida mostra tutto il giro dei colori alla stessa luce, il pallino bianco è la tinta scelta.
private struct CursoreTinta: View {
    let titolo: String
    @Binding var tinta: Double
    /// Vero quando il colore è bianco o nero: il pallino si sbiadisce, toccando la guida si torna a una tinta.
    var spento = false

    var body: some View {
        HStack(spacing: 12) {
            Text(titolo).carattere(12.5).foregroundStyle(Tema.inchiostro2).frame(width: 40, alignment: .leading)
            GeometryReader { geo in
                let largo = max(1, geo.size.width - 18)
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(LinearGradient(colors: stride(from: 0.0, through: 360, by: 30).map { Oklch.campione($0).colore },
                                             startPoint: .leading, endPoint: .trailing))
                        .frame(height: 14)
                    Circle().fill(.white)
                        .frame(width: 18, height: 18)
                        .opacity(spento ? 0.35 : 1)
                        .overlay { Circle().strokeBorder(.black.opacity(0.18), lineWidth: 1) }
                        .shadow(color: .black.opacity(0.2), radius: 1.5, y: 1)
                        .offset(x: largo * tinta / 360)
                }
                .frame(height: geo.size.height)
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0).onChanged { tocco in
                    tinta = min(359, max(0, (tocco.location.x - 9) / largo * 360))
                })
            }
            .frame(height: 22)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(titolo) color")
        .accessibilityValue("\(Int(tinta)) degrees")
        .accessibilityAdjustableAction { verso in
            switch verso {
            case .increment: tinta = min(359, tinta + 10)
            case .decrement: tinta = max(0, tinta - 10)
            @unknown default: break
            }
        }
    }
}

/// Una tessera per l'effetto del nome: «Aa» con l'effetto vero, il nome sotto. Passandoci sopra l'effetto riparte.
private struct TesseraEffetto: View {
    let effetto: Profilo.EffettoNome
    let carattere: Profilo.CarattereNome
    let tinta: TintaProfilo
    let scelto: Bool
    let azione: () -> Void

    var body: some View {
        Button(action: azione) {
            VStack(spacing: 5) {
                NomeProfilo(testo: "Aa", effetto: effetto, carattere: carattere, tinta: tinta, misura: 16)
                    .frame(height: 24)
                Text(effetto.nome).carattere(10, .semi).foregroundStyle(scelto ? Tema.inchiostro : Tema.inchiostro2)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 58)
            .background(Tema.piano, in: .rect(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Tema.inchiostro, lineWidth: 1.5).opacity(scelto ? 1 : 0)
            }
            .contentShape(.rect)
        }
        .buttonStyle(Premuto())
        .accessibilityLabel("Name effect: \(effetto.nome)")
        .accessibilityAddTraits(scelto ? .isSelected : [])
    }
}

/// Il cursore dei grigi accanto a quello della tinta: dal bianco (a sinistra) al nero, con tutti i grigi in mezzo.
/// Quando il colore è una tinta il pallino si sbiadisce; toccando la guida il colore diventa quel grigio.
private struct CursoreGrigio: View {
    let titolo: String
    /// Da 0 (bianco) a 1 (nero).
    @Binding var grigio: Double
    var spento = false

    var body: some View {
        GeometryReader { geo in
            let largo = max(1, geo.size.width - 18)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(LinearGradient(colors: [.white, .black], startPoint: .leading, endPoint: .trailing))
                    .overlay { Capsule().strokeBorder(Tema.filo, lineWidth: 1) }
                    .frame(height: 14)
                Circle().fill(Color(white: 1 - grigio))
                    .frame(width: 18, height: 18)
                    .overlay { Circle().strokeBorder(.white, lineWidth: 2) }
                    .overlay { Circle().strokeBorder(.black.opacity(0.25), lineWidth: 1).padding(-0.5) }
                    .opacity(spento ? 0.35 : 1)
                    .shadow(color: .black.opacity(0.2), radius: 1.5, y: 1)
                    .offset(x: largo * grigio)
            }
            .frame(height: geo.size.height)
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onChanged { tocco in
                grigio = min(1, max(0, (tocco.location.x - 9) / largo))
            })
        }
        .frame(height: 22)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(titolo) gray")
        .accessibilityValue(grigio < 0.01 ? "White" : grigio > 0.99 ? "Black" : "\(Int((grigio * 100).rounded())) percent dark")
        .accessibilityAdjustableAction { verso in
            switch verso {
            case .increment: grigio = min(1, grigio + 0.1)
            case .decrement: grigio = max(0, grigio - 0.1)
            @unknown default: break
            }
        }
        .help("White, black and every gray in between")
    }
}

/// Il peso dei due colori: la guida mostra la sfumatura com'è sulla scheda, il pallino dice dove passa da un colore
/// all'altro. A sinistra il primo copre poco, a destra quasi tutto.
private struct CursorePeso: View {
    @Binding var mix: Int
    /// Il primo e il secondo colore della scheda.
    let colori: [Color]

    var body: some View {
        GeometryReader { geo in
            let largo = max(1, geo.size.width - 18)
            let m = Double(mix) / 100
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(LinearGradient(stops: TintaProfilo.postiFermate(mix: m).map { p in
                        // come sulla scheda: il primo colore a sinistra, il secondo a destra, il passaggio dove sta il pallino
                        let t = TintaProfilo.parteDelSecondo(p, mix: m)
                        return Gradient.Stop(color: colori.count > 1 ? colori[0].mix(with: colori[1], by: t) : .clear, location: p)
                    }, startPoint: .leading, endPoint: .trailing))
                    .overlay { Capsule().strokeBorder(Tema.filo, lineWidth: 1) }
                    .frame(height: 14)
                Circle().fill(.white)
                    .frame(width: 18, height: 18)
                    .overlay { Circle().strokeBorder(.black.opacity(0.18), lineWidth: 1) }
                    .shadow(color: .black.opacity(0.2), radius: 1.5, y: 1)
                    .offset(x: largo * m)
            }
            .frame(height: geo.size.height)
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onChanged { tocco in
                mix = Int((min(1, max(0, (tocco.location.x - 9) / largo)) * 100).rounded())
            })
        }
        .frame(height: 22)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Balance of the two colors")
        .accessibilityValue("First color \(mix) percent")
        .accessibilityAdjustableAction { verso in
            switch verso {
            case .increment: mix = min(100, mix + 5)
            case .decrement: mix = max(0, mix - 5)
            @unknown default: break
            }
        }
    }
}

/// Una scelta a pillola come sulla tavola: il piano rialzato, il campione del tema se c'è, un filo d'inchiostro attorno
/// quando è scelta, il lucchetto quando è chiusa (bonus dei membri). Raggio 15, alta 30.
struct ChipScelta: View {
    let titolo: String
    var tema: TemaMembro? = nil
    let scelta: Bool
    var chiusa = false
    let azione: () -> Void

    var body: some View {
        Button(action: azione) {
            HStack(spacing: 7) {
                if let tema { CampioneTema(tema: tema).opacity(chiusa ? 0.55 : 1) }
                Text(titolo).carattere(12.5, .grassetto)
                    .foregroundStyle(chiusa ? Tema.inchiostro2 : Tema.inchiostro)
                if chiusa { Icona("lock.fill", misura: 9, peso: .semibold).foregroundStyle(Tema.inchiostro3) }
            }
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(Tema.piano, in: .capsule)
            .overlay { RoundedRectangle(cornerRadius: 15, style: .circular).strokeBorder(Tema.inchiostro, lineWidth: 1.5).opacity(scelta ? 1 : 0) }
            .contentShape(.capsule)
        }
        .buttonStyle(Premuto())
        .accessibilityLabel(titolo + (chiusa ? ", for members" : ""))
        .accessibilityAddTraits(scelta ? .isSelected : [])
        .help(chiusa ? "\(titolo) is for members" : titolo)
    }
}

/// Il cartellino «Members» accanto ai bonus, per chi non li ha: oro tenue, come sulla tavola. Le stanze pubbliche, che
/// vengono con qualsiasi sostegno, hanno lo stesso cartellino con «Supporters».
struct CartellinoMembri: View {
    /// L'oro del testo: quello della tavola sullo scuro, più scuro sul chiaro perché si legga.
    static let oro = Color.dinamico(chiaro: 0x8A5E08, scuro: 0xF2CF74)
    static let sostenitori = "Supporters"

    var testo = "Members"

    var body: some View {
        Text(testo)
            .carattere(11, .grassetto)
            .foregroundStyle(Self.oro)
            .padding(.horizontal, 8)
            .frame(height: 20)
            .background(Color(hex: 0xE6B646, alfa: 0.16), in: .capsule)
            .accessibilityLabel("For \(testo.lowercased())")
    }
}

/// Un cursore piatto, senza vetro: guida sul piano rialzato, la parte scelta d'inchiostro, il pallino bianco.
struct CursorePiatto: View {
    @Binding var valore: Double
    let intervallo: ClosedRange<Double>
    var etichetta = ""

    var body: some View {
        GeometryReader { geo in
            let largo = max(1, geo.size.width - 16)
            let k = (min(intervallo.upperBound, max(intervallo.lowerBound, valore)) - intervallo.lowerBound)
                / max(0.0001, intervallo.upperBound - intervallo.lowerBound)
            ZStack(alignment: .leading) {
                Capsule().fill(Tema.piano).frame(height: 6)
                Capsule().fill(Tema.inchiostro).frame(width: 8 + largo * k, height: 6)
                Circle().fill(.white)
                    .frame(width: 16, height: 16)
                    .overlay { Circle().strokeBorder(.black.opacity(0.18), lineWidth: 1) }
                    .shadow(color: .black.opacity(0.2), radius: 1.5, y: 1)
                    .offset(x: largo * k)
            }
            .frame(height: geo.size.height)
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onChanged { tocco in
                let t = min(1, max(0, (tocco.location.x - 8) / largo))
                valore = intervallo.lowerBound + t * (intervallo.upperBound - intervallo.lowerBound)
            })
        }
        .frame(height: 20)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(etichetta)
        .accessibilityValue("\(valore.formatted(.number.precision(.fractionLength(0...2))))")
        .accessibilityAdjustableAction { verso in
            let passo = (intervallo.upperBound - intervallo.lowerBound) / 20
            switch verso {
            case .increment: valore = min(intervallo.upperBound, valore + passo)
            case .decrement: valore = max(intervallo.lowerBound, valore - passo)
            @unknown default: break
            }
        }
    }
}

/// Il colore dell'anello della foto: quello delle tinte, bianco, nero, qualche colore pronto e uno a piacere.
/// I tondi hanno un filo attorno, così il bianco si vede anche sul chiaro; quello scelto ha l'anello d'inchiostro.
private struct SceltaAnello: View {
    @Binding var hex: UInt32
    let diProfilo: UInt32

    private var campioni: [(UInt32, String)] {
        [(diProfilo, "Profile color"), (0xFFFFFF, "White"), (0x000000, "Black"), (0xF2C14E, "Gold"), (0xC9D1DF, "Silver"),
         (0xF71735, "Strawberry"), (0x6FA3E0, "Sky"), (0x8D5BC4, "Plum")]
    }

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(campioni.enumerated()), id: \.offset) { _, campione in
                let scelto = campione.0 == hex
                Button { withAnimation(Tema.breve) { hex = campione.0 } } label: {
                    Circle().fill(Color(hex: campione.0))
                        .overlay { Circle().strokeBorder(Tema.filo, lineWidth: 1) }
                        .frame(width: 20, height: 20)
                        .frame(width: 28, height: 28)
                        .overlay { Circle().strokeBorder(Tema.inchiostro, lineWidth: 1.5).opacity(scelto ? 1 : 0) }
                        .contentShape(.circle)
                }
                .buttonStyle(Premuto())
                .accessibilityLabel("Ring color: \(campione.1)")
                .accessibilityAddTraits(scelto ? .isSelected : [])
                .help(campione.1)
            }
            PozzettoColore(hex: $hex, etichetta: "Ring color: custom", scelto: !campioni.contains { $0.0 == hex }, mostraSempre: false)
        }
    }
}

/// Una tessera della griglia delle decorazioni: la foto di prova con la decorazione e il nome sotto. Chiusa, ha il
/// lucchetto e si vede più piano. Scelta, ha un filo d'inchiostro attorno a 4 punti (raggio 12 dentro, 16 fuori).
private struct TesseraDecorazione: View {
    let decorazione: AvatarDecoration?
    let aperta: Bool
    let scelta: Bool
    let azione: () -> Void

    var body: some View {
        Button(action: azione) {
            VStack(spacing: 2) {
                ZStack {
                    Circle().fill(Tema.inchiostro.opacity(0.12)).frame(width: 40, height: 40)
                    if let decorazione {
                        DisegnoDecorazione(decorazione: decorazione, colore: Tema.inchiostro, lato: 40)
                    } else {
                        Icona("nosign", misura: 14).foregroundStyle(Tema.inchiostro3)
                    }
                }
                .frame(height: 72)
                .opacity(aperta ? 1 : 0.4)
                Text(decorazione?.nome ?? "None").carattere(11, .semi).foregroundStyle(scelta ? Tema.inchiostro : Tema.inchiostro2)
            }
            .padding(.bottom, 6)
            .frame(maxWidth: .infinity)
            .background(Tema.piano, in: .rect(cornerRadius: 16, style: .continuous))
            .overlay(alignment: .topTrailing) {
                if !aperta { Icona("lock.fill", misura: 9.5).foregroundStyle(Tema.inchiostro2).padding(9) }
            }
            .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Tema.inchiostro, lineWidth: 1.5).opacity(scelta ? 1 : 0) }
            .contentShape(.rect(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(Premuto())
        .accessibilityLabel("Photo decoration: \(decorazione?.nome ?? "none")" + (aperta ? "" : ", locked. \(decorazione?.requisito ?? "")"))
        .accessibilityAddTraits(scelta ? .isSelected : [])
        .help(aperta ? (decorazione?.nome ?? "No decoration") : "\(decorazione?.nome ?? ""): \(decorazione?.requisito ?? "")")
    }
}
