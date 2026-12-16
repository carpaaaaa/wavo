#if os(macOS)
import AppKit
import WebKit

/// La finestra che ospita una vista web senza mai farsi vedere: senza bordo, lontana da ogni schermo, trasparente,
/// sorda al mouse, mai attivata. Esiste perché il motore tratta meglio una vista che sta in una finestra.
@MainActor
final class WebHost {
    let window: NSWindow

    init(view: WKWebView, size: CGSize) {
        let frame = NSRect(x: -32000, y: -32000, width: size.width, height: size.height)
        window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        window.isExcludedFromWindowsMenu = true
        window.collectionBehavior = [.stationary, .ignoresCycle, .canJoinAllSpaces]
        window.contentView = view
        window.setFrameOrigin(frame.origin)
        // in fondo alla pila e senza attivare niente: non prende né il fuoco né la tastiera
        window.orderBack(nil)
    }

    func close() {
        window.contentView = nil
        window.orderOut(nil)
        window.close()
    }
}
#endif

#if os(iOS)
import UIKit
import WebKit

/// Il posto delle viste web su iPhone e iPad. Fuori da una finestra iOS non fa partire il brano (resta in caricamento,
/// provato l'11 dic 2026 sul telefono): le piastre stanno qui, e l'app mette questa vista nella sua finestra, dietro
/// ai contenuti (`WebParking.view`). Si vede solo se niente le sta davanti; non riceve tocchi.
@MainActor
public enum WebParking {
    public static let view: UIView = {
        let vista = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 260))
        vista.isUserInteractionEnabled = false
        vista.clipsToBounds = true
        vista.accessibilityElementsHidden = true
        return vista
    }()

    static func park(_ webView: WKWebView) {
        webView.frame = CGRect(x: 0, y: 0, width: 390, height: 260)
        webView.isUserInteractionEnabled = false
        view.addSubview(webView)
    }
}
#endif
