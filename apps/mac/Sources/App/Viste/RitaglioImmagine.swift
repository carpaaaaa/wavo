#if os(macOS)
import AppKit
#else
import UIKit
#endif
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// Il ritaglio di un'immagine prima di caricarla (carpa, 30 novembre): si sposta trascinando, si ingrandisce col cursore,
// col pizzico del trackpad o con la rotella, si ruota a passi di 90 gradi coi tasti o liberamente col gesto di rotazione
// del trackpad (che scatta morbido sugli angoli retti), e sopra c'è la forma vera: il cerchio della foto, il rettangolo
// del banner, la scheda intera per l'immagine dietro la scheda. «Done» scrive un file già ritagliato e ruotato davvero,
// alla misura che si carica: i pixel sono dritti, senza orientamento EXIF (niente immagini che altrove tornano storte).
//
// Le immagini animate (GIF, WebP, APNG con più fotogrammi) non si ritagliano né si ruotano: si mostrano centrate così
// come sono e si caricano intere (ritagliare ogni fotogramma vorrebbe dire rifare l'animazione). Lo dice anche il riquadro.

/// Cosa si ritaglia: decide la forma sopra l'immagine e la misura del file che parte.
enum FormaRitaglio: String, Hashable {
    case foto, banner, scheda

    /// Larghezza su altezza della forma: il banner come sulla scheda (330 per 118), la scheda come una scheda tipica
    /// (300 per 560).
    var proporzione: CGFloat {
        switch self {
        case .foto: 1
        case .banner: 330 / 118
        case .scheda: 300 / 560
        }
    }

    /// I pixel del file ritagliato: foto 512 x 512, banner 1500 x 536, scheda 900 x 1680. Il server guarda solo il peso
    /// (4 MB la foto, 8 MB banner e sfondo): a queste misure un JPEG sta sotto il mezzo mega.
    var pixel: CGSize {
        switch self {
        case .foto: CGSize(width: 512, height: 512)
        case .banner: CGSize(width: 1500, height: 536)
        case .scheda: CGSize(width: 900, height: 1680)
        }
    }

    /// La forma sullo schermo, dentro il riquadro di ritaglio, in punti.
    var cornice: CGSize {
        switch self {
        case .foto: CGSize(width: 260, height: 260)
        // su iPhone la forma del banner deve stare nello schermo: il file che esce ha gli stessi pixel
        case .banner: CGSize(width: Piattaforma.telefono ? 320 : 440, height: (Piattaforma.telefono ? 320 : 440) / proporzione)
        case .scheda: CGSize(width: 190, height: 190 / proporzione)
        }
    }

    var titolo: String {
        switch self {
        case .foto: "Crop your photo"
        case .banner: "Crop your banner"
        case .scheda: "Crop your card image"
        }
    }
}

/// Un'immagine aperta per il ritaglio: già girata per il verso giusto (EXIF), alla misura che basta.
struct ImmagineDaRitagliare: Identifiable {
    let id = UUID()
    let file: URL
    let forma: FormaRitaglio
    /// L'immagine ferma da ritagliare, coi pixel già dritti; nulla per un'animazione, che non si ritaglia.
    let figura: CGImage?
    /// Vero per GIF, WebP o APNG con più fotogrammi.
    let animata: Bool

    /// Legge il file: verso dell'EXIF già applicato ai pixel e lato lungo al massimo 4096 pixel (più non serve).
    init?(file: URL, forma: FormaRitaglio) {
        guard let sorgente = CGImageSourceCreateWithURL(file as CFURL, nil), CGImageSourceGetCount(sorgente) > 0 else { return nil }
        self.file = file
        self.forma = forma
        animata = Self.animata(sorgente)
        if animata {
            figura = nil
        } else {
            let opzioni = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                           kCGImageSourceThumbnailMaxPixelSize: 4096] as CFDictionary
            guard let letta = CGImageSourceCreateThumbnailAtIndex(sorgente, 0, opzioni) else { return nil }
            figura = letta
        }
    }

    /// Vero solo per un'animazione: una GIF, un PNG (APNG) o un WebP con più fotogrammi e il ritardo fra un fotogramma e
    /// l'altro nei suoi metadati. Un HEIC con più immagini, un JPEG MPO (le foto «3D» o in profondità) o un TIFF a più
    /// pagine hanno più immagini ma non sono animazioni: si ritagliano dalla prima come le altre.
    static func animata(_ sorgente: CGImageSource) -> Bool {
        guard CGImageSourceGetCount(sorgente) > 1, let tipo = CGImageSourceGetType(sorgente) as String? else { return false }
        let voci: [String: (CFString, [CFString])] = [
            UTType.gif.identifier: (kCGImagePropertyGIFDictionary, [kCGImagePropertyGIFDelayTime, kCGImagePropertyGIFUnclampedDelayTime]),
            UTType.png.identifier: (kCGImagePropertyPNGDictionary, [kCGImagePropertyAPNGDelayTime, kCGImagePropertyAPNGUnclampedDelayTime]),
            UTType.webP.identifier: (kCGImagePropertyWebPDictionary, [kCGImagePropertyWebPDelayTime, kCGImagePropertyWebPUnclampedDelayTime]),
        ]
        guard let (dizionario, ritardi) = voci[tipo] else { return false }
        // il ritardo sta nei fotogrammi: basta il primo, o il secondo se il primo non lo dice
        return [0, 1].contains { indice in
            guard let proprieta = CGImageSourceCopyPropertiesAtIndex(sorgente, indice, nil) as? [CFString: Any],
                  let dentro = proprieta[dizionario] as? [CFString: Any] else { return false }
            return ritardi.contains { dentro[$0] != nil }
        }
    }
}

