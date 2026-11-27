// Traduzione di Packages/PlayerCore/Tests/PlayerCoreTests/PlaybackQueueTests.swift.
using System.Text.Json;
using PlayerModels;

namespace PlayerCore.Tests;

public class PlaybackQueueTests
{
    static List<Track> Tracks(params string[] names) =>
        names.Select(n => Invented.Track(title: n, key: "prova:" + n)).ToList();

    static List<string> Names(IEnumerable<PlaybackQueue.Item> items) => items.Select(i => i.Track.Title).ToList();

    static string? Played(PlaybackQueue.Advance step) => step is PlaybackQueue.Advance.Play play ? play.Item.Track.Title : null;

    sealed class Radio(List<Track> more) : IAutoplayProvider
    {
        public Task<IReadOnlyList<Track>> TracksAsync(PlaybackQueue continuing, CancellationToken cancellationToken = default) =>
            Task.FromResult<IReadOnlyList<Track>>(more);
    }

    readonly List<Track> album = Tracks("A", "B", "C", "D", "E");

    [Fact]
    public void AContextStartsWhereAsked()
    {
        var queue = new PlaybackQueue(album, startAt: 2);
        Assert.Equal("C", queue.Current?.Track.Title);
        Assert.Equal(new[] { "D", "E" }, Names(queue.UpNext));
        Assert.Equal(new[] { "A", "B", "C", "D", "E" }, Names(queue.Context));
        Assert.True(queue.History.Count == 0 && queue.UserQueue.Count == 0);
        Assert.False(queue.Current?.IsUserQueued);
        // un indice fuori posto si ferma al bordo
        Assert.Equal("E", new PlaybackQueue(album, startAt: 99).Current?.Track.Title);
        Assert.Equal("A", new PlaybackQueue(album, startAt: -3).Current?.Track.Title);
    }

    [Fact]
    public void NextWalksTheContextAndThenEnds()
    {
        var queue = new PlaybackQueue(album);
        Assert.Equal("B", Played(queue.SkipNext()));
        Assert.Equal("C", Played(queue.TrackFinished()));
        Assert.Equal(new[] { "A", "B" }, Names(queue.History));
        Assert.Equal("D", Played(queue.SkipNext()));
        Assert.Equal("E", Played(queue.SkipNext()));
        Assert.Empty(queue.UpNext);
        // finito il contesto, senza ripetizione: ci si ferma
        Assert.Equal(PlaybackQueue.Advance.Ended, queue.SkipNext());
        Assert.Null(queue.Current);
        Assert.Equal(new[] { "A", "B", "C", "D", "E" }, Names(queue.History));
        Assert.Equal(PlaybackQueue.Advance.Ended, queue.SkipNext());
        Assert.Equal(new[] { "A", "B", "C", "D", "E" }, Names(queue.History));
        // «indietro» dopo la fine torna all'ultimo
        var back = queue.SkipPrevious(elapsed: 0);
        Assert.Equal(new PlaybackQueue.Previous.Play(queue.Context[4]), back);
        Assert.Equal("E", queue.Current?.Track.Title);
    }

    [Fact]
    public void UserQueuedTracksAlwaysComeBeforeTheRestOfTheContext()
    {
        var queue = new PlaybackQueue(album);
        queue.AddToQueue(Tracks("X"));
        queue.AddToQueue(Tracks("Y"));
        // «riproduci dopo» passa davanti anche a quelli già messi in coda, nell'ordine dato
        queue.PlayNext(Tracks("P", "Q"));
        Assert.Equal(new[] { "P", "Q", "X", "Y", "B", "C", "D", "E" }, Names(queue.UpNext));
        Assert.Equal(new[] { "P", "Q", "X", "Y" }, Names(queue.UserQueue));
        Assert.Equal(new[] { true, true, true, true }, queue.UpNext.Take(4).Select(i => i.IsUserQueued));
        Assert.Equal("P", Played(queue.SkipNext()));
        Assert.True(queue.Current?.IsUserQueued);
        Assert.Equal("Q", Played(queue.SkipNext()));
        Assert.Equal("X", Played(queue.SkipNext()));
        // uno aggiunto ora va ancora davanti al contesto
        queue.AddToQueue(Tracks("Z"));
        Assert.Equal(new[] { "Y", "Z", "B", "C", "D", "E" }, Names(queue.UpNext));
        Assert.Equal("Y", Played(queue.SkipNext()));
        Assert.Equal("Z", Played(queue.SkipNext()));
        // finiti quelli, il contesto riprende da dov'era
        Assert.Equal("B", Played(queue.SkipNext()));
        Assert.Equal(new[] { "A", "P", "Q", "X", "Y", "Z" }, Names(queue.History));
        // e una volta suonati non tornano
        Assert.Equal(new[] { "A", "B", "C", "D", "E" }, Names(queue.Context));
    }

