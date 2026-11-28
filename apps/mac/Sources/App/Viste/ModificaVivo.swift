import PlayerCloud
import PlayerModels
import SwiftUI

// Lo stato scritto e la nota veloce nel foglio per modificare il profilo (scheda Status): un'emoji, poche parole,
// dopo quanto sparisce; e una nota di una riga che dura 24 ore. Quello che si cambia si vede subito sulla scheda a sinistra.

struct ModificaVivo: View {
    @Binding var vivo: Vivo

    /// Dopo quanto sparisce lo stato, se chi scrive ha toccato una scelta; senza, quella che somiglia a quella in corso
    /// (o «Today» per uno stato nuovo).
    @State private var scelta: StatusDuration?
    @State private var emojiAperte = false

    private static let durate: [(StatusDuration, String)] = [(.hour, "1 hour"), (.today, "Today"), (.week, "1 week"), (.never, "Never")]

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            stato
            nota
        }
        // solo nelle prove: `PROVA_VIVO_APERTO=emoji` disegna la griglia delle emoji sotto il tasto, perché il riquadro vero è una
        // finestra a parte e gli scatti fuori schermo non la prendono
        .overlay(alignment: .topLeading) {
            if Prova.valore("PROVA_VIVO_APERTO") == "emoji" {
                GrigliaEmoji(scelta: vivo.stato?.emoji ?? "") { _ in }
                    .fixedSize()
                    .background(Tema.fondo, in: .rect(cornerRadius: 14, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Tema.filo) }
                    .offset(y: 96)
            }
        }
    }

    /// Un titolo di sezione con, sotto, una riga che dice dove si vede.
    private func titolo(_ titolo: String, _ spiegazione: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(titolo).carattere(13, .semi).foregroundStyle(Tema.inchiostro)
            Text(spiegazione).carattere(12).foregroundStyle(Tema.inchiostro2).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Stato

    private var stato: some View {
        VStack(alignment: .leading, spacing: 12) {
            titolo("Status", "Shows under your name, and next to it in your friends' lists, until it clears.")
            HStack(spacing: 8) {
                Button { emojiAperte.toggle() } label: {
                    Group {
                        if let emoji = vivo.stato?.emoji, !emoji.isEmpty {
                            Text(emoji).font(.system(size: 18))
                        } else {
                            Icona("face.smiling", misura: 15).foregroundStyle(Tema.inchiostro3)
                        }
                    }
                    .frame(width: 38, height: 38)
                    .background(Tema.piano, in: .circle)
                    .contentShape(.circle)
                }
                .buttonStyle(Premuto())
                .accessibilityLabel("Choose an emoji for your status")
                .popover(isPresented: $emojiAperte, arrowEdge: .bottom) {
                    GrigliaEmoji(scelta: vivo.stato?.emoji ?? "") { emoji in
                        scrivi(emoji: emoji)
                        emojiAperte = false
                    }
                }
                Campo(titolo: "What are you up to?", testo: Binding(get: { vivo.stato?.testo ?? "" }, set: { scrivi(testo: $0) }))
            }
            if vivo.stato != nil {
                HStack(spacing: 12) {
                    Text("Clear after").carattere(12.5).foregroundStyle(Tema.inchiostro2)
                    SegmentiPiano(voci: Self.durate, scelta: Binding(get: { mostrata }, set: { scrivi(durata: $0) }))
                        .frame(width: 300)
                }
                .transition(.opacity)
            }
        }
        .animation(Tema.breve, value: vivo.stato == nil)
    }

    /// La scelta da mostrare: quella toccata, se no la più vicina alla scadenza che c'è già, se no «Today».
    private var mostrata: StatusDuration {
        if let scelta { return scelta }
        guard let stato = vivo.stato else { return .today }
        return StatusDuration.closest(to: stato.scade.map(ServerTime.init))
    }

    /// Cambia un pezzo dello stato. Toccando solo l'emoji o le parole la scadenza resta com'era: riscrivere non
    /// la fa ricominciare. Con niente emoji e niente parole lo stato non c'è più.
    private func scrivi(emoji: String? = nil, testo: String? = nil, durata: StatusDuration? = nil) {
        var nuovo = vivo.stato ?? StatoScritto()
        let eraNuovo = vivo.stato == nil
        if let emoji { nuovo.emoji = emoji }
        if let testo { nuovo.testo = String(testo.replacingOccurrences(of: "\n", with: " ").prefix(StatoScritto.massimo)) }
        if let durata {
            scelta = durata
            nuovo.scade = durata.expiresAt()?.date
        } else if eraNuovo {
            nuovo.scade = mostrata.expiresAt()?.date
        }
        vivo.stato = nuovo.vuoto ? nil : nuovo
        if vivo.stato == nil { scelta = nil }
    }

    // MARK: Nota

    private var nota: some View {
        VStack(alignment: .leading, spacing: 12) {
            titolo("Note", "A line above your photo that friends see for 24 hours, then it disappears.")
            Campo(titolo: "A short note", testo: Binding(get: { vivo.nota?.testo ?? "" }, set: { scriviNota($0) }))
            let n = vivo.nota?.testo.count ?? 0
            Text("\(n) of \(NotaVeloce.massimo)").carattere(11.5).monospacedDigit()
                .foregroundStyle(n >= NotaVeloce.massimo ? Tema.inchiostro : Tema.inchiostro3)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.trailing, 6).padding(.top, -6)
        }
    }

    private func scriviNota(_ testo: String) {
        let pulito = String(testo.replacingOccurrences(of: "\n", with: " ").prefix(NotaVeloce.massimo))
        if pulito.trimmingCharacters(in: .whitespaces).isEmpty {
            vivo.nota = nil
        } else {
            // scrivere ricomincia le 24 ore solo quando si salva: qui basta che l'anteprima la mostri
            vivo.nota = NotaVeloce(testo: pulito, scade: vivo.nota?.scade ?? Date().addingTimeInterval(ProfileNote.lifetime))
        }
    }

    // MARK: Salvataggio

    /// Salva solo quello che è cambiato: un salvataggio del resto del profilo non rimette a correre le scadenze (l'ora
    /// dello stato e le 24 ore della nota). Vero se ha scritto qualcosa.
    @MainActor
    static func salva(da prima: Vivo, a dopo: Vivo, servizio: any ServizioSociale) async throws -> Bool {
        var scritto = false
        if prima.statoAttivo() != dopo.statoAttivo() {
            try await servizio.imposta(stato: dopo.statoAttivo())
            scritto = true
        }
        if prima.notaAttiva()?.testo != dopo.notaAttiva()?.testo {
            try await servizio.imposta(nota: dopo.notaAttiva()?.testo)
            scritto = true
        }
        return scritto
    }
}

