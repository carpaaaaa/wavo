#if os(macOS)
import AppKit
#else
import UIKit
#endif
import Foundation
import PlayerImport
import PlayerWeb
import WebKit

/// L'accesso a Spotify per l'importazione, nella pagina vera di Spotify dentro l'app.
///
/// La persona entra su accounts.spotify.com come farebbe nel browser (password, Google, Apple: decide lei, e lì non
/// gira nessuno script nostro). Tornata sul lettore web (open.spotify.com), uno script che vive solo su quella pagina
/// guarda le richieste che il lettore fa da sé per mostrare la Libreria e le playlist, e ne impara la forma
/// (operazione, intestazioni). L'app poi chiede, sempre dalla pagina e con il permesso del lettore, le stesse cose
/// con altre pagine e altri scostamenti: playlist (anche quelle seguite), brani piaciuti, album, artisti.
///
/// Le API pubbliche non si usano: rifiutano il permesso del lettore («troppe richieste», provato il 27 nov 2026), e
/// le app registrate dal 2026 accettano al massimo 5 persone. Questa strada va contro i termini di Spotify come il
/// lettore di YouTube va contro quelli di YouTube, e può smettere di funzionare se Spotify cambia il sito: allora
/// resta l'export dei dati. L'accesso resta nel deposito della vista: la seconda volta non si vede la finestra.
@MainActor
final class AccessoSpotify: NSObject {
    static let comune = AccessoSpotify()

    /// Il deposito della pagina di Spotify, separato da quello di YouTube.
    static let deposito = UUID(uuidString: "2F7C1E0A-5B3D-4C8E-9A61-7D4B2E9F0C53")!
    static let sito = "https://open.spotify.com"
    static let ingresso = URL(string: "https://accounts.spotify.com/login?continue=https%3A%2F%2Fopen.spotify.com%2F")!

    /// Una richiesta del lettore vista passare: dove va, con quali intestazioni, con quale corpo.
    private struct Modello {
        var indirizzo: String
        var intestazioni: [String: String]
        var corpo: [String: Any]
    }

    private var vista: WKWebView?
    #if os(macOS)
    /// La finestra che si vede, solo mentre si entra.
    private var finestra: NSWindow?
    /// La finestra che non si vede mai: ospita la vista quando non serve mostrarla (WebKit tratta meglio una vista
    /// che sta in una finestra).
    private var ospite: NSWindow?
    #else
    /// Su iPhone il foglio che si vede, solo mentre si entra. Quando non si vede, la vista sta nel parcheggio delle
    /// pagine di PlayerWeb, che è nella finestra dell'app.
    private var finestra: UIViewController?
    #endif
    private var modelli: [String: Modello] = [:]
    private var dentro = false
    /// Chi aspetta qualcosa dalla pagina: l'accesso (`""`) o una richiesta da imparare (il suo nome).
    private var attese: [UUID: (cosa: String, attesa: CheckedContinuation<Void, Error>)] = [:]

    /// Vero se in questa sessione dell'app l'accesso è fatto.
    var collegato: Bool { dentro }

    // MARK: Collegare

    /// Entra (o ritrova l'accesso della volta prima) e torna la libreria di Spotify letta dalla pagina.
    func collega() async throws -> SpotifyWebLibrary {
        let vista = vistaPronta()
        if !dentro {
            // con l'accesso già fatto basta aprire il lettore senza finestra: in un paio di secondi si sa
            vista.load(URLRequest(url: URL(string: Self.sito + "/")!))
            RegistroImport.pulisci("spotify")
            let senzaFinestra = (try? await aspetta("", secondi: 10)) != nil
            try Task.checkCancellation()
            if !senzaFinestra {
                mostra(vista)
                vista.load(URLRequest(url: Self.ingresso))
                try await aspetta("", secondi: 600)
            }
            chiudiFinestra()
        }
        return SpotifyWebLibrary(transport: TrasportoSpotify())
    }

    /// Esce da Spotify dentro l'app: cancella il deposito della pagina.
    func scollega() async {
        dentro = false
        modelli = [:]
        chiudiFinestra()
        vista?.stopLoading()
        #if os(macOS)
        ospite?.contentView = nil
        ospite?.close()
        ospite = nil
        #else
        vista?.removeFromSuperview()
        #endif
        vista = nil
        let deposito = WKWebsiteDataStore(forIdentifier: Self.deposito)
        await deposito.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    }

