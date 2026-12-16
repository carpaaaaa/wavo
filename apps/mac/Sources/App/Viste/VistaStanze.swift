import SwiftUI

/// Rooms: solo le stanze pubbliche aperte adesso, quelle in cui chiunque può entrare, in una griglia. L'ordine è quello
/// di «Rooms for you» nella Home (`Scoperta.stanze`): prima la musica più vicina ai miei gusti, poi quella più lontana;
/// a pari vicinanza più persone dentro, poi le più nuove. Le schede sono le stesse della Home (`SchedaStanza`): un clic
/// entra, e il perché di un'entrata non riuscita compare sulla copertina.
///
/// Si rilegge quando si apre e ogni minuto finché resta aperta (il server tiene la lista in cache 30 secondi).
struct VistaStanze: View {
    @Environment(AppModel.self) private var app
    @State private var largo: CGFloat = 760

    private var scoperta: Scoperta { app.scoperta }

    /// Quante schede in una fila: come le file della Home, da due a sei, mai più strette di 160.
    private var colonne: Int { min(6, Griglia.colonne(largo, minimo: 160, spazio: 16)) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                testata
                if scoperta.stanze.isEmpty {
                    vuota
                } else {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16, alignment: .top), count: colonne),
                              alignment: .leading, spacing: 22) {
                        ForEach(scoperta.stanze) { stanza in SchedaStanza(stanza: stanza) }
                    }
                }
            }
            .misuraLarghezza($largo)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Tema.margine)
            .padding(.top, 14)
            .padding(.bottom, Tema.sottoLettore)
            .animation(Tema.breve, value: scoperta.stanze.map(\.codice))
        }
        .scrollIndicators(.never)
        .task(id: app.servizi.account.account?.id) {
            await scoperta.caricaStanze(app, forza: true)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                if Task.isCancelled { return }
                await scoperta.caricaStanze(app)
            }
        }
    }

    private var testata: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Rooms").carattere(34, .extra, stretto: -0.03).foregroundStyle(Tema.inchiostro)
            Text("Open jams anyone can join. The ones closest to your music come first.")
                .carattere(13).foregroundStyle(Tema.inchiostro2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Nessuna stanza aperta: lo si dice, e si può aprirne una dal pannello della jam.
    @ViewBuilder private var vuota: some View {
        if !scoperta.stanzeProvate {
            Rotella(colore: Tema.inchiostro3).frame(maxWidth: .infinity).padding(.top, 60)
        } else {
            VStack(spacing: 10) {
                Icona("dot.radiowaves.left.and.right", misura: 20).foregroundStyle(Tema.inchiostro3)
                Text("No public rooms right now").carattere(15, .grassetto).foregroundStyle(Tema.inchiostro)
                Text("When someone opens a jam to everyone, it shows up here.")
                    .carattere(13).foregroundStyle(Tema.inchiostro2)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Pillola(titolo: "Start a jam", quieta: true) { withAnimation(Tema.molla) { app.pannello = .jam } }
                    .padding(.top, 6)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 70)
        }
    }
}
