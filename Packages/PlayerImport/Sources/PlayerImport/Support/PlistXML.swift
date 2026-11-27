import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// Un lettore minimo di property list in XML, per quando quello di sistema non c'è o rifiuta il file
/// (capita con librerie esportate che hanno caratteri fuori posto).
final class PlistXMLReader: NSObject, XMLParserDelegate {
    /// Un contenitore in costruzione. È una classe perché una libreria ha decine di migliaia di voci
    /// e copiarle a ogni aggiunta costerebbe troppo.
    private final class Node {
        var dictionary: [String: Any] = [:]
        var list: [Any] = []
        var key: String?
        let isList: Bool

        init(isList: Bool) { self.isList = isList }
        var value: Any { isList ? list : dictionary }
    }

    private var stack: [Node] = []
    private var text = ""
    private var root: Any?

    static func parse(_ data: Data) -> Any? {
        let reader = PlistXMLReader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        parser.shouldResolveExternalEntities = false
        guard parser.parse() else { return nil }
        return reader.root
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        text = ""
        switch elementName {
        case "dict": stack.append(Node(isList: false))
        case "array": stack.append(Node(isList: true))
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        switch elementName {
        case "key": stack.last?.key = text
        case "string": add(text)
        case "integer": add(Int(text.trimmed) ?? 0)
        case "real": add(Double(text.trimmed) ?? 0)
        case "true": add(true)
        case "false": add(false)
        case "date": add(ImportDates.parse(text) as Any? ?? text)
        case "data": add(Data(base64Encoded: text.filter { !$0.isWhitespace }) ?? Data())
        case "dict", "array":
            if let done = stack.popLast() { add(done.value) }
        default: break
        }
        text = ""
    }

    /// Mette un valore dove tocca: nel dizionario sotto la chiave in attesa, in coda alla lista, o in cima a tutto.
    private func add(_ value: Any) {
        guard let node = stack.last else { root = value; return }
        if node.isList {
            node.list.append(value)
        } else if let key = node.key {
            node.dictionary[key] = value
            node.key = nil
        }
    }
}