    // MARK: Richieste

    /// Rifà dalla pagina una richiesta del lettore, con le variabili cambiate. Se non la si è ancora vista, si apre la
    /// pagina del lettore che la fa (`insegna`) e la si aspetta.
    func richiesta(_ operazione: String, cambi: String, insegna: String?) async throws -> Data {
        var rifatta = false
        // «troppe richieste», un errore del server o una pagina che per un attimo non risponde: si aspetta e si rifà.
        // Prima la playlist si perdeva al primo intoppo, e con una libreria grande qualche intoppo c'è sempre.
        let attese: [UInt64] = [3, 8, 20]
        var tentativo = 0
        func riprova(_ errore: Error) async throws {
            guard tentativo < attese.count else { throw errore }
            try await Task.sleep(nanoseconds: attese[tentativo] * 1_000_000_000)
            tentativo += 1
        }
        while true {
            if modelli[operazione] == nil {
                guard let insegna else { throw ImportError.shapeChanged("the Spotify page never asked for \(operazione)") }
                vistaPronta().load(URLRequest(url: URL(string: Self.sito + insegna)!))
                do { try await aspetta(operazione, secondi: 25) } catch {
                    throw ImportError.shapeChanged("the Spotify page didn't ask for \(operazione)")
                }
            }
            guard let modello = modelli[operazione], let vista else { throw ImportError.unauthorized }
            var corpo = modello.corpo
            var variabili = (corpo["variables"] as? [String: Any]) ?? [:]
            let nuove = (try? JSONSerialization.jsonObject(with: Data(cambi.utf8))) as? [String: Any] ?? [:]
            // si cambiano solo le variabili che il lettore usa già, più quelle che dicono cosa e quale pagina
            for (chiave, valore) in nuove where ["uri", "offset", "limit"].contains(chiave) || variabili[chiave] != nil {
                variabili[chiave] = valore
            }
            corpo["variables"] = variabili
            guard let datiCorpo = try? JSONSerialization.data(withJSONObject: corpo) else { throw ImportError.shapeChanged("bad request") }
            let risposta = try? await vista.callAsyncJavaScript(Self.rifai, arguments: [
                "url": modello.indirizzo, "headers": modello.intestazioni, "body": String(decoding: datiCorpo, as: UTF8.self),
            ], in: nil, contentWorld: .page)
            guard let testo = risposta as? String, let dati = testo.data(using: .utf8),
                  let oggetto = try? JSONSerialization.jsonObject(with: dati) as? [String: Any] else {
                try await riprova(ImportError.shapeChanged("the Spotify page didn't answer"))
                continue
            }
            let stato = oggetto["status"] as? Int ?? 0
            switch stato {
            case 200..<300:
                let dati = Data((oggetto["body"] as? String ?? "").utf8)
                RegistroImport.salva("spotify", operazione, dati)
                return dati
            case 401, 403:
                // il permesso del lettore è scaduto: si ricarica la pagina per prenderne uno nuovo, una volta
                guard !rifatta else { dentro = false; throw ImportError.unauthorized }
                rifatta = true
                modelli = [:]
            case 429:
                try await riprova(ImportError.rateLimited(retryAfter: nil))
            case 500..<600, 0:
                try await riprova(ImportError.http(status: stato, url: modello.indirizzo))
            default:
                throw ImportError.http(status: stato, url: modello.indirizzo)
            }
        }
    }

    // MARK: Vista e finestre