/// La cartella dei file ritagliati, nella cartella temporanea: un file per ogni «Done», che serve finché non è caricato.
enum CartellaRitagli {
    static var url: URL { FileManager.default.temporaryDirectory.appendingPathComponent("ritagli", isDirectory: true) }

    /// Cancella il file se sta proprio nella cartella dei ritagli: un file scelto da chi usa l'app (un'animazione, o uno
    /// che non si legge come immagine, passano così come sono) non si tocca mai. I percorsi si confrontano risolti
    /// (`/var` e `/private/var` sono la stessa cartella).
    static func cancella(_ file: URL) {
        guard file.isFileURL else { return }
        let padre = file.resolvingSymlinksInPath().deletingLastPathComponent().standardizedFileURL.path
        let ritagli = url.resolvingSymlinksInPath().standardizedFileURL.path
        guard padre == ritagli else { return }
        try? FileManager.default.removeItem(at: file)
    }

    /// Svuota la cartella: all'avvio dell'app vera (mai nelle catture e nelle prove, che userebbero la stessa cartella
    /// temporanea mentre l'app è aperta e le porterebbero via un ritaglio non ancora caricato).
    static func svuota() {
        try? FileManager.default.removeItem(at: url)
    }
}

/// I conti del ritaglio, senza viste: dove sta l'immagine rispetto alla forma e quanto è grande. Coordinate dello
/// schermo (y in giù), in punti, rispetto al centro della forma; l'angolo è in gradi, positivo in senso orario.
struct GeometriaRitaglio: Equatable {
    /// I pixel dell'immagine dritta.
    var immagine: CGSize
    /// La forma, in punti.
    var cornice: CGSize
    var angolo: Double = 0
    /// Da 1 (la forma è appena coperta, a quell'angolo) a 5.
    var zoom: CGFloat = 1
    /// Dov'è il centro dell'immagine rispetto al centro della forma.
    var spostamento: CGSize = .zero

    static let zoomMassimo: CGFloat = 5

    private var radianti: Double { angolo * .pi / 180 }

    /// I punti per pixel a zoom 1: la scala più piccola per cui l'immagine girata copre tutta la forma, senza angoli
    /// vuoti. Cambia con l'angolo: a 45 gradi serve più immagine che a 0.
    var scalaMinima: CGFloat {
        let c = abs(cos(radianti)), s = abs(sin(radianti))
        let w = cornice.width, h = cornice.height
        return max((w * c + h * s) / max(1, immagine.width), (w * s + h * c) / max(1, immagine.height))
    }

    /// I punti per pixel adesso.
    var scala: CGFloat { scalaMinima * zoom }

    /// Lo spostamento più vicino a quello dato che tiene la forma tutta dentro l'immagine girata. Nelle coordinate
    /// dell'immagine (girate di -angolo) i limiti sono un rettangolo: si stringe lì e si torna indietro.
    func limitato(_ s: CGSize) -> CGSize {
        let c = cos(radianti), sn = sin(radianti)
        func dentro(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * c + p.y * sn, y: -p.x * sn + p.y * c) }
        func fuori(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * c - p.y * sn, y: p.x * sn + p.y * c) }
        let mezzoW = immagine.width * scala / 2, mezzoH = immagine.height * scala / 2
        let angoli = [CGPoint(x: -cornice.width / 2, y: -cornice.height / 2), CGPoint(x: cornice.width / 2, y: -cornice.height / 2),
                      CGPoint(x: -cornice.width / 2, y: cornice.height / 2), CGPoint(x: cornice.width / 2, y: cornice.height / 2)].map(dentro)
        let minX = angoli.map(\.x).max()! - mezzoW, maxX = angoli.map(\.x).min()! + mezzoW
        let minY = angoli.map(\.y).max()! - mezzoH, maxY = angoli.map(\.y).min()! + mezzoH
        let d = dentro(CGPoint(x: s.width, y: s.height))
        let stretto = CGPoint(x: minX > maxX ? (minX + maxX) / 2 : min(maxX, max(minX, d.x)),
                              y: minY > maxY ? (minY + maxY) / 2 : min(maxY, max(minY, d.y)))
        let indietro = fuori(stretto)
        return CGSize(width: indietro.x, height: indietro.y)
    }

    /// Lo stesso ritaglio con lo spostamento rimesso dentro i limiti.
    var aPosto: GeometriaRitaglio {
        var g = self
        g.zoom = min(Self.zoomMassimo, max(1, zoom))
        g.spostamento = limitato(spostamento)
        return g
    }

    /// Un angolo vicino a un angolo retto (entro 4 gradi) ci scatta sopra.
    static func scatta(_ angolo: Double) -> Double {
        let retto = (angolo / 90).rounded() * 90
        return abs(angolo - retto) < 4 ? retto : angolo
    }
}

