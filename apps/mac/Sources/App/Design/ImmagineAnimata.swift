#if os(macOS)
import AppKit
#else
import UIKit
#endif
import CoreImage
import ImageIO
import SwiftUI

// Le immagini del profilo (foto e banner), ferme o animate: GIF, WebP animato e APNG, tutto con ImageIO.
//
// Come lavora, per non pesare:
// - si legge e si decodifica una volta sola, alla misura a cui si disegna (non a quella del file), e i fotogrammi si
//   condividono fra tutte le viste che mostrano la stessa immagine (la scheda e l'anteprima del foglio);
// - un'animazione che sta in memoria (40 MB di fotogrammi) si decodifica tutta in secondo piano; una più grande si
//   decodifica mentre suona, un fotogramma avanti, e ne tiene tre;
// - un solo timer per vista, con il ritardo di ogni fotogramma, e solo mentre l'immagine si vede: si ferma quando la
//   finestra è nascosta, coperta o ridotta nel Dock, quando l'app si nasconde e quando l'immagine esce dallo
//   scorrimento; con «riduci movimento» (di sistema o dell'app) resta il primo fotogramma.
// Nelle prove (solo DEBUG): `PROVA_ANIMA_T=<secondi>` disegna il fotogramma di quell'istante senza timer (le finestre
// fuori schermo non risultano visibili), `PROVA_ANIMA_FORZA=1` fa girare il timer anche così.

/// Quello che passa fra un thread e l'altro senza essere più toccato: immagini già fatte.
struct Passaggio<T>: @unchecked Sendable { let valore: T }

/// Un'immagine già letta: un fotogramma o più, con i loro tempi.
final class SequenzaImmagine: @unchecked Sendable {
    let numero: Int
    /// Quanto dura ogni fotogramma, in secondi.
    let durate: [Double]
    let durataTotale: Double
    /// Quanto pesa tenerla in memoria: tutti i fotogrammi, oppure tre se si decodificano mentre suonano.
    let costo: Int
    /// La misura del file, in pixel, e il lato lungo decodificato: dicono se basta anche per un'altra misura (`basta`).
    private let larghezzaFile: Double
    private let altezzaFile: Double
    let latoDecodificato: Double

    private let sorgente: CGImageSource
    private let opzioni: CFDictionary
    /// La sfocatura già dentro i fotogrammi, in pixel dell'immagine decodificata (0 senza): si fa una volta quando si
    /// decodifica, mai a ogni fotogramma sullo schermo (l'immagine dietro la scheda dei membri).
    private let sfocaturaPixel: Double
    private static let contestoCI = CIContext(options: [.cacheIntermediates: false])
    private let costoFotogramma: Int
    private let tuttiInMemoria: Bool
    private let serratura = NSLock()
    private let decodifica = NSLock()
    private var fotogrammi: [Int: CGImage] = [:]
    private var recenti: [Int] = []

    /// 40 MB di fotogrammi decodificati: oltre, si decodifica mentre l'animazione suona.
    static let tetto = 40 * 1024 * 1024

