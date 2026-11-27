import Foundation
import Testing
@testable import PlayerCore
import PlayerModels

private func tracks(_ names: String...) -> [Track] {
    names.map { Invented.track($0, key: "prova:\($0)") }
}

private func names(_ items: [PlaybackQueue.Item]) -> [String] { items.map(\.track.title) }

private func played(_ step: PlaybackQueue.Advance) -> String? {
    if case .play(let item) = step { return item.track.title }
    return nil
}

private struct Radio: AutoplayProvider {
    var more: [Track]
    func tracks(continuing queue: PlaybackQueue) async -> [Track] { more }
}

@Suite struct PlaybackQueueTests {
    private let album = tracks("A", "B", "C", "D", "E")

    @Test func aContextStartsWhereAsked() {
        let queue = PlaybackQueue(context: album, startAt: 2)
        #expect(queue.current?.track.title == "C")
        #expect(names(queue.upNext) == ["D", "E"])
        #expect(names(queue.context) == ["A", "B", "C", "D", "E"])
        #expect(queue.history.isEmpty && queue.userQueue.isEmpty)
        #expect(queue.current?.isUserQueued == false)
        // un indice fuori posto si ferma al bordo
        #expect(PlaybackQueue(context: album, startAt: 99).current?.track.title == "E")
        #expect(PlaybackQueue(context: album, startAt: -3).current?.track.title == "A")
    }

    @Test func nextWalksTheContextAndThenEnds() {
        var queue = PlaybackQueue(context: album)
        #expect(played(queue.skipNext()) == "B")
        #expect(played(queue.trackFinished()) == "C")
        #expect(names(queue.history) == ["A", "B"])
        #expect(played(queue.skipNext()) == "D")
        #expect(played(queue.skipNext()) == "E")
        #expect(queue.upNext.isEmpty)
        // finito il contesto, senza ripetizione: ci si ferma
        #expect(queue.skipNext() == .ended)
        #expect(queue.current == nil)
        #expect(names(queue.history) == ["A", "B", "C", "D", "E"])
        #expect(queue.skipNext() == .ended)
        #expect(names(queue.history) == ["A", "B", "C", "D", "E"])
        // «indietro» dopo la fine torna all'ultimo
        #expect(queue.skipPrevious(elapsed: 0) == .play(queue.context[4]))
        #expect(queue.current?.track.title == "E")
    }

    @Test func userQueuedTracksAlwaysComeBeforeTheRestOfTheContext() {
        var queue = PlaybackQueue(context: album)
        queue.addToQueue(tracks("X"))
        queue.addToQueue(tracks("Y"))
        // «riproduci dopo» passa davanti anche a quelli già messi in coda, nell'ordine dato
        queue.playNext(tracks("P", "Q"))
        #expect(names(queue.upNext) == ["P", "Q", "X", "Y", "B", "C", "D", "E"])
        #expect(names(queue.userQueue) == ["P", "Q", "X", "Y"])
        #expect(queue.upNext.prefix(4).map(\.isUserQueued) == [true, true, true, true])
        #expect(played(queue.skipNext()) == "P")
        #expect(queue.current?.isUserQueued == true)
        #expect(played(queue.skipNext()) == "Q")
        #expect(played(queue.skipNext()) == "X")
        // uno aggiunto ora va ancora davanti al contesto
        queue.addToQueue(tracks("Z"))
        #expect(names(queue.upNext) == ["Y", "Z", "B", "C", "D", "E"])
        #expect(played(queue.skipNext()) == "Y")
        #expect(played(queue.skipNext()) == "Z")
        // finiti quelli, il contesto riprende da dov'era
        #expect(played(queue.skipNext()) == "B")
        #expect(names(queue.history) == ["A", "P", "Q", "X", "Y", "Z"])
        // e una volta suonati non tornano
        #expect(names(queue.context) == ["A", "B", "C", "D", "E"])
    }

    @Test func previousRestartsAfterThreeSeconds() {
        var queue = PlaybackQueue(context: album, startAt: 2)
        // oltre tre secondi: ricomincia il brano, e la coda non cambia
        let before = queue
        #expect(queue.skipPrevious(elapsed: 3.1) == .restart)
        #expect(queue.skipPrevious(elapsed: 240) == .restart)
        #expect(queue == before)
        // entro tre secondi: il brano prima nel contesto, anche se non era stato suonato
        #expect(queue.skipPrevious(elapsed: 3) == .play(queue.context[1]))
        #expect(queue.current?.track.title == "B")
        #expect(names(queue.upNext) == ["C", "D", "E"])
        #expect(queue.skipPrevious(elapsed: 0.5) == .play(queue.context[0]))
        // al primo brano non c'è niente prima: ricomincia
        #expect(queue.skipPrevious(elapsed: 0.5) == .restart)
        #expect(queue.current?.track.title == "A")
        // tornare indietro non è «aver suonato»
        #expect(queue.history.isEmpty)
    }

