import SwiftUI

/// La classifica: una stagione è un mese. In cima il podio, sotto tutti gli altri; i badge dei primi dieci
/// arrivano solo quando il mese finisce.
struct VistaClassifica: View {
    @Environment(AppModel.self) private var app
    @Environment(Aspetto.self) private var aspetto
    @Environment(\.colorScheme) private var schema

    @State private var stagione: Stagione?
    @State private var passate: [String] = []
    /// `nil` è la stagione in corso.
    @State private var scelta: String?
    @State private var soloAmici = false
    @State private var avviso: String?

    private struct Richiesta: Hashable { var stagione: String?; var soloAmici: Bool }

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
                .frame(maxWidth: 1100, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Tema.margine)
                .padding(.top, 14)
                // se la mia riga è fissata in fondo, la lista le lascia il posto
                .padding(.bottom, Tema.sottoLettore + (fuoriLista == nil ? 0 : 64))
            }
            .scrollIndicators(.never)

            if let mia = fuoriLista { fissata(mia) }
        }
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

    private var testata: some View {
        HStack(alignment: .bottom, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text(nomeMese).carattere(34, .extra, stretto: -0.03).foregroundStyle(Tema.inchiostro)
                Text(frase).carattere(13).foregroundStyle(Tema.inchiostro2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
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
            SegmentiPiano(voci: [(false, "Everyone"), (true, "Friends")], scelta: $soloAmici)
                .frame(width: 168)
        }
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
        return HStack(alignment: .bottom, spacing: 12) {
            if primi.count > 1 { gradino(primi[1], stagione) }
            if let primo = primi.first { gradino(primo, stagione) }
            if primi.count > 2 { gradino(primi[2], stagione) }
        }
    }

    private func gradino(_ voce: VoceClassifica, _ stagione: Stagione) -> some View {
        let primo = voce.posto == 1
        let io = voce.persona.amicizia == .io
        let badge = Badge(id: primo ? "season_champion" : "season_podium", stagione: stagione.id, posto: voce.posto)
        return Button { apri(voce.persona) } label: {
            VStack(spacing: 10) {
                Text("\(voce.posto)").carattere(13, .extra).monospacedDigit().foregroundStyle(Tema.inchiostro3)
                Avatar(url: voce.persona.foto, nome: voce.persona.nome, lato: primo ? 68 : 56, colore: Color(hex: voce.persona.colore))
                VStack(spacing: 1) {
                    Text(voce.persona.nome).carattere(primo ? 16 : 14, .grassetto, stretto: -0.01).foregroundStyle(Tema.inchiostro).lineLimit(1)
                    Text("@" + voce.persona.handle).carattere(12).foregroundStyle(Tema.inchiostro2).lineLimit(1)
                }
                Text(voce.secondi.comeOre).carattere(13, .semi).monospacedDigit().foregroundStyle(Tema.inchiostro)
                // il badge che avrà (o che ha avuto, a stagione chiusa): lo dà la classifica di tutti, non quella fra amici
                if !soloAmici {
                    Icona(badge.aspetto.icona, misura: 11, peso: .semibold)
                        .foregroundStyle(Tema.sopraAccento)
                        .frame(width: 26, height: 26)
                        .background(Color(hex: badge.aspetto.colore), in: .circle)
                        .opacity(stagione.definitiva ? 1 : 0.55)
                        .help(stagione.definitiva ? badge.aspetto.nome : "At the end of the month: \(badge.aspetto.nome)")
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 12)
            .padding(.top, primo ? 22 : 16)
            .padding(.bottom, 16)
            .background(Tema.piano, in: .rect(cornerRadius: Tema.raggio, style: .continuous))
            .overlay {
                if io { RoundedRectangle(cornerRadius: Tema.raggio, style: .continuous).strokeBorder(aspetto.accentoTesto(schema), lineWidth: 1.5) }
            }
            .contentShape(.rect)
        }
        .buttonStyle(Premuto())
        .accessibilityLabel("\(voce.posto.ordinale) place, \(voce.persona.nome), \(voce.secondi.comeOre)" + (io ? ", that's you" : ""))
    }

    // MARK: Elenco

    private func elenco(_ stagione: Stagione) -> some View {
        let resto = Array(stagione.voci.dropFirst(3).prefix(97))
        return VStack(spacing: 2) {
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
                .frame(maxWidth: 1100)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Tema.margine)
                .padding(.bottom, Tema.lettoreAltezza + 12)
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

/// Una riga della classifica: posto, foto, nome e @nome, ore di ascolto a destra. La mia è in evidenza.
struct RigaClassifica: View {
    let voce: VoceClassifica
    let azione: () -> Void

    @Environment(Aspetto.self) private var aspetto
    @Environment(\.colorScheme) private var schema
    @State private var sopra = false

    var body: some View {
        let io = voce.persona.amicizia == .io
        Button(action: azione) {
            HStack(spacing: 12) {
                Text("\(voce.posto)").carattere(13, .semi).monospacedDigit()
                    .foregroundStyle(io ? aspetto.accentoTesto(schema) : Tema.inchiostro3)
                    .frame(width: 30, alignment: .trailing)
                Avatar(url: voce.persona.foto, nome: voce.persona.nome, lato: 34, colore: Color(hex: voce.persona.colore))
                Text(voce.persona.nome).carattere(13, .semi).foregroundStyle(Tema.inchiostro).lineLimit(1)
                Text("@" + voce.persona.handle).carattere(12).foregroundStyle(Tema.inchiostro2).lineLimit(1)
                Spacer(minLength: 12)
                Text(voce.secondi.comeOre).carattere(13, io ? .semi : .medio).monospacedDigit()
                    .foregroundStyle(io ? Tema.inchiostro : Tema.inchiostro2)
            }
            .padding(.leading, 6).padding(.trailing, 14)
            .frame(height: 48)
            .background(Tema.piano.opacity(io || sopra ? 1 : 0), in: .rect(cornerRadius: 14, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { sopra = $0 }
        .accessibilityLabel("\(voce.posto.ordinale) place, \(voce.persona.nome), \(voce.secondi.comeOre)" + (io ? ", that's you" : ""))
    }
}