    /// - Parameters:
    ///   - destinazione: la misura in punti a cui si disegna (con il ritaglio che riempie).
    ///   - scala: i pixel per punto dello schermo.
    ///   - sfocatura: quanto sfocare, in punti dello schermo (0 niente).
    init?(dati: Data, destinazione: CGSize, scala: CGFloat, sfocatura: CGFloat = 0, tetto: Int = SequenzaImmagine.tetto) {
        guard let sorgente = CGImageSourceCreateWithData(dati as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let numero = CGImageSourceGetCount(sorgente)
        guard numero > 0,
              let proprieta = CGImageSourceCopyPropertiesAtIndex(sorgente, 0, nil) as? [CFString: Any],
              let larghezza = (proprieta[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue, larghezza > 0,
              let altezza = (proprieta[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue, altezza > 0 else { return nil }
        // la parte lunga dell'immagine, una volta che riempie la destinazione, alla scala dello schermo; mai oltre il file
        let riempie = max(destinazione.width / larghezza, destinazione.height / altezza)
        let lungo = Self.latoLungo(larghezza: larghezza, altezza: altezza, destinazione: destinazione, scala: scala)
        let fattore = lungo / max(larghezza, altezza)
        self.larghezzaFile = larghezza
        self.altezzaFile = altezza
        self.latoDecodificato = lungo
        let costoFotogramma = Int((larghezza * fattore).rounded(.up) * (altezza * fattore).rounded(.up)) * 4
        self.sorgente = sorgente
        self.numero = numero
        // un punto sullo schermo vale `fattore / riempie` pixel dell'immagine decodificata
        self.sfocaturaPixel = sfocatura > 0 ? Double(sfocatura) * fattore / max(0.0001, riempie) : 0
        self.costoFotogramma = costoFotogramma
        self.tuttiInMemoria = costoFotogramma * numero <= tetto
        self.costo = tuttiInMemoria ? costoFotogramma * numero : costoFotogramma * 3
        self.opzioni = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(lungo),
        ] as CFDictionary
        let durate = (0..<numero).map { Self.ritardo(sorgente, $0) }
        self.durate = durate
        self.durataTotale = durate.reduce(0, +)
    }

    /// Il lato lungo, in pixel, che serve per disegnare un file di quella misura a `destinazione` col ritaglio che
    /// riempie, alla scala dello schermo: almeno 64, mai oltre il file.
    static func latoLungo(larghezza: Double, altezza: Double, destinazione: CGSize, scala: CGFloat) -> Double {
        let riempie = max(destinazione.width / larghezza, destinazione.height / altezza)
        return min(max(larghezza, altezza), max(64, (max(larghezza, altezza) * riempie * scala).rounded(.up)))
    }

    /// Vero se i fotogrammi decodificati bastano anche per disegnare a `destinazione`: la stessa immagine a una misura
    /// che cade nello stesso gradino del deposito (una foto di 34 punti e una di 88, un banner largo e uno alto) può
    /// chiederne di più.
    func basta(per destinazione: CGSize, scala: CGFloat) -> Bool {
        Self.latoLungo(larghezza: larghezzaFile, altezza: altezzaFile, destinazione: destinazione, scala: scala) <= latoDecodificato + 0.5
    }

    /// Vero se si anima. Un'animazione sfocata troppo grande per stare in memoria resta sul primo fotogramma: se no ogni
    /// fotogramma andrebbe sfocato mentre suona, cioè a ogni fotogramma sullo schermo.
    var animata: Bool { numero > 1 && !(sfocaturaPixel > 0.5 && !tuttiInMemoria) }

    /// Il ritardo di un fotogramma, com'è nei metadati di GIF, WebP o APNG; i troppo brevi valgono 0,1 s come nei browser.
    private static func ritardo(_ sorgente: CGImageSource, _ indice: Int) -> Double {
        guard let proprieta = CGImageSourceCopyPropertiesAtIndex(sorgente, indice, nil) as? [CFString: Any] else { return 0.1 }
        let voci: [(CFString, CFString, CFString)] = [
            (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime),
            (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime),
            (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime),
        ]
        for (dizionario, senzaLimite, conLimite) in voci {
            guard let dentro = proprieta[dizionario] as? [CFString: Any] else { continue }
            let valore = (dentro[senzaLimite] as? NSNumber)?.doubleValue ?? (dentro[conLimite] as? NSNumber)?.doubleValue
            if let valore { return valore < 0.02 ? 0.1 : valore }
        }
        return 0.1
    }

    /// Il fotogramma, se è già in memoria.
    func inMemoria(_ indice: Int) -> CGImage? {
        serratura.lock()
        defer { serratura.unlock() }
        return fotogrammi[indice]
    }

    /// Il fotogramma, decodificandolo se serve. Va chiamata fuori dal thread principale per quelli che non ci sono ancora.
    func fotogramma(_ indice: Int) -> CGImage? {
        guard (0..<numero).contains(indice) else { return nil }
        if let fatto = inMemoria(indice) { return fatto }
        decodifica.lock()
        defer { decodifica.unlock() }
        if let fatto = inMemoria(indice) { return fatto }
        guard var immagine = CGImageSourceCreateThumbnailAtIndex(sorgente, indice, opzioni) else { return nil }
        if sfocaturaPixel > 0.5 {
            // i bordi si allungano prima di sfocare, così ai lati non entra il trasparente
            let base = CIImage(cgImage: immagine)
            let sfocata = base.clampedToExtent().applyingGaussianBlur(sigma: sfocaturaPixel).cropped(to: base.extent)
            if let fatta = Self.contestoCI.createCGImage(sfocata, from: base.extent) { immagine = fatta }
        }
        serratura.lock()
        fotogrammi[indice] = immagine
        if !tuttiInMemoria {
            recenti.append(indice)
            if recenti.count > 3 { fotogrammi[recenti.removeFirst()] = nil }
        }
        serratura.unlock()
        return immagine
    }

    /// Decodifica tutti i fotogrammi, uno dopo l'altro (solo se stanno in memoria). In secondo piano.
    func scaldaTutto() {
        guard tuttiInMemoria else { return }
        for indice in 0..<numero { _ = fotogramma(indice) }
    }

    /// Il fotogramma che si vede a quell'istante (da 0 alla durata totale, poi si ricomincia).
    func indice(a istante: Double) -> Int {
        guard durataTotale > 0 else { return 0 }
        var resto = istante.truncatingRemainder(dividingBy: durataTotale)
        for (posto, durata) in durate.enumerated() {
            if resto < durata { return posto }
            resto -= durata
        }
        return numero - 1
    }
}

/// Le sequenze già lette, per tutte le viste: la stessa immagine alla stessa misura si decodifica una volta sola.
@MainActor
final class DepositoSequenze {
    static let comune = DepositoSequenze()

    private var pronte: [String: SequenzaImmagine] = [:]
    private var ordine: [String] = []
    private var inCorso: [String: Task<SequenzaImmagine?, Never>] = [:]
    private var pesoTotale = 0
    /// Quanto possono pesare tutte insieme, fra quelle tenute.
    private let tettoTotale = 120 * 1024 * 1024

    /// La misura a cui si decodifica, a gradini, così la scheda e l'anteprima (330 e 300 punti) condividono.
    static func gradino(_ lungo: CGFloat) -> Int {
        [256, 512, 768, 1024, 1536, 2048].first { CGFloat($0) >= lungo } ?? 2048
    }

    func sequenza(per url: URL, destinazione: CGSize, scala: CGFloat, sfocatura: CGFloat = 0) async -> SequenzaImmagine? {
        // la sfocatura a gradini di un punto: il cursore del foglio non rifà la stessa immagine a ogni pixel
        let sfocatura = sfocatura.rounded()
        let chiave = "\(url.absoluteString)#\(Self.gradino(max(destinazione.width, destinazione.height) * scala))#\(Int(sfocatura))"
        // nello stesso gradino può esserci la stessa immagine decodificata più piccola (la foto di una riga della classifica
        // prima di quella del profilo, un banner largo prima di uno alto): se non basta per questa misura si decodifica di
        // nuovo, e la più grande prende il suo posto
        if let fatta = pronte[chiave], fatta.basta(per: destinazione, scala: scala) {
            ordine.removeAll { $0 == chiave }
            ordine.append(chiave)
            return fatta
        }
        if let lavoro = inCorso[chiave], let fatta = await lavoro.value, fatta.basta(per: destinazione, scala: scala) { return fatta }
        let lavoro = Task.detached(priority: .userInitiated) { () -> SequenzaImmagine? in
            guard let dati = await Self.leggi(url),
                  let sequenza = SequenzaImmagine(dati: dati, destinazione: destinazione, scala: scala, sfocatura: sfocatura) else { return nil }
            _ = sequenza.fotogramma(0)
            if sequenza.animata {
                // il resto in secondo piano: il primo fotogramma è già pronto e si può disegnare
                Task.detached(priority: .utility) { sequenza.scaldaTutto() }
            }
            return sequenza
        }
        inCorso[chiave] = lavoro
        let fatta = await lavoro.value
        if inCorso[chiave] == lavoro { inCorso[chiave] = nil }
        // una più piccola, finita dopo, non prende il posto di una più grande
        if let fatta, (pronte[chiave]?.latoDecodificato ?? 0) <= fatta.latoDecodificato {
            if let vecchia = pronte.removeValue(forKey: chiave) {
                pesoTotale -= vecchia.costo
                ordine.removeAll { $0 == chiave }
            }
            pronte[chiave] = fatta
            ordine.append(chiave)
            pesoTotale += fatta.costo
            while pesoTotale > tettoTotale, ordine.count > 1 {
                let vecchia = ordine.removeFirst()
                if let tolta = pronte.removeValue(forKey: vecchia) { pesoTotale -= tolta.costo }
            }
        }
        return fatta
    }

    private nonisolated static func leggi(_ url: URL) async -> Data? {
        guard Indirizzi.siApre(url) else { return nil }
        if url.isFileURL { return try? Data(contentsOf: url) }
        return try? await URLSession.shared.data(from: url).0
    }
}

/// Toglie dal centro delle notifiche quello che una vista aveva chiesto, quando la vista sparisce.
final class Osservatori: @unchecked Sendable {
    var voci: [NSObjectProtocol] = []

    func toglie() {
        voci.forEach { NotificationCenter.default.removeObserver($0) }
        voci = []
    }

    deinit { toglie() }
}

#if os(macOS)
/// La vista che disegna l'immagine: un livello con il fotogramma, ritagliato a riempire, e il timer dell'animazione.
/// Su iPhone ce n'è una sua, con le stesse parti (apps/ios, `VistaAnimataTelefono.swift`).
@MainActor
final class VistaAnimata: NSView {
    var raggio: CGFloat = 0 { didSet { needsLayout = true } }
    /// Falso tiene il primo fotogramma (movimento ridotto).
    var anima = true { didSet { if oldValue != anima { rivaluta() } } }
    /// Falso quando l'immagine è uscita dallo scorrimento (lo dice SwiftUI).
    var inVista = true { didSet { if oldValue != inVista { rivaluta() } } }
    /// Chiamata quando arriva il primo fotogramma.
    var quandoPronta: (() -> Void)?
    /// Quanto sfocare, in punti (0 niente): si rilegge l'immagine con la sfocatura già dentro. Mentre il cursore del
    /// foglio si muove si aspetta che si fermi (un quarto di secondo): una GIF non si rifà sfocata a ogni punto.
    var sfocatura: CGFloat = 0 {
        didSet {
            guard oldValue.rounded() != sfocatura.rounded(), url != nil else { return }
            attesaSfocatura?.cancel()
            attesaSfocatura = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, let self else { return }
                self.gradinoCaricato = 0
                self.carica()
            }
        }
    }
    private var attesaSfocatura: Task<Void, Never>?

    private let strato = CALayer()
    private var url: URL?
    private var gradinoCaricato = 0
    /// Quante volte si è riprovato a leggere questa immagine dopo un errore.
    private var tentativi = 0
    private var sequenza: SequenzaImmagine?
    private var indice = 0
    private var timer: Timer?
    private var aspettando = false
    private var compito: Task<Void, Never>?
    private let osservatori = Osservatori()
    private var osservaScorrimento: NSObjectProtocol?

    /// Solo nelle prove.
    private let istanteFisso: Double? = Prova.valore("PROVA_ANIMA_T").flatMap(Double.init)
    private let forza = Prova.valore("PROVA_ANIMA_FORZA") != nil

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        strato.contentsGravity = .resizeAspectFill
        strato.magnificationFilter = .linear
        strato.minificationFilter = .trilinear
        strato.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(strato)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("non si crea da file") }

    // è solo un'immagine: i clic passano a quello che c'è sotto
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    // MARK: Caricare

    func mostra(_ nuovo: URL) {
        guard nuovo != url else { return }
        url = nuovo
        gradinoCaricato = 0
        tentativi = 0
        azzera()
        carica()
    }

    private func azzera() {
        fermaTimer()
        compito?.cancel()
        sequenza = nil
        indice = 0
        aspettando = false
        strato.contents = nil
    }

    private func carica() {
        guard let url, bounds.width > 1, bounds.height > 1 else { return }
        let scala = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let gradino = DepositoSequenze.gradino(max(bounds.width, bounds.height) * scala)
        guard gradino != gradinoCaricato else { return }
        gradinoCaricato = gradino
        let destinazione = bounds.size
        let sfocatura = self.sfocatura
        compito?.cancel()
        compito = Task { [weak self] in
            let trovata = await DepositoSequenze.comune.sequenza(per: url, destinazione: destinazione, scala: scala, sfocatura: sfocatura)
            guard !Task.isCancelled, let vista = self, vista.url == url else { return }
            guard let trovata else {
                // la rete ha mancato un colpo: prima la foto restava vuota per sempre, perché lo stesso gradino non si
                // richiedeva più. Si riprova poco dopo, qualche volta e non di più. Il gradino resta segnato intanto,
                // così i ridisegni della vista non la richiedono a ogni passaggio.
                guard vista.tentativi < 3 else { return }
                vista.tentativi += 1
                let attesa = Double(vista.tentativi) * 10
                try? await Task.sleep(for: .seconds(attesa))
                guard !Task.isCancelled, let vista = self, vista.url == url else { return }
                vista.gradinoCaricato = 0
                vista.carica()
                return
            }
            vista.arriva(trovata)
        }
    }

    private func arriva(_ nuova: SequenzaImmagine) {
        fermaTimer()
        sequenza = nuova
        aspettando = false
        indice = istanteFisso.map { nuova.indice(a: $0) } ?? 0
        if let figura = nuova.inMemoria(indice) ?? nuova.fotogramma(indice) {
            mostraFotogramma(figura)
            quandoPronta?()
        }
        rivaluta()
    }

    private func mostraFotogramma(_ figura: CGImage) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        strato.contents = figura
        CATransaction.commit()
    }

    // MARK: Animare

    private var vedibile: Bool {
        if forza { return true }
        guard let finestra = window, finestra.occlusionState.contains(.visible), !finestra.isMiniaturized,
              !isHiddenOrHasHiddenAncestor, !NSApp.isHidden else { return false }
        let visibile = visibleRect
        return visibile.width > 1 && visibile.height > 1
    }

    /// Decide se il timer deve girare: l'immagine si anima, c'è qualcosa da animare e si vede.
    private func rivaluta() {
        guard let sequenza else { return }
        let gira = anima && istanteFisso == nil && sequenza.animata && inVista && vedibile
        if gira {
            if timer == nil && !aspettando { programma() }
        } else {
            fermaTimer()
            // movimento ridotto: si torna al primo fotogramma
            if !anima, istanteFisso == nil, indice != 0, let primo = sequenza.inMemoria(0) ?? sequenza.fotogramma(0) {
                indice = 0
                mostraFotogramma(primo)
            }
        }
    }

    private func fermaTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func programma() {
        guard let sequenza else { return }
        fermaTimer()
        let prossimo = Timer(timeInterval: max(0.02, sequenza.durate[indice]), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.avanza() }
        }
        RunLoop.main.add(prossimo, forMode: .common)
        timer = prossimo
    }