    private func vistaPronta() -> WKWebView {
        if let vista { return vista }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = WKWebsiteDataStore(forIdentifier: Self.deposito)
        config.applicationNameForUserAgent = WebIdentity.applicationName
        #if os(iOS)
        // Sul telefono open.spotify.com dà la pagina «Open App», senza il lettore e la sua Libreria: le richieste da
        // imparare non arrivavano mai e l'importazione restava ferma (provato il 14 dic 2026). Il lettore si chiede come
        // lo chiede Safari sul Mac («Richiedi sito desktop», `navigationDelegate` qui sotto); la coda senza «Mobile»,
        // se no il sito riconosce il telefono anche così. La pagina d'accesso resta quella da telefono.
        let versione = ProcessInfo.processInfo.operatingSystemVersion
        config.applicationNameForUserAgent = "Version/\(versione.majorVersion).\(versione.minorVersion) Safari/605.1.15"
        #endif
        config.mediaTypesRequiringUserActionForPlayback = .all
        let controller = config.userContentController
        controller.addUserScript(WKUserScript(source: Self.copione, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
        controller.add(Messaggero(self), contentWorld: .page, name: Self.canale)
        let nuova = WKWebView(frame: CGRect(x: 0, y: 0, width: 520, height: 700), configuration: config)
        nuova.uiDelegate = self
        #if os(iOS)
        nuova.navigationDelegate = self
        #endif
        vista = nuova
        ospita(nuova)
        return nuova
    }

    #if os(macOS)
    private func ospita(_ vista: WKWebView) {
        let cornice = NSRect(x: -32000, y: -32000, width: 1100, height: 800)
        let casa = ospite ?? NSWindow(contentRect: cornice, styleMask: [.borderless], backing: .buffered, defer: true)
        casa.alphaValue = 0
        casa.ignoresMouseEvents = true
        casa.hasShadow = false
        casa.isReleasedWhenClosed = false
        casa.isExcludedFromWindowsMenu = true
        casa.collectionBehavior = [.stationary, .ignoresCycle, .canJoinAllSpaces]
        casa.contentView = vista
        casa.setFrameOrigin(cornice.origin)
        casa.orderBack(nil)
        ospite = casa
    }

    private func mostra(_ vista: WKWebView) {
        if let finestra { finestra.makeKeyAndOrderFront(nil); return }
        ospite?.contentView = nil
        let nuova = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 700),
                             styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        nuova.title = "Sign in to Spotify"
        nuova.contentView = vista
        nuova.isReleasedWhenClosed = false
        nuova.delegate = self
        nuova.center()
        nuova.makeKeyAndOrderFront(nil)
        finestra = nuova
    }

    private func chiudiFinestra() {
        guard let finestra else { return }
        finestra.delegate = nil
        finestra.contentView = nil
        finestra.close()
        self.finestra = nil
        // la vista torna nella finestra che non si vede: serve per le richieste dell'importazione
        if let vista { ospita(vista) }
    }
    #else
    private func ospita(_ vista: WKWebView) {
        vista.removeFromSuperview()
        // larga come la finestra nascosta del Mac: il lettore da computer mostra la Libreria solo quando c'è posto
        vista.frame = CGRect(x: 0, y: 0, width: 1100, height: 800)
        WebParking.view.addSubview(vista)
    }

    private func mostra(_ vista: WKWebView) {
        guard finestra == nil else { return }
        let pagina = UIViewController()
        pagina.title = "Sign in to Spotify"
        vista.removeFromSuperview()
        vista.frame = pagina.view.bounds
        vista.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        pagina.view.addSubview(vista)
        pagina.navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
            self?.chiudiFinestra()
            self?.annullaTutto()
        })
        let foglio = UINavigationController(rootViewController: pagina)
        foglio.presentationController?.delegate = self
        let scena = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        var cima = scena?.keyWindow?.rootViewController
        while let sopra = cima?.presentedViewController { cima = sopra }
        cima?.present(foglio, animated: true)
        finestra = foglio
    }

    private func chiudiFinestra() {
        guard let finestra else { return }
        finestra.presentationController?.delegate = nil
        finestra.dismiss(animated: true)
        self.finestra = nil
        if let vista { ospita(vista) }
    }
    #endif

    // MARK: Attese

    private func aspetta(_ cosa: String, secondi: Double) async throws {
        if cosa.isEmpty ? dentro : modelli[cosa] != nil { return }
        let numero = UUID()
        // «Cancel» nel foglio (o il foglio chiuso) ferma l'attesa e chiude la finestra d'accesso
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (attesa: CheckedContinuation<Void, Error>) in
                if Task.isCancelled { attesa.resume(throwing: CancellationError()); return }
                attese[numero] = (cosa, attesa)
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(secondi))
                    self?.attese.removeValue(forKey: numero)?.attesa.resume(throwing: CancellationError())
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.attese.removeValue(forKey: numero)?.attesa.resume(throwing: CancellationError())
                self?.chiudiFinestra()
            }
        }
    }

    private func sveglia(_ cosa: String) {
        for (numero, voce) in attese where voce.cosa == cosa {
            attese.removeValue(forKey: numero)
            voce.attesa.resume()
        }
    }

    private func annullaTutto() {
        let pronte = attese.values
        attese.removeAll()
        pronte.forEach { $0.attesa.resume(throwing: CancellationError()) }
    }

    fileprivate func ricevuto(_ corpo: Any) {
        guard let testo = corpo as? String, let dati = testo.data(using: .utf8),
              let messaggio = try? JSONSerialization.jsonObject(with: dati) as? [String: Any] else { return }
        if let operazione = messaggio["operation"] as? String, let indirizzo = messaggio["url"] as? String,
           indirizzo.hasPrefix("https://"), URL(string: indirizzo)?.host?.hasSuffix(".spotify.com") == true,
           let intestazioni = messaggio["headers"] as? [String: String], let corpo = messaggio["body"] as? [String: Any] {
            let modello = Modello(indirizzo: indirizzo, intestazioni: intestazioni, corpo: corpo)
            modelli[operazione] = modello
            sveglia(operazione)
            // la Libreria la chiede solo il lettore con l'accesso: è un secondo segno, oltre al cookie
            if operazione.hasPrefix("library"), !dentro {
                dentro = true
                sveglia("")
            }
            // se Spotify cambia il numero della versione («libraryV4»), la richiesta vale lo stesso
            for (nome, prefisso) in [("libraryV3", "library"), ("fetchLibraryTracks", "fetchLibraryTracks")]
            where operazione != nome && operazione.hasPrefix(prefisso) && !operazione.contains("Folder") && modelli[nome] == nil {
                modelli[nome] = modello
                sveglia(nome)
            }
        }
        // anche il lettore senza accesso fa richieste (con un permesso anonimo): l'accesso c'è solo se nel deposito
        // c'è la sessione di Spotify, il cookie `sp_dc` che il sito mette dopo l'accesso (se ne guarda solo il nome)
        guard !dentro else { return }
        Task { @MainActor in
            guard !self.dentro, await self.haAccesso() else { return }
            self.dentro = true
            self.sveglia("")
        }
    }

    private func haAccesso() async -> Bool {
        guard let vista else { return false }
        let biscotti = await vista.configuration.websiteDataStore.httpCookieStore.allCookies()
        return biscotti.contains { $0.name == "sp_dc" && $0.domain.hasSuffix("spotify.com") }
    }

    // MARK: Gli script

    static let canale = "wavoSpotify"

    /// Gira solo su open.spotify.com (mai sulle pagine d'accesso): per ogni richiesta che il lettore fa da sé alla
    /// sua porta delle domande (`pathfinder`) passa all'app il nome dell'operazione, l'indirizzo, le intestazioni e
    /// il corpo. Non cambia le richieste e non ne fa di sue.
    static let copione = """
    (function () {
      'use strict';
      if (location.hostname !== 'open.spotify.com' || window.__wavoSpotify) return;
      window.__wavoSpotify = true;
      function plain(h) {
        var o = {};
        try {
          if (!h) return o;
          if (typeof Headers !== 'undefined' && h instanceof Headers) { h.forEach(function (v, k) { o[k.toLowerCase()] = String(v); }); return o; }
          if (Array.isArray(h)) { h.forEach(function (p) { o[String(p[0]).toLowerCase()] = String(p[1]); }); return o; }
          Object.keys(h).forEach(function (k) { o[k.toLowerCase()] = String(h[k]); });
        } catch (e) {}
        return o;
      }
      var originalFetch = window.fetch;
      window.fetch = function (input, init) {
        try {
          var url = typeof input === 'string' ? input : (input && input.url) || '';
          var body = init && typeof init.body === 'string' ? init.body : null;
          if (/\\/pathfinder\\//.test(url) && body) {
            var parsed = JSON.parse(body);
            var headers = Object.assign({}, plain(input && input.headers), plain(init && init.headers));
            if (parsed && parsed.operationName && headers.authorization) {
              window.webkit.messageHandlers.\(canale).postMessage(JSON.stringify({ operation: parsed.operationName, url: url, headers: headers, body: parsed }));
            }
          }
        } catch (e) {}
        return originalFetch.apply(this, arguments);
      };
    })();
    """

    /// Rifà una richiesta dalla pagina, con le intestazioni del lettore. Torna lo stato e il testo.
    static let rifai = """
    try {
      var r = await fetch(url, { method: 'POST', headers: headers, body: body, credentials: 'include' });
      return JSON.stringify({ status: r.status, body: await r.text() });
    } catch (e) { return JSON.stringify({ status: 0, error: String(e) }); }
    """
}