/// Il riquadro del ritaglio: sta sopra il foglio del profilo (dentro, non un foglio a parte), con «Cancel» e «Done».
struct RitaglioImmagine: View {
    let immagine: ImmagineDaRitagliare
    let annulla: () -> Void
    /// Il file da caricare: ritagliato e ruotato, o quello di partenza per un'animazione.
    let fatto: (URL) -> Void

    @Environment(\.accessibilityReduceMotion) private var fermo
    @State private var geometria: GeometriaRitaglio
    @State private var zoomAllInizio: CGFloat?
    @State private var spostamentoAllInizio: CGSize?
    @State private var angoloAllInizio: Double?
    @State private var rotella: Any?
    #if os(macOS)
    /// Una vista AppKit grande quanto il riquadro: dice se un giro della rotella cade lì (vedi `ascoltaRotella`).
    @State private var zona = ZonaRotellaVista()
    #endif
    @State private var avviso: String?

    init(immagine: ImmagineDaRitagliare, annulla: @escaping () -> Void, fatto: @escaping (URL) -> Void) {
        self.immagine = immagine
        self.annulla = annulla
        self.fatto = fatto
        let lati = immagine.figura.map { CGSize(width: $0.width, height: $0.height) } ?? CGSize(width: 1, height: 1)
        var g = GeometriaRitaglio(immagine: lati, cornice: immagine.forma.cornice)
        // solo nelle prove: `PROVA_RITAGLIO_ANGOLO=<gradi>` e `PROVA_RITAGLIO_ZOOM=<da 1 a 5>` fissano la vista per le catture
        if let angolo = Prova.valore("PROVA_RITAGLIO_ANGOLO").flatMap(Double.init) { g.angolo = angolo }
        if let zoom = Prova.valore("PROVA_RITAGLIO_ZOOM").flatMap(Double.init) { g.zoom = CGFloat(zoom) }
        _geometria = State(initialValue: g.aPosto)
    }

    private var cornice: CGSize { immagine.forma.cornice }

    var body: some View {
        ZStack {
            Tema.fondo.opacity(0.94)
                .contentShape(.rect)
                .onTapGesture {}
            VStack(alignment: .leading, spacing: 16) {
                Text(immagine.forma.titolo).carattere(17, .grassetto, stretto: -0.02).foregroundStyle(Tema.inchiostro)
                riquadro
                    .frame(width: Piattaforma.telefono ? max(300, cornice.width + 30) : 460, height: max(cornice.height + 40, 300))
                    .background(Tema.piano, in: .rect(cornerRadius: 18, style: .continuous))
                    .clipShape(.rect(cornerRadius: 18, style: .continuous))
                if immagine.animata {
                    Text("Animated images can't be cropped or rotated. It will be centered as it is.")
                        .carattere(12.5).foregroundStyle(Tema.inchiostro2).fixedSize(horizontal: false, vertical: true)
                } else {
                    HStack(spacing: 10) {
                        PulsanteIcona(nome: "rotate.left", etichetta: "Rotate left", misura: 13, lato: 28) { ruota(-90) }
                        PulsanteIcona(nome: "rotate.right", etichetta: "Rotate right", misura: 13, lato: 28) { ruota(90) }
                        Rectangle().fill(Tema.filo).frame(width: 1, height: 18).padding(.horizontal, 2)
                        Icona("minus.magnifyingglass", misura: 12).foregroundStyle(Tema.inchiostro3)
                        CursorePiatto(valore: Binding(get: { Double(geometria.zoom) },
                                                      set: { geometria.zoom = CGFloat($0); geometria = geometria.aPosto }),
                                      intervallo: 1...Double(GeometriaRitaglio.zoomMassimo), etichetta: "Zoom")
                        Icona("plus.magnifyingglass", misura: 12).foregroundStyle(Tema.inchiostro3)
                    }
                    Text("Drag to move it. Pinch, scroll or use the slider to zoom. Rotate with two fingers or the buttons.")
                        .carattere(12).foregroundStyle(Tema.inchiostro3).fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    if let avviso { RigaAvviso(avviso) }
                    Spacer(minLength: 8)
                    Pillola(titolo: "Cancel", quieta: true, azione: annulla)
                    Pillola(titolo: "Done", azione: finisci)
                }
            }
            .padding(20)
            .frame(width: Piattaforma.telefono ? max(340, cornice.width + 70) : 500)
            .background(Tema.fondo, in: .rect(cornerRadius: 22, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Tema.filo) }
            .shadow(color: .black.opacity(0.18), radius: 24, y: 10)
        }
        #if os(macOS)
        .onAppear(perform: ascoltaRotella)
        .onDisappear {
            if let rotella { NSEvent.removeMonitor(rotella) }
            rotella = nil
        }
        #endif
    }