    private func avanza() {
        timer = nil
        guard let sequenza, anima, inVista, vedibile else { return }
        let dopo = (indice + 1) % sequenza.numero
        if let figura = sequenza.inMemoria(dopo) {
            indice = dopo
            mostraFotogramma(figura)
            precarica(dopo)
            programma()
        } else {
            // il fotogramma non è ancora pronto: si decodifica fuori dal thread principale e si va avanti appena c'è
            aspettando = true
            let incarto = Passaggio(valore: sequenza)
            Task { [weak self] in
                let fatta = await Task.detached(priority: .userInitiated) { Passaggio(valore: incarto.valore.fotogramma(dopo)) }.value
                guard let self, self.sequenza === incarto.valore else { return }
                self.aspettando = false
                guard let figura = fatta.valore else { self.programma(); return }
                self.indice = dopo
                self.mostraFotogramma(figura)
                self.precarica(dopo)
                if self.anima, self.inVista, self.vedibile { self.programma() }
            }
        }
    }

    /// Mentre si vede un fotogramma, si prepara il successivo (quando non sono tutti in memoria).
    private func precarica(_ indice: Int) {
        guard let sequenza else { return }
        let prossimo = (indice + 1) % sequenza.numero
        guard sequenza.inMemoria(prossimo) == nil else { return }
        let incarto = Passaggio(valore: sequenza)
        Task.detached(priority: .utility) { _ = incarto.valore.fotogramma(prossimo) }
    }