#if os(macOS)
extension AccessoSpotify: NSWindowDelegate {
    /// Chi chiude la finestra senza entrare ferma l'attesa.
    func windowWillClose(_ notification: Notification) {
        finestra?.contentView = nil
        finestra = nil
        if let vista { ospita(vista) }
        annullaTutto()
    }
}
#else
extension AccessoSpotify: UIAdaptivePresentationControllerDelegate {
    /// Chi chiude il foglio senza entrare ferma l'attesa.
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        finestra = nil
        if let vista { ospita(vista) }
        annullaTutto()
    }
}

extension AccessoSpotify: WKNavigationDelegate {
    /// Il lettore (open.spotify.com) come su un computer; tutto il resto (l'accesso, Google, Apple) come su un telefono.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, preferences: WKWebpagePreferences,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        preferences.preferredContentMode = navigationAction.request.url?.host == "open.spotify.com" ? .desktop : .mobile
        decisionHandler(.allow, preferences)
    }
}
#endif

extension AccessoSpotify: WKUIDelegate {
    /// «Continua con Google/Apple» aprono una finestra nuova: la si apre nella stessa vista.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil { webView.load(navigationAction.request) }
        return nil
    }
}

/// Le richieste della libreria passano dalla pagina di Spotify dentro l'app.
struct TrasportoSpotify: SpotifyWebQuerying {
    func query(operation: String, patch: String, teach: String?) async throws -> Data {
        try await AccessoSpotify.comune.richiesta(operation, cambi: patch, insegna: teach)
    }
}