/// Una piccola griglia piatta di emoji per lo stato: musica, umore, posti. Niente ricerca e niente tavolozza di sistema,
/// che apre una finestra a parte; chi vuole un'altra emoji la scrive nel campo delle parole.
struct GrigliaEmoji: View {
    let scelta: String
    let scegli: (String) -> Void

    private static let tutte: [String] = [
        "🎧", "🎵", "🎶", "🎸", "🎹", "🥁", "🎤", "🎷",
        "🎺", "🪩", "📻", "💿", "📚", "💻", "☕", "🍵",
        "🏃", "🚴", "🏋️", "🧘", "🚗", "🚆", "✈️", "🌴",
        "🌙", "☀️", "🌧️", "🔥", "✨", "💤", "🧠", "🫠",
        "😎", "🥳", "🤍", "❤️", "🍕", "🍷", "🎮", "🎬",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(34), spacing: 2), count: 8), spacing: 2) {
                ForEach(Self.tutte, id: \.self) { emoji in
                    Button { scegli(emoji) } label: {
                        Text(emoji).font(.system(size: 19))
                            .frame(width: 34, height: 34)
                            .background(Tema.inchiostro.opacity(emoji == scelta ? 0.12 : 0), in: .rect(cornerRadius: 8, style: .continuous))
                            .contentShape(.rect)
                    }
                    .buttonStyle(Premuto())
                    .accessibilityLabel(emoji)
                }
            }
            if !scelta.isEmpty {
                PulsanteParole(titolo: "No emoji") { scegli("") }.padding(.leading, 4)
            }
        }
        .padding(12)
    }
}