    // MARK: Vista

    override func layout() {
        super.layout()
        let mezzo = min(bounds.width, bounds.height) / 2
        layer?.cornerRadius = min(raggio, mezzo)
        layer?.cornerCurve = raggio >= mezzo ? .circular : .continuous
        strato.frame = bounds
        strato.contentsScale = window?.backingScaleFactor ?? 2
        // la prima volta che la vista ha una misura si legge l'immagine; se la misura cresce molto, si rilegge
        if url != nil, bounds.width > 1, sequenza == nil || gradinoCaricato < DepositoSequenze.gradino(max(bounds.width, bounds.height) * (window?.backingScaleFactor ?? 2)) {
            carica()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        osservatori.toglie()
        if let osservaScorrimento { NotificationCenter.default.removeObserver(osservaScorrimento) }
        osservaScorrimento = nil
        if let finestra = window {
            let centro = NotificationCenter.default
            let ascolta: (Notification.Name, AnyObject?) -> Void = { nome, oggetto in
                self.osservatori.voci.append(centro.addObserver(forName: nome, object: oggetto, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.rivaluta() }
                })
            }
            ascolta(NSWindow.didChangeOcclusionStateNotification, finestra)
            ascolta(NSWindow.didMiniaturizeNotification, finestra)
            ascolta(NSWindow.didDeminiaturizeNotification, finestra)
            ascolta(NSApplication.didHideNotification, nil)
            ascolta(NSApplication.didUnhideNotification, nil)
            // lo scorrimento: quando l'immagine esce dall'area che si vede, il timer si ferma
            if let taglio = enclosingScrollView?.contentView {
                taglio.postsBoundsChangedNotifications = true
                ascolta(NSView.boundsDidChangeNotification, taglio)
            }
            if url != nil, sequenza == nil { carica() }
        } else {
            fermaTimer()
        }
        rivaluta()
    }