    // MARK: Il riquadro

    @ViewBuilder private var riquadro: some View {
        if let figura = immagine.figura {
            ZStack {
                Image(decorative: figura, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: CGFloat(figura.width) * geometria.scala, height: CGFloat(figura.height) * geometria.scala)
                    .rotationEffect(.degrees(geometria.angolo))
                    .offset(geometria.spostamento)
                // fuori dalla forma l'immagine si vede velata: la forma dice cosa resta
                velo
                    .allowsHitTesting(false)
                forma
                    .stroke(Color.white.opacity(0.9), lineWidth: 1.5)
                    .frame(width: cornice.width, height: cornice.height)
                    .allowsHitTesting(false)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            #if os(macOS)
            .background(ZonaRotella(vista: zona))
            #endif
            .contentShape(.rect)
            .gesture(trascina.simultaneously(with: pizzica).simultaneously(with: gira))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Image to crop")
            .accessibilityAdjustableAction { verso in
                cambia { $0.zoom += verso == .increment ? 0.25 : -0.25 }
            }
            .accessibilityAction(named: "Rotate right") { ruota(90) }
            .accessibilityAction(named: "Rotate left") { ruota(-90) }
        } else {
            // un'animazione: centrata, senza ritaglio, dentro la sua forma
            Immagine(url: immagine.file, raggio: immagine.forma == .foto ? cornice.width / 2 : 12)
                .frame(width: cornice.width, height: cornice.height)
                .clipShape(forma)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Il velo scuro fuori dalla forma: un rettangolo pieno con la forma bucata.
    private var velo: some View {
        Rectangle()
            .fill(Color.black.opacity(0.5))
            .reverseMask { forma.frame(width: cornice.width, height: cornice.height) }
    }

    private var forma: AnyShape {
        immagine.forma == .foto ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: immagine.forma == .scheda ? 16 : 10, style: .continuous))
    }

    /// Cambia la geometria e la rimette a posto (la forma resta coperta).
    private func cambia(animato: Bool = false, _ modifica: (inout GeometriaRitaglio) -> Void) {
        var nuova = geometria
        modifica(&nuova)
        withAnimation(animato && !fermo ? Tema.molla : nil) { geometria = nuova.aPosto }
    }

    /// Un quarto di giro: l'angolo va al retto più vicino in quella direzione.
    private func ruota(_ di: Double) {
        cambia(animato: true) { g in
            let retto = (g.angolo / 90).rounded() * 90
            g.angolo = retto + di
        }
    }

    private var trascina: some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { tocco in
                let inizio = spostamentoAllInizio ?? geometria.spostamento
                spostamentoAllInizio = inizio
                cambia { $0.spostamento = CGSize(width: inizio.width + tocco.translation.width, height: inizio.height + tocco.translation.height) }
            }
            .onEnded { _ in spostamentoAllInizio = nil }
    }

    private var pizzica: some Gesture {
        MagnifyGesture()
            .onChanged { gesto in
                let inizio = zoomAllInizio ?? geometria.zoom
                zoomAllInizio = inizio
                cambia { $0.zoom = inizio * gesto.magnification }
            }
            .onEnded { _ in zoomAllInizio = nil }
    }

    /// Il gesto di rotazione del trackpad: angolo libero, e vicino a un angolo retto ci scatta sopra.
    private var gira: some Gesture {
        RotateGesture()
            .onChanged { gesto in
                let inizio = angoloAllInizio ?? geometria.angolo
                angoloAllInizio = inizio
                cambia { $0.angolo = GeometriaRitaglio.scatta(inizio + gesto.rotation.degrees) }
            }
            .onEnded { _ in
                angoloAllInizio = nil
                cambia(animato: true) { $0.angolo = GeometriaRitaglio.scatta($0.angolo) }
            }
    }