    @Test func previousFromAQueuedTrackGoesBackToTheContext() {
        var queue = PlaybackQueue(context: album, startAt: 1)
        queue.playNext(tracks("X"))
        #expect(played(queue.skipNext()) == "X")
        // dal brano messo a mano si torna a quello del contesto, e lui torna in testa alla sua fila
        #expect(queue.skipPrevious(elapsed: 1) == .play(queue.context[1]))
        #expect(queue.current?.track.title == "B")
        #expect(names(queue.upNext) == ["X", "C", "D", "E"])
        #expect(played(queue.skipNext()) == "X")
        #expect(played(queue.skipNext()) == "C")
    }

    @Test func repeatOneReplaysOnlyWhenTheTrackEndsByItself() {
        var queue = PlaybackQueue(context: album)
        queue.repeatMode = .one
        #expect(queue.trackFinished() == .replay(queue.context[0]))
        #expect(queue.trackFinished() == .replay(queue.context[0]))
        #expect(queue.current?.track.title == "A" && queue.history.isEmpty)
        // l'utente che preme «avanti» va avanti lo stesso
        #expect(played(queue.skipNext()) == "B")
        #expect(queue.trackFinished() == .replay(queue.context[1]))
    }

    @Test func repeatAllWrapsBothWays() {
        var queue = PlaybackQueue(context: tracks("A", "B", "C"), startAt: 2)
        queue.repeatMode = .all
        #expect(played(queue.trackFinished()) == "A")
        #expect(names(queue.upNext) == ["B", "C"])
        // dal primo, «indietro» va all'ultimo
        #expect(queue.skipPrevious(elapsed: 1) == .play(queue.context[2]))
        #expect(played(queue.skipNext()) == "A")
        // un contesto di un brano solo si ripete
        var single = PlaybackQueue(context: tracks("A"))
        single.repeatMode = .all
        #expect(played(single.skipNext()) == "A")
        #expect(single.skipPrevious(elapsed: 1) == .restart)
        // con la ripetizione spenta lo stesso contesto finisce
        var off = PlaybackQueue(context: tracks("A"))
        #expect(off.skipNext() == .ended)
    }

    @Test func shuffleKeepsTheCurrentFirstAndComesBackInOrder() {
        var generator = SeededGenerator(seed: 7)
        var queue = PlaybackQueue(context: tracks("A", "B", "C", "D", "E", "F", "G", "H"), startAt: 3)
        queue.setShuffle(true, using: &generator)
        #expect(queue.isShuffled)
        // il brano in corso resta lui, primo; gli altri ci sono tutti, una volta sola, in un altro ordine
        #expect(queue.current?.track.title == "D")
        #expect(queue.context.first?.track.title == "D")
        #expect(names(queue.upNext).sorted() == ["A", "B", "C", "E", "F", "G", "H"])
        #expect(names(queue.upNext) != ["A", "B", "C", "E", "F", "G", "H"])
        // si va avanti nell'ordine mescolato
        let second = queue.upNext[0].track.title
        #expect(played(queue.skipNext()) == second)
        let third = queue.upNext[0].track.title
        #expect(played(queue.skipNext()) == third)
        // spento: torna l'ordine di prima, dal brano in corso
        queue.setShuffle(false, using: &generator)
        #expect(!queue.isShuffled)
        #expect(names(queue.context) == ["A", "B", "C", "D", "E", "F", "G", "H"])
        #expect(queue.current?.track.title == third)
        let index = ["A", "B", "C", "D", "E", "F", "G", "H"].firstIndex(of: third)!
        #expect(names(queue.upNext) == Array(["A", "B", "C", "D", "E", "F", "G", "H"][(index + 1)...]))
        // accendere quello che è già acceso non rimescola
        queue.setShuffle(true, using: &generator)
        let order = names(queue.context)
        queue.setShuffle(true, using: &generator)
        #expect(names(queue.context) == order)
    }