    override func viewDidHide() { super.viewDidHide(); rivaluta() }
    override func viewDidUnhide() { super.viewDidUnhide(); rivaluta() }
}

/// L'immagine del profilo (ferma o animata) dentro SwiftUI.
struct ImmagineMossa: NSViewRepresentable {
    let url: URL
    var raggio: CGFloat = 0
    var anima = true
    var inVista = true
    var sfocatura: CGFloat = 0
    var quandoPronta: () -> Void = {}

    func makeNSView(context: Context) -> VistaAnimata { VistaAnimata() }

    func updateNSView(_ vista: VistaAnimata, context: Context) {
        vista.raggio = raggio
        vista.anima = anima
        vista.inVista = inVista
        vista.quandoPronta = quandoPronta
        // prima la sfocatura: la prima lettura la porta già dentro
        vista.sfocatura = sfocatura
        vista.mostra(url)
    }
}
#endif

/// Un'immagine del profilo: ferma o animata, dalla rete o da un file appena scelto. Riempie lo spazio e si ritaglia.
/// Si ferma da sola con il movimento ridotto (`effettiSpenti`), fuori dallo scorrimento e con la finestra nascosta.
struct Immagine: View {
    let url: URL?
    var raggio: CGFloat = 0
    /// Falso tiene ferme le immagini animate.
    var anima = true
    /// Quanto sfocarla, in punti: la sfocatura sta già nei fotogrammi decodificati (niente filtri sullo schermo).
    var sfocatura: CGFloat = 0

    @Environment(\.effettiSpenti) private var spenti
    @State private var pronta = false
    @State private var inVista = true

    var body: some View {
        if let url {
            ZStack {
                ImmagineMossa(url: url, raggio: raggio, anima: anima && !spenti, inVista: inVista, sfocatura: sfocatura) { pronta = true }
                // il piano grigio sta lì finché l'immagine non c'è
                Tema.piano.opacity(pronta ? 0 : 1).allowsHitTesting(false)
            }
            .clipShape(.rect(cornerRadius: raggio, style: .continuous))
            .animation(Tema.breve, value: pronta)
            .onChange(of: url) { pronta = false }
            .onScrollVisibilityChange(threshold: 0.02) { inVista = $0 }
        } else {
            Copertina(url: nil, raggio: raggio)
        }
    }
}
