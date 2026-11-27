import Foundation
import WebKit

/// L'account della persona sul sito. Qui c'è solo la tubatura: la vista in cui la persona accede da sé, e l'uscita.
/// Nessuna credenziale passa dal codice: nella vista dell'accesso non gira nessuno script nostro.
@MainActor
public final class WebAccount: NSObject {
    public let dataStore: WKWebsiteDataStore
    /// Se la pagina del sito dice che c'è un account dentro (`ytcfg.get('LOGGED_IN')`); `nil` finché non si sa.
    public private(set) var isSignedIn: Bool?
    /// Chiamato quando lo stato dell'accesso cambia: l'app aggiorna l'interfaccia.
    public var onChange: ((Bool) -> Void)?
    /// Lo stesso avviso per il motore, che ricarica le piastre ferme: separato, così l'app non lo sovrascrive.
    var engineHook: ((Bool) -> Void)?

    private var signInViews: [ObjectIdentifier: WeakView] = [:]

    public init(dataStore: WKWebsiteDataStore) {
        self.dataStore = dataStore
    }

    /// Lo stato letto da una pagina del sito (lo chiama il motore quando una piastra lo riferisce).
    public func note(signedIn: Bool) {
        guard signedIn != isSignedIn else { return }
        isSignedIn = signedIn
        engineHook?(signedIn)
        onChange?(signedIn)
    }

    /// Una vista web visibile, sullo stesso deposito di dati delle piastre, puntata all'ingresso del sito per
    /// l'accesso: l'app la mostra in una sua finestra e la persona scrive lì. Niente script, niente messaggi:
    /// qui si guarda solo l'indirizzo, per capire quando l'accesso è finito ed è tornata sul sito.
    public func makeSignInView() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = dataStore
        config.applicationNameForUserAgent = WebIdentity.applicationName
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 480, height: 640), configuration: config)
        view.navigationDelegate = self
        signInViews[ObjectIdentifier(view)] = WeakView(view)
        view.load(URLRequest(url: WebSite.signIn))
        return view
    }

    /// Esce dall'account: cancella dal deposito i dati degli indirizzi del sito e di chi gli fa l'accesso.
    public func signOut() async {
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let records = await dataStore.dataRecords(ofTypes: types)
        let ours = records.filter { record in
            WebSite.accountDomains.contains { record.displayName == $0 || record.displayName.hasSuffix("." + $0) }
        }
        if !ours.isEmpty { await dataStore.removeData(ofTypes: types, for: ours) }
        note(signedIn: false)
    }

    private final class WeakView {
        weak var view: WKWebView?
        init(_ view: WKWebView) { self.view = view }
    }
}

extension WebAccount: WKNavigationDelegate {
    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // tornata sul sito: l'accesso è finito (o è stato lasciato). Si chiede alla pagina del sito, e solo a quella.
        guard webView.url?.host == WebSite.host else { return }
        Task { @MainActor in
            let value = try? await webView.callAsyncJavaScript(
                "return typeof ytcfg !== 'undefined' && ytcfg.get ? !!ytcfg.get('LOGGED_IN') : null", arguments: [:], in: nil, contentWorld: .page)
            if let signedIn = value as? Bool { self.note(signedIn: signedIn) }
        }
    }
}