    [Fact]
    public void PreviousRestartsAfterThreeSeconds()
    {
        var queue = new PlaybackQueue(album, startAt: 2);
        // oltre tre secondi: ricomincia il brano, e la coda non cambia
        var before = queue.Clone();
        Assert.Equal(PlaybackQueue.Previous.Restart, queue.SkipPrevious(elapsed: 3.1));
        Assert.Equal(PlaybackQueue.Previous.Restart, queue.SkipPrevious(elapsed: 240));
        Assert.Equal(before, queue);
        // entro tre secondi: il brano prima nel contesto, anche se non era stato suonato
        var step = queue.SkipPrevious(elapsed: 3);
        Assert.Equal(new PlaybackQueue.Previous.Play(queue.Context[1]), step);
        Assert.Equal("B", queue.Current?.Track.Title);
        Assert.Equal(new[] { "C", "D", "E" }, Names(queue.UpNext));
        step = queue.SkipPrevious(elapsed: 0.5);
        Assert.Equal(new PlaybackQueue.Previous.Play(queue.Context[0]), step);
        // al primo brano non c'è niente prima: ricomincia
        Assert.Equal(PlaybackQueue.Previous.Restart, queue.SkipPrevious(elapsed: 0.5));
        Assert.Equal("A", queue.Current?.Track.Title);
        // tornare indietro non è «aver suonato»
        Assert.Empty(queue.History);
    }

    [Fact]
    public void PreviousFromAQueuedTrackGoesBackToTheContext()
    {
        var queue = new PlaybackQueue(album, startAt: 1);
        queue.PlayNext(Tracks("X"));
        Assert.Equal("X", Played(queue.SkipNext()));
        // dal brano messo a mano si torna a quello del contesto, e lui torna in testa alla sua fila
        var step = queue.SkipPrevious(elapsed: 1);
        Assert.Equal(new PlaybackQueue.Previous.Play(queue.Context[1]), step);
        Assert.Equal("B", queue.Current?.Track.Title);
        Assert.Equal(new[] { "X", "C", "D", "E" }, Names(queue.UpNext));
        Assert.Equal("X", Played(queue.SkipNext()));
        Assert.Equal("C", Played(queue.SkipNext()));
    }

    [Fact]
    public void RepeatOneReplaysOnlyWhenTheTrackEndsByItself()
    {
        var queue = new PlaybackQueue(album) { RepeatMode = RepeatMode.One };
        var step = queue.TrackFinished();
        Assert.Equal(new PlaybackQueue.Advance.Replay(queue.Context[0]), step);
        step = queue.TrackFinished();
        Assert.Equal(new PlaybackQueue.Advance.Replay(queue.Context[0]), step);
        Assert.True(queue.Current?.Track.Title == "A" && queue.History.Count == 0);
        // l'utente che preme «avanti» va avanti lo stesso
        Assert.Equal("B", Played(queue.SkipNext()));
        step = queue.TrackFinished();
        Assert.Equal(new PlaybackQueue.Advance.Replay(queue.Context[1]), step);
    }

    [Fact]
    public void RepeatAllWrapsBothWays()
    {
        var queue = new PlaybackQueue(Tracks("A", "B", "C"), startAt: 2) { RepeatMode = RepeatMode.All };
        Assert.Equal("A", Played(queue.TrackFinished()));
        Assert.Equal(new[] { "B", "C" }, Names(queue.UpNext));
        // dal primo, «indietro» va all'ultimo
        var step = queue.SkipPrevious(elapsed: 1);
        Assert.Equal(new PlaybackQueue.Previous.Play(queue.Context[2]), step);
        Assert.Equal("A", Played(queue.SkipNext()));
        // un contesto di un brano solo si ripete
        var single = new PlaybackQueue(Tracks("A")) { RepeatMode = RepeatMode.All };
        Assert.Equal("A", Played(single.SkipNext()));
        Assert.Equal(PlaybackQueue.Previous.Restart, single.SkipPrevious(elapsed: 1));
        // con la ripetizione spenta lo stesso contesto finisce
        var off = new PlaybackQueue(Tracks("A"));
        Assert.Equal(PlaybackQueue.Advance.Ended, off.SkipNext());
    }

