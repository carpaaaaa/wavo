import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Come si presenta la vista web ai siti: come il Safari di questo sistema, e basta.
///
/// WebKit da solo si ferma a «AppleWebKit/605.1.15 (KHTML, like Gecko)»; ogni browser fatto con WebKit aggiunge la
/// coda «Version/… Safari/…» con `applicationNameForUserAgent`. La versione è quella del Safari installato, perché
/// il suo motore è lo stesso che fa girare la vista: dirne un'altra farebbe arrivare codice che il motore non regge.
public enum WebIdentity {
    /// La coda da dare a `WKWebViewConfiguration.applicationNameForUserAgent`.
    public static var applicationName: String {
        #if os(macOS)
        return "Version/\(safariVersion) Safari/605.1.15"
        #else
        return "Version/\(systemVersion) Mobile/15E148 Safari/604.1"
        #endif
    }

    #if os(macOS)
    static var safariVersion: String {
        for path in ["/System/Cryptexes/App/System/Applications/Safari.app", "/Applications/Safari.app"] {
            if let version = Bundle(path: path)?.infoDictionary?["CFBundleShortVersionString"] as? String, !version.isEmpty {
                return version
            }
        }
        // Safari non si legge: si dice quello uscito con questo sistema, il più vecchio che il motore può essere
        return systemVersion
    }
    #endif

    static var systemVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion)"
    }
}