    @Test func shuffleIsAUniformPermutation() {
        // quattro elementi: ventiquattro ordini possibili, ognuno deve uscire una volta su ventiquattro
        var generator = SeededGenerator(seed: 2026)
        var counts: [String: Int] = [:]
        let rounds = 48_000
        for _ in 0..<rounds {
            var items = ["a", "b", "c", "d"]
            PlaybackQueue.fisherYates(&items, using: &generator)
            counts[items.joined(), default: 0] += 1
        }
        #expect(counts.count == 24)
        let expected = Double(rounds) / 24
        for (order, count) in counts {
            #expect(abs(Double(count) - expected) < expected * 0.1, "\(order) è uscito \(count) volte")
        }
        // ogni elemento finisce in ogni posto una volta su quattro
        for position in 0..<4 {
            for letter in ["a", "b", "c", "d"] {
                let hits = counts.filter { Array($0.key)[position] == Character(letter) }.reduce(0) { $0 + $1.value }
                #expect(abs(Double(hits) - Double(rounds) / 4) < Double(rounds) / 4 * 0.05)
            }
        }
    }

    @Test func shuffleThroughTheQueueIsUniformToo() {
        // col brano in corso fermo in testa, gli altri tre escono nei loro sei ordini con la stessa frequenza
        var generator = SeededGenerator(seed: 11)
        var counts: [String: Int] = [:]
        let base = PlaybackQueue(context: tracks("A", "B", "C", "D"), startAt: 1)
        for _ in 0..<12_000 {
            var queue = base
            queue.setShuffle(true, using: &generator)
            #expect(queue.current?.track.title == "B")
            counts[names(queue.upNext).joined(), default: 0] += 1
        }
        #expect(counts.count == 6)
        #expect(counts.values.allSatisfy { abs(Double($0) - 2000) < 200 })
    }

    @Test func shuffleEdgeCases() {
        var generator = SeededGenerator(seed: 3)
        var empty = PlaybackQueue()
        empty.setShuffle(true, using: &generator)
        #expect(empty.isShuffled && empty.isEmpty)
        var single = PlaybackQueue(context: tracks("A"))
        single.setShuffle(true, using: &generator)
        #expect(names(single.context) == ["A"])
        // un contesto messo quando il casuale è già acceso si mescola subito, col brano scelto in testa
        var queue = PlaybackQueue()
        queue.setShuffle(true, using: &generator)
        queue.setContext(tracks("A", "B", "C", "D", "E", "F"), startAt: 4, using: &generator)
        #expect(queue.current?.track.title == "E")
        #expect(queue.context.first?.track.title == "E")
        #expect(names(queue.context).sorted() == ["A", "B", "C", "D", "E", "F"])
        // mentre suona un brano messo a mano, l'ultimo del contesto resta il punto fermo
        var mixed = PlaybackQueue(context: tracks("A", "B", "C", "D"), startAt: 1)
        mixed.playNext(tracks("X"))
        _ = mixed.skipNext()
        mixed.setShuffle(true, using: &generator)
        #expect(mixed.current?.track.title == "X")
        #expect(mixed.context.first?.track.title == "B")
        mixed.setShuffle(false, using: &generator)
        #expect(names(mixed.upNext) == ["C", "D"])
    }

    @Test func removeTakesFromWhatComesNext() {
        var queue = PlaybackQueue(context: album, startAt: 1)
        let queued = queue.addToQueue(tracks("X", "Y"))
        #expect(queue.remove(queued[0].id) == true)
        #expect(names(queue.upNext) == ["Y", "C", "D", "E"])
        let d = queue.upNext.first { $0.track.title == "D" }!
        #expect(queue.remove(d.id) == true)
        #expect(names(queue.upNext) == ["Y", "C", "E"])
        // il brano in corso, quelli già passati e i numeri sconosciuti non si tolgono
        #expect(queue.remove(queue.current!.id) == false)
        #expect(queue.remove(queue.context[0].id) == false)
        #expect(queue.remove(9999) == false)
        #expect(queue.current?.track.title == "B")
        // tolto col casuale acceso, non torna quando lo si spegne
        var generator = SeededGenerator(seed: 5)
        queue.setShuffle(true, using: &generator)
        let c = queue.upNext.first { $0.track.title == "C" }!
        #expect(queue.remove(c.id) == true)
        queue.setShuffle(false, using: &generator)
        #expect(names(queue.context) == ["A", "B", "E"])
    }