    [Fact]
    public void ShuffleKeepsTheCurrentFirstAndComesBackInOrder()
    {
        var generator = new SeededGenerator(7);
        var queue = new PlaybackQueue(Tracks("A", "B", "C", "D", "E", "F", "G", "H"), startAt: 3);
        queue.SetShuffle(true, generator);
        Assert.True(queue.IsShuffled);
        // il brano in corso resta lui, primo; gli altri ci sono tutti, una volta sola, in un altro ordine
        Assert.Equal("D", queue.Current?.Track.Title);
        Assert.Equal("D", queue.Context.FirstOrDefault()?.Track.Title);
        Assert.Equal(new[] { "A", "B", "C", "E", "F", "G", "H" }, Names(queue.UpNext).Order(StringComparer.Ordinal));
        Assert.NotEqual(new[] { "A", "B", "C", "E", "F", "G", "H" }, Names(queue.UpNext));
        // si va avanti nell'ordine mescolato
        var second = queue.UpNext[0].Track.Title;
        Assert.Equal(second, Played(queue.SkipNext()));
        var third = queue.UpNext[0].Track.Title;
        Assert.Equal(third, Played(queue.SkipNext()));
        // spento: torna l'ordine di prima, dal brano in corso
        queue.SetShuffle(false, generator);
        Assert.False(queue.IsShuffled);
        Assert.Equal(new[] { "A", "B", "C", "D", "E", "F", "G", "H" }, Names(queue.Context));
        Assert.Equal(third, queue.Current?.Track.Title);
        string[] all = ["A", "B", "C", "D", "E", "F", "G", "H"];
        var index = Array.IndexOf(all, third);
        Assert.Equal(all[(index + 1)..], Names(queue.UpNext));
        // accendere quello che è già acceso non rimescola
        queue.SetShuffle(true, generator);
        var order = Names(queue.Context);
        queue.SetShuffle(true, generator);
        Assert.Equal(order, Names(queue.Context));
    }

    [Fact]
    public void ShuffleIsAUniformPermutation()
    {
        // quattro elementi: ventiquattro ordini possibili, ognuno deve uscire una volta su ventiquattro
        var generator = new SeededGenerator(2026);
        var counts = new Dictionary<string, int>();
        const int rounds = 48_000;
        for (var r = 0; r < rounds; r++)
        {
            var items = new List<string> { "a", "b", "c", "d" };
            PlaybackQueue.FisherYates(items, generator);
            var key = string.Concat(items);
            counts[key] = counts.GetValueOrDefault(key) + 1;
        }
        Assert.Equal(24, counts.Count);
        var expected = (double)rounds / 24;
        foreach (var (order, count) in counts)
            Assert.True(Math.Abs(count - expected) < expected * 0.1, $"{order} è uscito {count} volte");
        // ogni elemento finisce in ogni posto una volta su quattro
        for (var position = 0; position < 4; position++)
        {
            foreach (var letter in new[] { 'a', 'b', 'c', 'd' })
            {
                var hits = counts.Where(c => c.Key[position] == letter).Sum(c => c.Value);
                Assert.True(Math.Abs(hits - (double)rounds / 4) < (double)rounds / 4 * 0.05);
            }
        }
    }

    [Fact]
    public void ShuffleThroughTheQueueIsUniformToo()
    {
        // col brano in corso fermo in testa, gli altri tre escono nei loro sei ordini con la stessa frequenza
        var generator = new SeededGenerator(11);
        var counts = new Dictionary<string, int>();
        var basis = new PlaybackQueue(Tracks("A", "B", "C", "D"), startAt: 1);
        for (var r = 0; r < 12_000; r++)
        {
            var queue = basis.Clone();
            queue.SetShuffle(true, generator);
            Assert.Equal("B", queue.Current?.Track.Title);
            var key = string.Concat(Names(queue.UpNext));
            counts[key] = counts.GetValueOrDefault(key) + 1;
        }
        Assert.Equal(6, counts.Count);
        Assert.All(counts.Values, v => Assert.True(Math.Abs(v - 2000.0) < 200));
    }

