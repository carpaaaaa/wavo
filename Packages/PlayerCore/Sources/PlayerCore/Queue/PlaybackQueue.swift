import Foundation
import PlayerModels

/// La coda di riproduzione: cosa suona, cosa viene dopo, cosa è già passato.
///
/// Dentro ci sono due file distinte. Il *contesto* è quello da cui si è partiti (un album, una playlist): ha un suo
/// ordine e ci si muove avanti e indietro. I brani *messi in coda a mano* («riproduci dopo», «aggiungi alla coda»)
/// passano sempre davanti al resto del contesto, e una volta suonati non tornano.
///
/// È un valore: ogni comando lo cambia e dice a chi lo ha dato che cosa fare (suonare un brano, ricominciare quello
/// in corso, chiedere altri brani). Non suona niente e non aspetta niente, quindi si prova tutto senza audio.
public struct PlaybackQueue: Sendable, Equatable, Codable {
    /// Un posto nella coda. Lo stesso brano può starci due volte: per questo ogni posto ha un numero suo.
    public struct Item: Sendable, Equatable, Codable, Identifiable {
        public let id: Int
        public var track: Track
        /// Vero se è stato messo in coda a mano, falso se viene dal contesto.
        public var isUserQueued: Bool
    }

    public enum RepeatMode: String, Sendable, Codable, CaseIterable {
        case off, all, one
    }

    /// Cosa fare dopo un «avanti» o dopo la fine di un brano.
    public enum Advance: Sendable, Equatable {
        /// Suona questo.
        case play(Item)
        /// Ripeti quello in corso dall'inizio (ripetizione di un brano solo).
        case replay(Item)
        /// Il contesto è finito e la riproduzione automatica è accesa: procurarsi altri brani e darli a
        /// `continueWithAutoplay(_:)`. Finché non arrivano, la coda resta com'è.
        case needsAutoplay
        /// Non c'è altro: fermarsi.
        case ended
    }

    /// Cosa fare dopo un «indietro».
    public enum Previous: Sendable, Equatable {
        /// Ricomincia il brano in corso.
        case restart
        /// Suona questo.
        case play(Item)
        /// Non c'è niente da suonare.
        case nothing
    }

    /// Dopo tanti secondi dall'inizio, «indietro» ricomincia il brano invece di andare a quello prima.
    public static let restartThreshold: TimeInterval = 3
    /// Quanti brani passati si ricordano.
    public static let historyLimit = 200

    /// Il brano in corso.
    public private(set) var current: Item?
    /// I brani già suonati, il più recente in fondo.
    public private(set) var history: [Item] = []
    /// I brani messi in coda a mano, nell'ordine in cui suoneranno.
    public private(set) var userQueue: [Item] = []
    public var repeatMode: RepeatMode = .off
    public private(set) var isShuffled = false
    /// Vero se, finito il contesto, si vuole andare avanti con brani scelti dall'app (`Advance.needsAutoplay`).
    public var autoplay = false

    /// Il contesto nell'ordine in cui è nato.
    private var original: [Item] = []
    /// Il contesto nell'ordine in cui suona (mescolato, se è acceso il casuale).
    private var order: [Item] = []
    /// Dove si è arrivati nel contesto: il brano in corso, o l'ultimo suonato se ora suona un brano messo a mano.
    private var position: Int?
    private var nextID = 1

    public init() {}

    public init(context tracks: [Track], startAt index: Int = 0) {
        setContext(tracks, startAt: index)
    }

    // MARK: Leggere

    /// Il contesto nell'ordine in cui suona, tutto: anche i brani già passati.
    public var context: [Item] { order }

    /// Il resto del contesto, dopo il brano in corso.
    public var contextUpcoming: [Item] {
        let next = (position ?? -1) + 1
        return next < order.count ? Array(order[next...]) : []
    }

    /// Quello che viene dopo: prima i brani messi in coda a mano, poi il resto del contesto.
    public var upNext: [Item] { userQueue + contextUpcoming }

    public var isEmpty: Bool { current == nil && upNext.isEmpty }

    // MARK: Riempire

    /// Parte da un contesto nuovo (un album, una playlist) dal brano dato. I brani messi in coda a mano restano.
    /// Col casuale acceso il contesto si mescola subito, tenendo primo il brano scelto.
    @discardableResult
    public mutating func setContext(_ tracks: [Track], startAt index: Int = 0) -> Item? {
        var generator = SystemRandomNumberGenerator()
        return setContext(tracks, startAt: index, using: &generator)
    }

    @discardableResult
    public mutating func setContext<G: RandomNumberGenerator>(_ tracks: [Track], startAt index: Int = 0, using generator: inout G) -> Item? {
        leaveCurrent()
        original = tracks.map { make($0, userQueued: false) }
        order = original
        guard !order.isEmpty else {
            position = nil
            current = nil
            return nil
        }
        position = min(max(0, index), order.count - 1)
        if isShuffled { shuffleKeepingPosition(using: &generator) }
        current = position.map { order[$0] }
        return current
    }

