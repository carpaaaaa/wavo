// Il motore dei file sull'uscita audio vera (WASAPI): un tono di tre secondi scritto su disco, suonato dal Lettore a un
// volume quasi inudibile. Dice se l'uscita si apre, se il tempo avanza e se il brano arriva alla fine.
//
//   Diag --file
using NAudio.Wave;
using PlayerCore;
using PlayerModels;
using App.Stato;

namespace Diag;

static class ProvaFile
{
    sealed class Finta(Uri url) : PlaybackSource
    {
        public override string Id => "finta";
        public override string DisplayName => "finta";
        public override Task<Playable?> ResolveAsync(Track track, CancellationToken cancellationToken = default) =>
            Task.FromResult<Playable?>(new Playable { Url = url, SourceId = "finta", DurationMs = 3000 });
    }

    public static async Task<int> Avvia()
    {
        var cartella = Path.Combine(Path.GetTempPath(), "wavo-diag-file-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(cartella);
        var percorso = Path.Combine(cartella, "tono.wav");
        using (var scrittore = new WaveFileWriter(percorso, new WaveFormat(44_100, 16, 2)))
        {
            var campioni = new float[44_100 * 2 * 3];
            for (var i = 0; i < campioni.Length / 2; i++) campioni[2 * i] = campioni[2 * i + 1] = 0.05f * MathF.Sin(2 * MathF.PI * 440 * i / 44_100f);
            scrittore.WriteSamples(campioni, 0, campioni.Length);
        }
        var lettore = new Lettore
        {
            PerFinta = false,
            SorgentiAperte = [new Finta(new Uri(percorso))],
            SorgentiDiFile = new HashSet<string> { "finta" },
            Continua = false,
            Volume = 0.03,
            RegolazioniFile = () => new PlayerAudio.AudioSettings(crossfadeSeconds: 0),
        };
        var brano = new Track { Key = "prova:tono", Title = "Tone", Artists = [new ArtistRef("Diag")], DurationMs = 3000 };
        lettore.Suona(brano);
        for (var i = 0; i < 12; i++)
        {
            await Task.Delay(500);
            Program.Say($"suonando={lettore.Suonando} caricamento={lettore.InCaricamento} avviso={lettore.AvvisoBrano} sorgente={lettore.SorgenteCorrente} pos={lettore.Posizione:0.00}/{lettore.Durata:0.00}");
        }
        try { Directory.Delete(cartella, recursive: true); } catch (Exception) { }
        return 0;
    }
}