    [Fact]
    public void ShuffleEdgeCases()
    {
        var generator = new SeededGenerator(3);
        var empty = new PlaybackQueue();
        empty.SetShuffle(true, generator);
        Assert.True(empty.IsShuffled && empty.IsEmpty);
        var single = new PlaybackQueue(Tracks("A"));
        single.SetShuffle(true, generator);
        Assert.Equal(new[] { "A" }, Names(single.Context));
        // un contesto messo quando il casuale è già acceso si mescola subito, col brano scelto in testa
        var queue = new PlaybackQueue();
        queue.SetShuffle(true, generator);
        queue.SetContext(Tracks("A", "B", "C", "D", "E", "F"), startAt: 4, generator);
        Assert.Equal("E", queue.Current?.Track.Title);
        Assert.Equal("E", queue.Context.FirstOrDefault()?.Track.Title);
        Assert.Equal(new[] { "A", "B", "C", "D", "E", "F" }, Names(queue.Context).Order(StringComparer.Ordinal));
        // mentre suona un brano messo a mano, l'ultimo del contesto resta il punto fermo
        var mixed = new PlaybackQueue(Tracks("A", "B", "C", "D"), startAt: 1);
        mixed.PlayNext(Tracks("X"));
        _ = mixed.SkipNext();
        mixed.SetShuffle(true, generator);
        Assert.Equal("X", mixed.Current?.Track.Title);
        Assert.Equal("B", mixed.Context.FirstOrDefault()?.Track.Title);
        mixed.SetShuffle(false, generator);
        Assert.Equal(new[] { "C", "D" }, Names(mixed.UpNext));
    }

    [Fact]
    public void RemoveTakesFromWhatComesNext()
    {
        var queue = new PlaybackQueue(album, startAt: 1);
        var queued = queue.AddToQueue(Tracks("X", "Y"));
        Assert.True(queue.Remove(queued[0].Id));
        Assert.Equal(new[] { "Y", "C", "D", "E" }, Names(queue.UpNext));
        var d = queue.UpNext.First(i => i.Track.Title == "D");
        Assert.True(queue.Remove(d.Id));
        Assert.Equal(new[] { "Y", "C", "E" }, Names(queue.UpNext));
        // il brano in corso, quelli già passati e i numeri sconosciuti non si tolgono
        Assert.False(queue.Remove(queue.Current!.Id));
        Assert.False(queue.Remove(queue.Context[0].Id));
        Assert.False(queue.Remove(9999));
        Assert.Equal("B", queue.Current?.Track.Title);
        // tolto col casuale acceso, non torna quando lo si spegne
        var generator = new SeededGenerator(5);
        queue.SetShuffle(true, generator);
        var c = queue.UpNext.First(i => i.Track.Title == "C");
        Assert.True(queue.Remove(c.Id));
        queue.SetShuffle(false, generator);
        Assert.Equal(new[] { "A", "B", "E" }, Names(queue.Context));
    }

    [Fact]
    public void MoveReordersAndKeepsQueuedTracksInFront()
    {
        var queue = new PlaybackQueue(album);
        var queued = queue.AddToQueue(Tracks("X", "Y", "Z"));
        Assert.Equal(new[] { "X", "Y", "Z", "B", "C", "D", "E" }, Names(queue.UpNext));
        // dentro la fila dei brani messi a mano
        Assert.True(queue.Move(queued[2].Id, 0));
        Assert.Equal(new[] { "Z", "X", "Y", "B", "C", "D", "E" }, Names(queue.UpNext));
        // uno messo a mano trascinato in mezzo al contesto resta l'ultimo dei suoi
        Assert.True(queue.Move(queued[2].Id, 5));
        Assert.Equal(new[] { "X", "Y", "Z", "B", "C", "D", "E" }, Names(queue.UpNext));
        // dentro il contesto
        var e = queue.UpNext[6];
        Assert.True(queue.Move(e.Id, 3));
        Assert.Equal(new[] { "X", "Y", "Z", "E", "B", "C", "D" }, Names(queue.UpNext));
        Assert.Equal(new[] { "A", "E", "B", "C", "D" }, Names(queue.Context));
        // uno del contesto trascinato fra quelli messi a mano diventa uno di loro
        var c = queue.UpNext[5];
        Assert.True(queue.Move(c.Id, 1));
        Assert.Equal(new[] { "X", "C", "Y", "Z", "E", "B", "D" }, Names(queue.UpNext));
        Assert.Equal(new[] { "X", "C", "Y", "Z" }, Names(queue.UserQueue));
        Assert.True(queue.UserQueue[1].IsUserQueued);
        Assert.Equal(new[] { "A", "E", "B", "D" }, Names(queue.Context));
        // in fondo
        var b = queue.UpNext[5];
        Assert.True(queue.Move(b.Id, 99));
        Assert.Equal(new[] { "X", "C", "Y", "Z", "E", "D", "B" }, Names(queue.UpNext));
        // il brano in corso e i numeri sconosciuti non si spostano
        Assert.False(queue.Move(queue.Current!.Id, 2));
        Assert.False(queue.Move(9999, 0));
        // e si suona nell'ordine che si vede
        var order = new List<string>();
        while (Played(queue.SkipNext()) is { } title) order.Add(title);
        Assert.Equal(new[] { "X", "C", "Y", "Z", "E", "D", "B" }, order);
    }