    #if os(macOS)
    /// La rotella (o due dita su e giù sul trackpad) ingrandisce, solo mentre il riquadro è aperto e solo sopra
    /// l'immagine, nella finestra del foglio: altrove (il resto del foglio, la finestra dietro) l'evento torna com'era e
    /// scorre quello che deve scorrere.
    private func ascoltaRotella() {
        guard immagine.figura != nil, rotella == nil else { return }
        let zona = self.zona
        rotella = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { evento in
            guard zona.contiene(evento) else { return evento }
            let passo = evento.hasPreciseScrollingDeltas ? evento.scrollingDeltaY / 200 : evento.scrollingDeltaY / 20
            cambia { $0.zoom *= 1 + passo }
            return nil
        }
    }
    #endif

    // MARK: Il file

    private func finisci() {
        guard let figura = immagine.figura else { fatto(immagine.file); return }
        do {
            fatto(try Self.rendi(figura, forma: immagine.forma, geometria: geometria.aPosto))
        } catch {
            avviso = "Can't crop this image. Try another one."
        }
    }

    /// Disegna la forma com'è sullo schermo in un file temporaneo: pixel ruotati davvero, nessun orientamento EXIF.
    /// JPEG se l'immagine non ha trasparenza, PNG se ce l'ha. Mai più grande dei pixel che l'immagine ha davvero.
    static func rendi(_ figura: CGImage, forma: FormaRitaglio, geometria g: GeometriaRitaglio) throws -> URL {
        let cornice = g.cornice
        // i pixel dell'immagine che cadono sulla larghezza della forma: oltre non si ingrandisce
        let pixelVeri = cornice.width / g.scala
        let larghezza = max(1, min(forma.pixel.width, pixelVeri.rounded()))
        let uscita = CGSize(width: larghezza, height: max(1, (larghezza / cornice.width * cornice.height).rounded()))
        let k = uscita.width / cornice.width
        let trasparente = ![CGImageAlphaInfo.none, .noneSkipFirst, .noneSkipLast].contains(figura.alphaInfo)
        let spazio = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let contesto = CGContext(data: nil, width: Int(uscita.width), height: Int(uscita.height), bitsPerComponent: 8, bytesPerRow: 0,
                                       space: spazio, bitmapInfo: trasparente ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw Avviso("crop") }
        contesto.interpolationQuality = .high
        // coordinate dello schermo: y in giù, origine al centro della forma, in punti
        contesto.translateBy(x: 0, y: uscita.height)
        contesto.scaleBy(x: 1, y: -1)
        contesto.translateBy(x: uscita.width / 2, y: uscita.height / 2)
        contesto.scaleBy(x: k, y: k)
        contesto.translateBy(x: g.spostamento.width, y: g.spostamento.height)
        contesto.rotate(by: g.angolo * .pi / 180)
        let w = CGFloat(figura.width) * g.scala, h = CGFloat(figura.height) * g.scala
        // l'immagine si disegna dritta: in coordinate con la y in giù va capovolta una volta
        contesto.scaleBy(x: 1, y: -1)
        contesto.draw(figura, in: CGRect(x: -w / 2, y: -h / 2, width: w, height: h))
        guard let finale = contesto.makeImage() else { throw Avviso("crop") }
        let cartella = CartellaRitagli.url
        try FileManager.default.createDirectory(at: cartella, withIntermediateDirectories: true)
        let file = cartella.appendingPathComponent(UUID().uuidString + (trasparente ? ".png" : ".jpg"))
        guard let destinazione = CGImageDestinationCreateWithURL(file as CFURL, (trasparente ? UTType.png : UTType.jpeg).identifier as CFString, 1, nil)
        else { throw Avviso("crop") }
        // orientamento 1 scritto apposta: i pixel sono già dritti
        var proprieta: [CFString: Any] = [kCGImagePropertyOrientation: 1]
        if !trasparente { proprieta[kCGImageDestinationLossyCompressionQuality] = 0.88 }
        CGImageDestinationAddImage(destinazione, finale, proprieta as CFDictionary)
        guard CGImageDestinationFinalize(destinazione) else { throw Avviso("crop") }
        return file
    }
}

#if os(macOS)
/// Una vista AppKit vuota, dietro il riquadro dell'immagine e grande quanto lui: sa in che finestra sta e dove, quindi
/// dice se un evento della rotella cade lì dentro. Non prende mai clic né trascinamenti (li hanno i gesti sopra).
final class ZonaRotellaVista: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func contiene(_ evento: NSEvent) -> Bool {
        guard let finestra = window, evento.window === finestra else { return false }
        return bounds.contains(convert(evento.locationInWindow, from: nil))
    }
}

