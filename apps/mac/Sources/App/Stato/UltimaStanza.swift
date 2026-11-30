import Foundation

/// Il titolo e la riga dell'ultima stanza aperta, per account: quando si apre una jam nuova i campi del pannello
/// arrivano già compilati (si possono cambiare), così non si riscrive il nome ogni volta. Richiesta di carpa del 30
/// novembre 2026: «quando crei un jam voglio che ci sia il nome dello scorso e se vuoi lo cambi».
///
/// - Cosa si ricorda: titolo e riga, che dicono che stanza è e di solito restano gli stessi. «Show in Rooms for you» no:
///   aprire la stanza a chiunque è una scelta da fare ogni volta (un tocco), e ricordata accesa metterebbe fra le
///   pubbliche una jam pensata per gli amici.
/// - Quando: dopo che una stanza col titolo si è aperta davvero, e dopo che il titolo è stato cambiato con la matita.
///   Un titolo tolto non cancella quello ricordato.
/// - Diritto: i campi si mostrano solo a chi ha le stanze pubbliche (`Profilo.stanzePubbliche`, come il server). Senza,
///   si apre una jam semplice e il titolo ricordato non parte: resta lì per quando il diritto torna.
/// - Dove: solo su questo Mac, nelle preferenze (UserDefaults), una chiave per account. Mai sul server.
enum UltimaStanza {
    private static func chiave(_ account: String) -> String { "ultimaStanza." + account }

    /// Il titolo e la riga ricordati per quell'account (`pubblica` sempre spenta); nullo se non ce n'è uno.
    /// Solo nelle prove, `PROVA_ULTIMA_STANZA=<titolo>|<riga>` fa come se fossero ricordati, senza toccare le preferenze.
    static func leggi(account: String?) -> AnnuncioStanza? {
        if let prova = Prova.valore("PROVA_ULTIMA_STANZA") {
            let pezzi = prova.split(separator: "|", maxSplits: 1).map(String.init)
            return AnnuncioStanza(titolo: pezzi.first ?? "", riga: pezzi.count > 1 ? pezzi[1] : "")
        }
        guard let account, let salvato = UserDefaults.standard.dictionary(forKey: chiave(account)) as? [String: String],
              let titolo = salvato["titolo"], !titolo.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return AnnuncioStanza(titolo: titolo, riga: salvato["riga"] ?? "")
    }

    /// Ricorda titolo e riga della stanza appena aperta o rinominata. Senza titolo non cambia niente. Nelle catture
    /// (`SCATTO`) non si scrive: le preferenze sono quelle vere dell'app.
    static func ricorda(_ annuncio: AnnuncioStanza, account: String?) {
        let titolo = annuncio.titolo.trimmingCharacters(in: .whitespaces)
        guard let account, !titolo.isEmpty, ProcessInfo.processInfo.environment["SCATTO"] == nil else { return }
        UserDefaults.standard.set(["titolo": titolo, "riga": annuncio.riga.trimmingCharacters(in: .whitespaces)], forKey: chiave(account))
    }
}