    [Fact]
    public void AMoveWhileShuffledDoesNotTouchTheOriginalOrder()
    {
        var generator = new SeededGenerator(9);
        var queue = new PlaybackQueue(album);
        queue.SetShuffle(true, generator);
        var last = queue.UpNext[3];
        Assert.True(queue.Move(last.Id, 0));
        Assert.Equal(last.Id, queue.UpNext[0].Id);
        queue.SetShuffle(false, generator);
        Assert.Equal(new[] { "A", "B", "C", "D", "E" }, Names(queue.Context));
    }

    [Fact]
    public void JumpGoesStraightToATrack()
    {
        var queue = new PlaybackQueue(album);
        var queued = queue.AddToQueue(Tracks("X", "Y"));
        // a un brano del contesto: quelli in mezzo si saltano, quelli messi a mano restano in fila
        var d = queue.UpNext.First(i => i.Track.Title == "D");
        Assert.Equal("D", queue.JumpTo(d.Id)?.Track.Title);
        Assert.Equal(new[] { "X", "Y", "E" }, Names(queue.UpNext));
        Assert.Equal(new[] { "A" }, Names(queue.History));
        // a uno messo a mano: solo lui esce dalla fila
        Assert.Equal("Y", queue.JumpTo(queued[1].Id)?.Track.Title);
        Assert.Equal(new[] { "X", "E" }, Names(queue.UpNext));
        // anche indietro nel contesto
        Assert.Equal("A", queue.JumpTo(queue.Context[0].Id)?.Track.Title);
        Assert.Equal(new[] { "X", "B", "C", "D", "E" }, Names(queue.UpNext));
        Assert.Null(queue.JumpTo(9999));
    }

    [Fact]
    public async Task AutoplayIsAskedWhenTheContextEnds()
    {
        var queue = new PlaybackQueue(Tracks("A", "B"), startAt: 1) { Autoplay = true };
        // finito il contesto la coda non si muove: aspetta i brani
        var before = queue.Clone();
        Assert.Equal(PlaybackQueue.Advance.NeedsAutoplay, queue.TrackFinished());
        Assert.Equal(before, queue);
        // arrivano: si accodano al contesto e si passa al primo
        Assert.Equal("R1", Played(queue.ContinueWithAutoplay(Tracks("R1", "R2"))));
        Assert.Equal(new[] { "A", "B", "R1", "R2" }, Names(queue.Context));
        Assert.Equal(new[] { "R2" }, Names(queue.UpNext));
        Assert.Equal(new[] { "B" }, Names(queue.History));
        Assert.True(queue.Autoplay);
        Assert.Equal("R2", Played(queue.SkipNext()));
        // non arriva niente: la coda finisce
        Assert.Equal(PlaybackQueue.Advance.NeedsAutoplay, queue.SkipNext());
        Assert.Equal(PlaybackQueue.Advance.Ended, queue.ContinueWithAutoplay([]));
        Assert.Null(queue.Current);

        // i brani messi a mano e la ripetizione vengono prima della riproduzione automatica
        var other = new PlaybackQueue(Tracks("A")) { Autoplay = true };
        other.AddToQueue(Tracks("X"));
        Assert.Equal("X", Played(other.SkipNext()));
        other.RepeatMode = RepeatMode.All;
        Assert.Equal("A", Played(other.SkipNext()));

        // tutto in un passo, con chi sa cosa suonare dopo
        var radio = new PlaybackQueue(Tracks("A")) { Autoplay = true };
        var more = await radio.SkipNextAsync(new Radio(Tracks("R1")));
        Assert.Equal("R1", Played(more));
        var nothing = await radio.SkipNextAsync(new Radio([]));
        Assert.Equal(PlaybackQueue.Advance.Ended, nothing);
        // spenta, non si chiede niente
        var silent = new PlaybackQueue(Tracks("A"));
        var quiet = await silent.SkipNextAsync(new Radio(Tracks("R1")));
        Assert.Equal(PlaybackQueue.Advance.Ended, quiet);
    }