    @Test func moveReordersAndKeepsQueuedTracksInFront() {
        var queue = PlaybackQueue(context: album)
        let queued = queue.addToQueue(tracks("X", "Y", "Z"))
        #expect(names(queue.upNext) == ["X", "Y", "Z", "B", "C", "D", "E"])
        // dentro la fila dei brani messi a mano
        #expect(queue.move(queued[2].id, to: 0) == true)
        #expect(names(queue.upNext) == ["Z", "X", "Y", "B", "C", "D", "E"])
        // uno messo a mano trascinato in mezzo al contesto resta l'ultimo dei suoi
        #expect(queue.move(queued[2].id, to: 5) == true)
        #expect(names(queue.upNext) == ["X", "Y", "Z", "B", "C", "D", "E"])
        // dentro il contesto
        let e = queue.upNext[6]
        #expect(queue.move(e.id, to: 3) == true)
        #expect(names(queue.upNext) == ["X", "Y", "Z", "E", "B", "C", "D"])
        #expect(names(queue.context) == ["A", "E", "B", "C", "D"])
        // uno del contesto trascinato fra quelli messi a mano diventa uno di loro
        let c = queue.upNext[5]
        #expect(queue.move(c.id, to: 1) == true)
        #expect(names(queue.upNext) == ["X", "C", "Y", "Z", "E", "B", "D"])
        #expect(names(queue.userQueue) == ["X", "C", "Y", "Z"])
        #expect(queue.userQueue[1].isUserQueued)
        #expect(names(queue.context) == ["A", "E", "B", "D"])
        // in fondo
        let b = queue.upNext[5]
        #expect(queue.move(b.id, to: 99) == true)
        #expect(names(queue.upNext) == ["X", "C", "Y", "Z", "E", "D", "B"])
        // il brano in corso e i numeri sconosciuti non si spostano
        #expect(queue.move(queue.current!.id, to: 2) == false)
        #expect(queue.move(9999, to: 0) == false)
        // e si suona nell'ordine che si vede
        var order: [String] = []
        while let title = played(queue.skipNext()) { order.append(title) }
        #expect(order == ["X", "C", "Y", "Z", "E", "D", "B"])
    }

    @Test func aMoveWhileShuffledDoesNotTouchTheOriginalOrder() {
        var generator = SeededGenerator(seed: 9)
        var queue = PlaybackQueue(context: album)
        queue.setShuffle(true, using: &generator)
        let last = queue.upNext[3]
        #expect(queue.move(last.id, to: 0) == true)
        #expect(queue.upNext[0].id == last.id)
        queue.setShuffle(false, using: &generator)
        #expect(names(queue.context) == ["A", "B", "C", "D", "E"])
    }

    @Test func jumpGoesStraightToATrack() {
        var queue = PlaybackQueue(context: album)
        let queued = queue.addToQueue(tracks("X", "Y"))
        // a un brano del contesto: quelli in mezzo si saltano, quelli messi a mano restano in fila
        let d = queue.upNext.first { $0.track.title == "D" }!
        #expect(queue.jump(to: d.id)?.track.title == "D")
        #expect(names(queue.upNext) == ["X", "Y", "E"])
        #expect(names(queue.history) == ["A"])
        // a uno messo a mano: solo lui esce dalla fila
        #expect(queue.jump(to: queued[1].id)?.track.title == "Y")
        #expect(names(queue.upNext) == ["X", "E"])
        // anche indietro nel contesto
        #expect(queue.jump(to: queue.context[0].id)?.track.title == "A")
        #expect(names(queue.upNext) == ["X", "B", "C", "D", "E"])
        #expect(queue.jump(to: 9999) == nil)
    }