    /// Mette dei brani subito dopo quello in corso, davanti a tutto il resto.
    @discardableResult
    public mutating func playNext(_ tracks: [Track]) -> [Item] {
        let items = tracks.map { make($0, userQueued: true) }
        userQueue.insert(contentsOf: items, at: 0)
        return items
    }

    /// Mette dei brani in fondo a quelli già messi a mano, comunque prima del resto del contesto.
    @discardableResult
    public mutating func addToQueue(_ tracks: [Track]) -> [Item] {
        let items = tracks.map { make($0, userQueued: true) }
        userQueue.append(contentsOf: items)
        return items
    }

    /// Toglie un brano da quello che viene dopo. Falso se non c'è (il brano in corso non si toglie: si salta).
    @discardableResult
    public mutating func remove(_ id: Int) -> Bool {
        if let i = userQueue.firstIndex(where: { $0.id == id }) {
            userQueue.remove(at: i)
            return true
        }
        guard let i = order.firstIndex(where: { $0.id == id }), i > (position ?? -1) else { return false }
        order.remove(at: i)
        original.removeAll { $0.id == id }
        return true
    }

    /// Sposta un brano di quello che viene dopo al posto `index` (contato in `upNext`).
    ///
    /// I brani messi a mano restano fra loro, davanti al contesto. Un brano del contesto trascinato in mezzo a quelli
    /// diventa uno di loro; trascinato più giù cambia solo posto nel contesto.
    @discardableResult
    public mutating func move(_ id: Int, to index: Int) -> Bool {
        if let i = userQueue.firstIndex(where: { $0.id == id }) {
            let item = userQueue.remove(at: i)
            userQueue.insert(item, at: min(max(0, index), userQueue.count))
            return true
        }
        let base = (position ?? -1) + 1
        guard let i = order.firstIndex(where: { $0.id == id }), i >= base else { return false }
        var item = order.remove(at: i)
        if index < userQueue.count {
            original.removeAll { $0.id == id }
            item.isUserQueued = true
            userQueue.insert(item, at: max(0, index))
            return true
        }
        order.insert(item, at: min(max(base, base + index - userQueue.count), order.count))
        // senza casuale l'ordine in cui suona è l'ordine del contesto: lo spostamento vale anche per quello
        if !isShuffled { original = order }
        return true
    }

    /// Toglie tutti i brani messi in coda a mano.
    public mutating func clearUserQueue() {
        userQueue.removeAll()
    }

    /// Svuota tutto.
    public mutating func clear() {
        self = PlaybackQueue(keeping: self)
    }

    private init(keeping old: PlaybackQueue) {
        repeatMode = old.repeatMode
        isShuffled = old.isShuffled
        autoplay = old.autoplay
        nextID = old.nextID
    }

    // MARK: Muoversi

    /// L'utente ha chiesto il brano dopo.
    public mutating func skipNext() -> Advance {
        advance(finished: false)
    }

    /// Il brano in corso è finito da sé. Con la ripetizione di un brano solo lo si ripete; se no è come «avanti».
    public mutating func trackFinished() -> Advance {
        advance(finished: true)
    }

    /// L'utente ha chiesto il brano prima. Oltre tre secondi dall'inizio si ricomincia quello in corso.
    /// - Parameter elapsed: da quanto suona il brano in corso, in secondi.
    public mutating func skipPrevious(elapsed: TimeInterval) -> Previous {
        guard let current else {
            // dopo la fine: si torna all'ultimo brano del contesto
            guard let p = position, order.indices.contains(p) else { return .nothing }
            self.current = order[p]
            return .play(order[p])
        }
        if elapsed > Self.restartThreshold { return .restart }
        if current.isUserQueued {
            // si torna al brano del contesto da cui si era partiti; quello messo a mano torna in testa alla sua fila
            guard let p = position, order.indices.contains(p) else { return .restart }
            userQueue.insert(current, at: 0)
            self.current = order[p]
            return .play(order[p])
        }
        guard let p = position else { return .restart }
        if p > 0 {
            position = p - 1
        } else if repeatMode == .all, order.count > 1 {
            position = order.count - 1
        } else {
            return .restart
        }
        let item = order[position ?? 0]
        self.current = item
        return .play(item)
    }

    /// Va dritto a un brano di quello che viene dopo, o a un altro brano del contesto.
    @discardableResult
    public mutating func jump(to id: Int) -> Item? {
        if let i = userQueue.firstIndex(where: { $0.id == id }) {
            leaveCurrent()
            let item = userQueue.remove(at: i)
            current = item
            return item
        }
        guard let i = order.firstIndex(where: { $0.id == id }) else { return nil }
        leaveCurrent()
        position = i
        current = order[i]
        return order[i]
    }

