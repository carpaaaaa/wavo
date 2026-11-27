import Foundation
import PlayerCloud
import Security

/// Il token della sessione nel Portachiavi: una password generica che ha per servizio l'identificativo dell'app.
/// Il portachiavi classico, non quello «protetto»: quello vuole un profilo di firma che l'app non ha.
struct Portachiavi: SessionStore {
    struct Errore: LocalizedError, Equatable {
        let stato: OSStatus
        var errorDescription: String? { "Keychain error \(stato)" }
    }

    let servizio: String
    let conto: String

    init(servizio: String = Bundle.main.bundleIdentifier ?? Marchio.identificativo, conto: String = "sessione") {
        self.servizio = servizio
        self.conto = conto
    }

    private var chiave: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: servizio, kSecAttrAccount: conto]
    }

    func load() throws -> String? {
        var domanda = chiave
        domanda[kSecReturnData] = true
        domanda[kSecMatchLimit] = kSecMatchLimitOne
        var trovato: CFTypeRef?
        let stato = SecItemCopyMatching(domanda as CFDictionary, &trovato)
        if stato == errSecItemNotFound { return nil }
        guard stato == errSecSuccess, let dati = trovato as? Data else { throw Errore(stato: stato) }
        let testo = String(decoding: dati, as: UTF8.self)
        return testo.isEmpty ? nil : testo
    }

    func save(_ token: String) throws {
        let dati = Data(token.utf8)
        let cambio = SecItemUpdate(chiave as CFDictionary, [kSecValueData: dati] as CFDictionary)
        if cambio == errSecSuccess { return }
        guard cambio == errSecItemNotFound else { throw Errore(stato: cambio) }
        var nuovo = chiave
        nuovo[kSecValueData] = dati
        // leggibile dal primo sblocco in poi: l'ascolto si racconta anche a schermo bloccato
        nuovo[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
        nuovo[kSecAttrLabel] = "\(Marchio.nome) session"
        let aggiunta = SecItemAdd(nuovo as CFDictionary, nil)
        guard aggiunta == errSecSuccess else { throw Errore(stato: aggiunta) }
    }

    func clear() throws {
        let stato = SecItemDelete(chiave as CFDictionary)
        guard stato == errSecSuccess || stato == errSecItemNotFound else { throw Errore(stato: stato) }
    }
}