private struct ZonaRotella: NSViewRepresentable {
    let vista: ZonaRotellaVista
    func makeNSView(context: Context) -> ZonaRotellaVista { vista }
    func updateNSView(_ nsView: ZonaRotellaVista, context: Context) {}
}
#endif

extension View {
    /// Il contrario di `mask`: si vede tutto tranne la forma data.
    func reverseMask(@ViewBuilder _ forma: () -> some View) -> some View {
        mask {
            Rectangle()
                .overlay { forma().blendMode(.destinationOut) }
                .compositingGroup()
        }
    }
}

#if DEBUG
// MARK: - Prova senza finestre

/// La prova del ritaglio: `PROVA_RITAGLIO_TEST=<file.json>` all'avvio fa un'immagine asimmetrica, la ritaglia e la
/// ruota in più modi, rilegge i byte salvati e controlla i colori ai posti giusti; poi scrive il resoconto ed esce.
/// L'immagine di prova è 400 x 200: metà sinistra rossa, metà destra blu, un quadrato verde nell'angolo in alto a sinistra.
@MainActor
enum ProvaRitaglio {
    static func esegui(_ resoconto: String) -> Never {
        var esiti: [String: String] = [:]
        var bene = true
        func controlla(_ nome: String, _ ok: Bool, _ dato: String = "") {
            esiti[nome] = ok ? "ok" : "FAILED \(dato)"
            if !ok { bene = false }
        }
        guard let prova = immagineDiProva() else { scrivi(resoconto, ["immagine": "FAILED"], false) }
        let banner = FormaRitaglio.banner
        func rendi(_ angolo: Double, forma: FormaRitaglio = banner, figura: CGImage = prova) -> CGImage? {
            let g = GeometriaRitaglio(immagine: CGSize(width: figura.width, height: figura.height), cornice: forma.cornice, angolo: angolo).aPosto
            guard let file = try? RitaglioImmagine.rendi(figura, forma: forma, geometria: g) else { return nil }
            return rileggi(file)
        }

        // 0 gradi, foto (quadrata): il centro dell'immagine, metà rossa a sinistra e metà blu a destra
        if let fatta = rendi(0, forma: .foto) {
            controlla("0_gradi_misura", fatta.width == fatta.height && fatta.width <= 512, "\(fatta.width)x\(fatta.height)")
            controlla("0_gradi_sinistra_rossa", colore(fatta, 0.1, 0.5) == .rosso, "\(colore(fatta, 0.1, 0.5))")
            controlla("0_gradi_destra_blu", colore(fatta, 0.9, 0.5) == .blu, "\(colore(fatta, 0.9, 0.5))")
        } else { controlla("0_gradi", false) }

        // 90 gradi in senso orario, foto: quello che era a sinistra (rosso) va in alto, la destra (blu) in basso
        if let fatta = rendi(90, forma: .foto) {
            controlla("90_gradi_alto_rosso", colore(fatta, 0.5, 0.1) == .rosso, "\(colore(fatta, 0.5, 0.1))")
            controlla("90_gradi_basso_blu", colore(fatta, 0.5, 0.9) == .blu, "\(colore(fatta, 0.5, 0.9))")
        } else { controlla("90_gradi", false) }

        // 90 gradi, scheda (alta e stretta): l'immagine girata è alta il doppio di quanto è larga e la scheda la prende quasi
        // tutta; il verde, che era in alto a sinistra, finisce in alto a destra
        if let fatta = rendi(90, forma: .scheda) {
            controlla("90_gradi_verde_in_alto_a_destra", colore(fatta, 0.95, 0.03) == .verde, "\(colore(fatta, 0.95, 0.03))")
            controlla("90_gradi_niente_verde_in_alto_a_sinistra", colore(fatta, 0.05, 0.03) != .verde, "\(colore(fatta, 0.05, 0.03))")
        } else { controlla("90_gradi_scheda", false) }

        // 180 gradi, banner: il blu passa a sinistra, il rosso a destra
        if let fatta = rendi(180) {
            controlla("180_gradi_sinistra_blu", colore(fatta, 0.1, 0.5) == .blu, "\(colore(fatta, 0.1, 0.5))")
            controlla("180_gradi_destra_rossa", colore(fatta, 0.9, 0.5) == .rosso, "\(colore(fatta, 0.9, 0.5))")
        } else { controlla("180_gradi", false) }

        // 270 gradi (cioè 90 al contrario), scheda: il verde in basso a sinistra
        if let fatta = rendi(270, forma: .scheda) {
            controlla("270_gradi_verde_in_basso_a_sinistra", colore(fatta, 0.05, 0.97) == .verde, "\(colore(fatta, 0.05, 0.97))")
        } else { controlla("270_gradi", false) }

        // angolo libero: a 30 gradi la forma resta coperta, nessun angolo nero (il fondo del file senza immagine)
        if let fatta = rendi(30) {
            let angoli = [(0.01, 0.02), (0.99, 0.02), (0.01, 0.98), (0.99, 0.98)].map { colore(fatta, $0.0, $0.1) }
            controlla("30_gradi_angoli_coperti", !angoli.contains(.nero), "\(angoli)")
        } else { controlla("30_gradi", false) }

        // EXIF: un JPEG salvato in piedi (200 x 400) con orientamento 6 (va girato di 90 in senso orario per vederlo dritto)
        // si apre già dritto, 400 x 200 come il disegno; il file che parte ha orientamento 1 e i pixel dritti: col banner il
        // verde sta in alto a sinistra e il blu a destra
        if let girato = jpegConOrientamento6(prova), let aperta = ImmagineDaRitagliare(file: girato, forma: .banner), let dritta = aperta.figura {
            controlla("exif_letto_dritto", dritta.width == 400 && dritta.height == 200, "\(dritta.width)x\(dritta.height)")
            let g = GeometriaRitaglio(immagine: CGSize(width: dritta.width, height: dritta.height), cornice: FormaRitaglio.banner.cornice).aPosto
            if let file = try? RitaglioImmagine.rendi(dritta, forma: .banner, geometria: g), let fatta = rileggi(file) {
                let orientamento = (CGImageSourceCreateWithURL(file as CFURL, nil).flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] })?[kCGImagePropertyOrientation] as? Int
                controlla("exif_salvato_orientamento_1", orientamento == nil || orientamento == 1, "\(String(describing: orientamento))")
                controlla("exif_salvato_verde_in_alto_a_sinistra", colore(fatta, 0.03, 0.05) == .verde, "\(colore(fatta, 0.03, 0.05))")
                controlla("exif_salvato_destra_blu", colore(fatta, 0.9, 0.5) == .blu, "\(colore(fatta, 0.9, 0.5))")
            } else { controlla("exif_salvato", false) }
        } else { controlla("exif", false) }

        // i conti: lo zoom minimo a 45 gradi è più grande che a 0, e uno spostamento esagerato viene riportato dentro
        let g0 = GeometriaRitaglio(immagine: CGSize(width: 400, height: 200), cornice: CGSize(width: 260, height: 260))
        var g45 = g0
        g45.angolo = 45
        controlla("zoom_minimo_cresce_a_45", g45.scalaMinima > g0.scalaMinima, "\(g0.scalaMinima) \(g45.scalaMinima)")
        var lontano = g45
        lontano.spostamento = CGSize(width: 5000, height: -5000)
        controlla("spostamento_riportato_dentro", lontano.aPosto.spostamento.width < 5000, "\(lontano.aPosto.spostamento)")
        controlla("scatto_sugli_angoli_retti", GeometriaRitaglio.scatta(88) == 90 && GeometriaRitaglio.scatta(80) == 80)

        // animata solo una GIF, un APNG o un WebP con più fotogrammi e il ritardo: un HEIC con due immagini e un TIFF a due
        // pagine si ritagliano dalla prima immagine; una GIF di un fotogramma solo è ferma
        func aperta(_ tipo: UTType, _ quante: Int, ritardo: (CFString, CFString)?) -> ImmagineDaRitagliare? {
            multipla(tipo, Array(repeating: prova, count: quante), ritardo: ritardo).flatMap { ImmagineDaRitagliare(file: $0, forma: .foto) }
        }
        let gif = aperta(.gif, 2, ritardo: (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFDelayTime))
        controlla("gif_animata", gif?.animata == true && gif?.figura == nil, "\(String(describing: gif?.animata))")
        let apng = aperta(.png, 2, ritardo: (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGDelayTime))
        controlla("apng_animato", apng?.animata == true, "\(String(describing: apng?.animata))")
        let ferma = aperta(.gif, 1, ritardo: (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFDelayTime))
        controlla("gif_di_un_fotogramma_ferma", ferma?.animata == false && ferma?.figura != nil, "\(String(describing: ferma?.animata))")
        let tiff = aperta(.tiff, 2, ritardo: nil)
        controlla("tiff_a_due_pagine_non_animato", tiff?.animata == false && tiff?.figura?.width == 400, "\(String(describing: tiff?.animata))")
        let heic = aperta(.heic, 2, ritardo: nil)
        controlla("heic_a_due_immagini_non_animato", heic?.animata == false && heic?.figura?.width == 400, "\(String(describing: heic?.animata))")

        // il file del ritaglio si cancella dopo il caricamento; uno fuori dalla cartella dei ritagli mai
        let fuori = FileManager.default.temporaryDirectory.appendingPathComponent("prova-fuori-\(UUID().uuidString).jpg")
        try? Data([1, 2, 3]).write(to: fuori)
        CartellaRitagli.cancella(fuori)
        controlla("cancella_non_tocca_i_file_fuori", FileManager.default.fileExists(atPath: fuori.path))
        try? FileManager.default.removeItem(at: fuori)
        let g0Foto = GeometriaRitaglio(immagine: CGSize(width: 400, height: 200), cornice: FormaRitaglio.foto.cornice).aPosto
        if let ritagliato = try? RitaglioImmagine.rendi(prova, forma: .foto, geometria: g0Foto) {
            CartellaRitagli.cancella(ritagliato)
            controlla("cancella_il_ritaglio", !FileManager.default.fileExists(atPath: ritagliato.path))
        } else { controlla("cancella_il_ritaglio", false) }

        scrivi(resoconto, esiti, bene)
    }

    /// Un file con più immagini dello stesso tipo, ognuna col ritardo dato (per GIF e APNG) o senza.
    private static func multipla(_ tipo: UTType, _ figure: [CGImage], ritardo: (CFString, CFString)?) -> URL? {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("prova-multipla-\(UUID().uuidString).\(tipo.preferredFilenameExtension ?? "img")")
        guard let d = CGImageDestinationCreateWithURL(file as CFURL, tipo.identifier as CFString, figure.count, nil) else { return nil }
        for figura in figure {
            let proprieta: [CFString: Any] = ritardo.map { [$0.0: [$0.1: 0.2]] } ?? [:]
            CGImageDestinationAddImage(d, figura, proprieta as CFDictionary)
        }
        return CGImageDestinationFinalize(d) ? file : nil
    }

    private static func scrivi(_ resoconto: String, _ esiti: [String: String], _ bene: Bool) -> Never {
        let fatti: [String: Any] = ["esito": bene ? "ok" : "FAILED", "controlli": esiti]
        try? JSONSerialization.data(withJSONObject: fatti, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: resoconto))
        exit(bene ? 0 : 1)
    }

    enum Colore: String { case rosso, blu, verde, nero, altro }

    private static func immagineDiProva() -> CGImage? {
        let spazio = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let c = CGContext(data: nil, width: 400, height: 200, bitsPerComponent: 8, bytesPerRow: 0, space: spazio,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        // CG ha la y in su: «in alto» è y alta
        c.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 200, height: 200))
        c.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1)); c.fill(CGRect(x: 200, y: 0, width: 200, height: 200))
        c.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1)); c.fill(CGRect(x: 0, y: 140, width: 60, height: 60))
        return c.makeImage()
    }

    /// Lo stesso disegno salvato girato di 90 gradi al contrario, con l'EXIF 6 che dice di girarlo per vederlo dritto.
    private static func jpegConOrientamento6(_ dritta: CGImage) -> URL? {
        let spazio = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let c = CGContext(data: nil, width: dritta.height, height: dritta.width, bitsPerComponent: 8, bytesPerRow: 0, space: spazio,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        // pixel girati di 90 gradi in senso antiorario: l'orientamento 6 li rimette dritti girandoli in senso orario
        c.translateBy(x: CGFloat(dritta.height), y: 0)
        c.rotate(by: .pi / 2)
        c.draw(dritta, in: CGRect(x: 0, y: 0, width: dritta.width, height: dritta.height))
        guard let girata = c.makeImage() else { return nil }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("prova-exif-\(UUID().uuidString).jpg")
        guard let d = CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        // l'orientamento va scritto anche nel blocco TIFF, se no nel JPEG non resta
        CGImageDestinationAddImage(d, girata, [kCGImagePropertyOrientation: 6, kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFOrientation: 6],
                                               kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
        return CGImageDestinationFinalize(d) ? file : nil
    }

    /// L'immagine com'è nel file, senza applicare nessun orientamento: i pixel salvati.
    private static func rileggi(_ file: URL) -> CGImage? {
        guard let s = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(s, 0, nil)
    }

    /// Il colore al punto (x, y) in frazioni della larghezza e dell'altezza, con y in giù.
    private static func colore(_ figura: CGImage, _ x: Double, _ y: Double) -> Colore {
        let spazio = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let c = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: spazio,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return .altro }
        let px = (Double(figura.width) * x).rounded(.down), py = (Double(figura.height) * y).rounded(.down)
        // si disegna l'immagine spostata perché il pixel voluto cada nell'unico pixel del contesto (che ha la y in su)
        c.draw(figura, in: CGRect(x: -px, y: -(Double(figura.height) - 1 - py), width: Double(figura.width), height: Double(figura.height)))
        let (r, g, b) = (Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
        if r > 180, g < 80, b < 80 { return .rosso }
        if b > 180, r < 80, g < 80 { return .blu }
        if g > 180, r < 80, b < 80 { return .verde }
        if r < 40, g < 40, b < 40 { return .nero }
        return .altro
    }
}
#endif
