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