    [Fact]
    public void ANewContextKeepsTheQueuedTracks()
    {
        var queue = new PlaybackQueue(album, startAt: 1);
        queue.AddToQueue(Tracks("X"));
        var first = queue.SetContext(Tracks("M", "N", "O"), startAt: 1);
        Assert.Equal("N", first?.Track.Title);
        Assert.Equal("N", queue.Current?.Track.Title);
        Assert.Equal(new[] { "X", "O" }, Names(queue.UpNext));
        Assert.Equal(new[] { "B" }, Names(queue.History));
        // un contesto vuoto lascia solo quelli messi a mano
        Assert.Null(queue.SetContext([]));
        Assert.Null(queue.Current);
        Assert.Equal("X", Played(queue.SkipNext()));
        Assert.Equal(PlaybackQueue.Advance.Ended, queue.SkipNext());
    }

    [Fact]
    public void AnEmptyQueue()
    {
        var queue = new PlaybackQueue();
        Assert.True(queue.IsEmpty);
        Assert.Equal(PlaybackQueue.Advance.Ended, queue.SkipNext());
        Assert.Equal(PlaybackQueue.Advance.Ended, queue.TrackFinished());
        Assert.Equal(PlaybackQueue.Previous.Nothing, queue.SkipPrevious(elapsed: 0));
        // senza contesto, solo brani messi a mano
        queue.PlayNext(Tracks("X", "Y"));
        Assert.False(queue.IsEmpty);
        Assert.Equal("X", Played(queue.SkipNext()));
        Assert.Equal(PlaybackQueue.Previous.Restart, queue.SkipPrevious(elapsed: 1));
        Assert.Equal("Y", Played(queue.SkipNext()));
        Assert.Equal(PlaybackQueue.Advance.Ended, queue.SkipNext());
    }

    [Fact]
    public void TheSameTrackTwiceHasTwoPlaces()
    {
        var queue = new PlaybackQueue(Tracks("A", "A", "B"));
        var again = queue.AddToQueue(Tracks("A"));
        var ids = new[] { queue.Current! }.Concat(queue.UpNext).Select(i => i.Id);
        Assert.Equal(4, ids.ToHashSet().Count);
        // togliere una copia lascia le altre
        Assert.True(queue.Remove(again[0].Id));
        Assert.Equal(new[] { "A", "B" }, Names(queue.UpNext));
    }

    [Fact]
    public void ClearingAndRemembering()
    {
        var queue = new PlaybackQueue(album, startAt: 1);
        queue.AddToQueue(Tracks("X"));
        queue.RepeatMode = RepeatMode.All;
        queue.Autoplay = true;
        _ = queue.SkipNext();
        // la coda si salva e torna uguale (per riaprire l'app dov'era)
        var data = JsonSerializer.SerializeToUtf8Bytes(queue, Json.Options);
        var restored = JsonSerializer.Deserialize<PlaybackQueue>(data, Json.Options)!;
        Assert.Equal(queue, restored);
        Assert.True(restored.Current?.Track.Title == "X" && Names(restored.UpNext).SequenceEqual(["C", "D", "E"]));
        // i numeri dei posti non si ripetono dopo il ritorno
        var copy = restored.Clone();
        var added = copy.AddToQueue(Tracks("Y"));
        Assert.DoesNotContain(added[0].Id, new[] { copy.Current! }.Concat(copy.Context).Select(i => i.Id));

        queue.ClearUserQueue();
        Assert.Empty(queue.UserQueue);
        queue.Clear();
        Assert.True(queue.IsEmpty && queue.History.Count == 0 && queue.Context.Count == 0);
        // le scelte restano
        Assert.True(queue.RepeatMode == RepeatMode.All && queue.Autoplay);
    }

    [Fact]
    public void TheHistoryDoesNotGrowForever()
    {
        var queue = new PlaybackQueue(Enumerable.Range(0, 260).Select(i => Invented.Track(title: $"T{i}", key: $"prova:{i}")).ToList());
        while (Played(queue.SkipNext()) is not null) { }
        Assert.Equal(PlaybackQueue.HistoryLimit, queue.History.Count);
        // restano i più recenti
        Assert.Equal("T259", queue.History.LastOrDefault()?.Track.Title);
        Assert.Equal("T60", queue.History.FirstOrDefault()?.Track.Title);
    }
}