    @Test func autoplayIsAskedWhenTheContextEnds() async {
        var queue = PlaybackQueue(context: tracks("A", "B"), startAt: 1)
        queue.autoplay = true
        // finito il contesto la coda non si muove: aspetta i brani
        let before = queue
        #expect(queue.trackFinished() == .needsAutoplay)
        #expect(queue == before)
        // arrivano: si accodano al contesto e si passa al primo
        #expect(played(queue.continueWithAutoplay(tracks("R1", "R2"))) == "R1")
        #expect(names(queue.context) == ["A", "B", "R1", "R2"])
        #expect(names(queue.upNext) == ["R2"])
        #expect(names(queue.history) == ["B"])
        #expect(queue.autoplay)
        #expect(played(queue.skipNext()) == "R2")
        // non arriva niente: la coda finisce
        #expect(queue.skipNext() == .needsAutoplay)
        #expect(queue.continueWithAutoplay([]) == .ended)
        #expect(queue.current == nil)

        // i brani messi a mano e la ripetizione vengono prima della riproduzione automatica
        var other = PlaybackQueue(context: tracks("A"))
        other.autoplay = true
        other.addToQueue(tracks("X"))
        #expect(played(other.skipNext()) == "X")
        other.repeatMode = .all
        #expect(played(other.skipNext()) == "A")

        // tutto in un passo, con chi sa cosa suonare dopo
        var radio = PlaybackQueue(context: tracks("A"))
        radio.autoplay = true
        let more = await radio.skipNext(autoplay: Radio(more: tracks("R1")))
        #expect(played(more) == "R1")
        let nothing = await radio.skipNext(autoplay: Radio(more: []))
        #expect(nothing == .ended)
        // spenta, non si chiede niente
        var silent = PlaybackQueue(context: tracks("A"))
        let quiet = await silent.skipNext(autoplay: Radio(more: tracks("R1")))
        #expect(quiet == .ended)
    }

    @Test func aNewContextKeepsTheQueuedTracks() {
        var queue = PlaybackQueue(context: album, startAt: 1)
        queue.addToQueue(tracks("X"))
        let first = queue.setContext(tracks("M", "N", "O"), startAt: 1)
        #expect(first?.track.title == "N")
        #expect(queue.current?.track.title == "N")
        #expect(names(queue.upNext) == ["X", "O"])
        #expect(names(queue.history) == ["B"])
        // un contesto vuoto lascia solo quelli messi a mano
        #expect(queue.setContext([]) == nil)
        #expect(queue.current == nil)
        #expect(played(queue.skipNext()) == "X")
        #expect(queue.skipNext() == .ended)
    }

    @Test func anEmptyQueue() {
        var queue = PlaybackQueue()
        #expect(queue.isEmpty)
        #expect(queue.skipNext() == .ended)
        #expect(queue.trackFinished() == .ended)
        #expect(queue.skipPrevious(elapsed: 0) == .nothing)
        // senza contesto, solo brani messi a mano
        queue.playNext(tracks("X", "Y"))
        #expect(!queue.isEmpty)
        #expect(played(queue.skipNext()) == "X")
        #expect(queue.skipPrevious(elapsed: 1) == .restart)
        #expect(played(queue.skipNext()) == "Y")
        #expect(queue.skipNext() == .ended)
    }

    @Test func theSameTrackTwiceHasTwoPlaces() {
        var queue = PlaybackQueue(context: tracks("A", "A", "B"))
        let again = queue.addToQueue(tracks("A"))
        let ids = ([queue.current!] + queue.upNext).map(\.id)
        #expect(Set(ids).count == 4)
        // togliere una copia lascia le altre
        #expect(queue.remove(again[0].id) == true)
        #expect(names(queue.upNext) == ["A", "B"])
    }

    @Test func clearingAndRemembering() throws {
        var queue = PlaybackQueue(context: album, startAt: 1)
        queue.addToQueue(tracks("X"))
        queue.repeatMode = .all
        queue.autoplay = true
        _ = queue.skipNext()
        // la coda si salva e torna uguale (per riaprire l'app dov'era)
        let data = try JSONEncoder().encode(queue)
        let restored = try JSONDecoder().decode(PlaybackQueue.self, from: data)
        #expect(restored == queue)
        #expect(restored.current?.track.title == "X" && names(restored.upNext) == ["C", "D", "E"])
        // i numeri dei posti non si ripetono dopo il ritorno
        var copy = restored
        let added = copy.addToQueue(tracks("Y"))
        #expect(!([copy.current!] + copy.context).map(\.id).contains(added[0].id))

        queue.clearUserQueue()
        #expect(queue.userQueue.isEmpty)
        queue.clear()
        #expect(queue.isEmpty && queue.history.isEmpty && queue.context.isEmpty)
        // le scelte restano
        #expect(queue.repeatMode == .all && queue.autoplay)
    }

    @Test func theHistoryDoesNotGrowForever() {
        var queue = PlaybackQueue(context: (0..<260).map { Invented.track("T\($0)", key: "prova:\($0)") })
        while played(queue.skipNext()) != nil {}
        #expect(queue.history.count == PlaybackQueue.historyLimit)
        // restano i più recenti
        #expect(queue.history.last?.track.title == "T259")
        #expect(queue.history.first?.track.title == "T60")
    }
}