/// Tiene il collegamento con lo script senza trattenere chi lo riceve.
private final class Messaggero: NSObject, WKScriptMessageHandler {
    weak var destinatario: AccessoSpotify?
    init(_ destinatario: AccessoSpotify) { self.destinatario = destinatario }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        // solo dalla pagina del lettore, cornice principale
        guard message.frameInfo.isMainFrame, message.frameInfo.request.url?.host == "open.spotify.com" else { return }
        let corpo = message.body
        MainActor.assumeIsolated { destinatario?.ricevuto(corpo) }
    }
}

/// Le risposte grezze dell'ultimo collegamento, sul Mac e solo lì (Application Support, cartella RegistroImport):
/// se una lettura va storta si guarda cosa ha risposto il servizio, senza dover rifare la prova. Si cancellano a
/// ogni nuovo collegamento; al massimo 60 file per servizio.
@MainActor
enum RegistroImport {
    private static var contatori: [String: Int] = [:]

    static func cartella() -> URL { Nucleo.cartella().appending(path: "RegistroImport") }

    static func pulisci(_ servizio: String) {
        contatori[servizio] = 0
        let gestore = FileManager.default
        guard let file = try? gestore.contentsOfDirectory(at: cartella(), includingPropertiesForKeys: nil) else { return }
        for url in file where url.lastPathComponent.hasPrefix(servizio + "-") { try? gestore.removeItem(at: url) }
    }

    static func salva(_ servizio: String, _ nome: String, _ dati: Data) {
        let numero = (contatori[servizio] ?? 0) + 1
        contatori[servizio] = numero
        guard numero <= 60 else { return }
        let pulito = nome.filter { $0.isLetter || $0.isNumber || $0 == "_" }.prefix(40)
        try? FileManager.default.createDirectory(at: cartella(), withIntermediateDirectories: true)
        try? dati.write(to: cartella().appending(path: String(format: "%@-%02d-%@.json", servizio, numero, String(pulito))))
    }
}