    /// I brani arrivati dalla riproduzione automatica, dopo un `Advance.needsAutoplay`: si accodano al contesto e si
    /// passa al primo. Senza brani la coda finisce.
    public mutating func continueWithAutoplay(_ tracks: [Track]) -> Advance {
        guard !tracks.isEmpty else {
            leaveCurrent()
            current = nil
            return .ended
        }
        let items = tracks.map { make($0, userQueued: false) }
        original.append(contentsOf: items)
        order.append(contentsOf: items)
        let saved = autoplay
        autoplay = false
        defer { autoplay = saved }
        return advance(finished: false)
    }

    private mutating func advance(finished: Bool) -> Advance {
        if finished, repeatMode == .one, let current { return .replay(current) }
        if !userQueue.isEmpty {
            leaveCurrent()
            let next = userQueue.removeFirst()
            current = next
            return .play(next)
        }
        let next = (position ?? -1) + 1
        if next < order.count {
            leaveCurrent()
            position = next
            current = order[next]
            return .play(order[next])
        }
        if repeatMode == .all, !order.isEmpty {
            leaveCurrent()
            position = 0
            current = order[0]
            return .play(order[0])
        }
        if autoplay, current != nil { return .needsAutoplay }
        leaveCurrent()
        current = nil
        return .ended
    }

    // MARK: Casuale

    /// Accende o spegne il casuale. Acceso: il brano in corso resta primo e tutti gli altri del contesto si mescolano
    /// (ognuno dei loro ordini possibili ha la stessa probabilità). Spento: torna l'ordine di prima, dal brano in corso.
    public mutating func setShuffle(_ on: Bool) {
        var generator = SystemRandomNumberGenerator()
        setShuffle(on, using: &generator)
    }

    public mutating func setShuffle<G: RandomNumberGenerator>(_ on: Bool, using generator: inout G) {
        guard on != isShuffled else { return }
        isShuffled = on
        if on {
            shuffleKeepingPosition(using: &generator)
        } else {
            let pinned = position.flatMap { order.indices.contains($0) ? order[$0].id : nil }
            order = original
            position = pinned.flatMap { id in original.firstIndex { $0.id == id } }
        }
    }

    private mutating func shuffleKeepingPosition<G: RandomNumberGenerator>(using generator: inout G) {
        guard let p = position, order.indices.contains(p) else {
            Self.fisherYates(&order, using: &generator)
            return
        }
        let pinned = order.remove(at: p)
        Self.fisherYates(&order, using: &generator)
        order.insert(pinned, at: 0)
        position = 0
    }

    /// Fisher-Yates: dall'ultimo al secondo, ogni posto si scambia con uno a caso fra quelli non ancora fissati, lui
    /// compreso. Così ogni ordine esce con la stessa probabilità (scambiare con un posto qualunque non lo garantisce).
    static func fisherYates<T, G: RandomNumberGenerator>(_ items: inout [T], using generator: inout G) {
        guard items.count > 1 else { return }
        for i in stride(from: items.count - 1, to: 0, by: -1) {
            let j = Int.random(in: 0...i, using: &generator)
            if i != j { items.swapAt(i, j) }
        }
    }

    // MARK: Dentro

    private mutating func make(_ track: Track, userQueued: Bool) -> Item {
        defer { nextID += 1 }
        return Item(id: nextID, track: track, isUserQueued: userQueued)
    }

    /// Il brano in corso passa fra quelli già suonati.
    private mutating func leaveCurrent() {
        guard let current else { return }
        history.append(current)
        if history.count > Self.historyLimit { history.removeFirst(history.count - Self.historyLimit) }
    }
}

/// Cosa suonare quando il contesto finisce: lo riempie l'app (brani simili, la radio di un artista…).
/// Si usa così: a `PlaybackQueue.Advance.needsAutoplay` si chiede qui, e la risposta va a `continueWithAutoplay(_:)`.
public protocol AutoplayProvider: Sendable {
    /// I brani con cui andare avanti dopo quelli della coda; vuoto per fermarsi.
    func tracks(continuing queue: PlaybackQueue) async -> [Track]
}

extension PlaybackQueue {
    /// «Avanti» con la riproduzione automatica già risolta: se il contesto è finito chiede i brani a `provider` e
    /// prosegue. Comodo per chi tiene la coda in una variabile sua; chi la tiene dentro un attore faccia i due passi.
    public mutating func skipNext(autoplay provider: any AutoplayProvider) async -> Advance {
        let step = skipNext()
        guard step == .needsAutoplay else { return step }
        let more = await provider.tracks(continuing: self)
        return continueWithAutoplay(more)
    }
}
