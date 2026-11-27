// I decodificatori gestiti per i file Ogg: Vorbis con NVorbis, Opus con Concentus. Girano su ogni sistema e non
// chiedono librerie native. Le pagine Ogg dell'Opus le legge questo file (OggPagine): così il salto in un punto e la
// durata funzionano anche su un file che si sta ancora scaricando, senza leggerlo tutto all'apertura.
using System.Buffers.Binary;
using System.Runtime.InteropServices;
using System.Text;
using Concentus;
using NAudio.Wave;
using NVorbis;

namespace PlayerAudio;

/// <summary>
/// Un flusso che cresce mentre lo si legge (uno scaricamento in corso). Chi decodifica non ne chiede la fine
/// all'apertura finché non è arrivato tutto: aspetterebbe lo scaricamento intero.
/// </summary>
internal interface IFlussoCheCresce
{
    /// <summary>Vero quando è arrivato tutto, senza errori.</summary>
    bool Completo { get; }
}

/// <summary>
/// Un decodificatore gestito presentato come i lettori di NAudio: campioni in virgola mobile intrecciati, la posizione
/// in byte (campioni per canale per <c>BlockAlign</c>), la lunghezza zero quando non si sa ancora.
/// </summary>
internal abstract class FlussoDecodificato : WaveStream, ISampleProvider
{
    private readonly WaveFormat formato;
    private long frame;

    protected FlussoDecodificato(int frequenza, int canali) => formato = WaveFormat.CreateIeeeFloatWaveFormat(frequenza, canali);

    public override WaveFormat WaveFormat => formato;
    public int Canali => formato.Channels;

    /// <summary>I campioni per canale di tutto il brano; zero se non si sa.</summary>
    public abstract long Frames { get; }

    /// <summary>I commenti del file (TITLE, ARTIST, REPLAYGAIN_TRACK_GAIN…), con le chiavi in maiuscolo.</summary>
    public IReadOnlyDictionary<string, string> Commenti { get; protected set; } = new Dictionary<string, string>();

    public override long Length => Frames * formato.BlockAlign;

    /// <summary>Il campione (per canale) dove si legge adesso.</summary>
    protected long FrameAttuale => frame;

    public override long Position
    {
        get => frame * formato.BlockAlign;
        set
        {
            var voluto = Math.Max(value / formato.BlockAlign, 0);
            if (Frames > 0) voluto = Math.Min(voluto, Frames);
            Salta(voluto);
            frame = voluto;
        }
    }

    public int Read(Span<float> buffer)
    {
        var utili = buffer.Length - buffer.Length % Canali;
        if (utili <= 0) return 0;
        var n = Leggi(buffer[..utili]);
        n -= n % Canali;
        frame += n / Canali;
        return n;
    }

    public override int Read(Span<byte> buffer) =>
        Read(MemoryMarshal.Cast<byte, float>(buffer[..(buffer.Length - buffer.Length % formato.BlockAlign)])) * sizeof(float);

    public override int Read(byte[] buffer, int offset, int count) => Read(buffer.AsSpan(offset, count));

    /// <summary>Riempie <paramref name="destinazione"/> (un multiplo dei canali); rende quanti valori ha scritto, zero alla fine.</summary>
    protected abstract int Leggi(Span<float> destinazione);

    /// <summary>Va al campione <paramref name="frame"/> (per canale).</summary>
    protected abstract void Salta(long frame);

    /// <summary>Vero se dal flusso si può già chiedere la fine senza aspettare lo scaricamento.</summary>
    protected static bool LunghezzaPronta(Stream flusso) => flusso.CanSeek && flusso is not IFlussoCheCresce { Completo: false };

    /// <summary>I commenti in stile Vorbis («CHIAVE=valore»): conta il primo valore di ogni chiave.</summary>
    protected static Dictionary<string, string> Raccogli(IEnumerable<KeyValuePair<string, string>> coppie)
    {
        var fuori = new Dictionary<string, string>(StringComparer.Ordinal);
        foreach (var (chiave, valore) in coppie)
        {
            var k = chiave.Trim().ToUpperInvariant();
            if (k.Length > 0 && !fuori.ContainsKey(k)) fuori[k] = valore;
        }
        return fuori;
    }
}

/// <summary>
/// Ogg Vorbis con NVorbis. I salti non usano quelli di NVorbis 0.10.5, che arrivano un pacchetto prima del punto
/// (1024 campioni in un file di prova) e vicino all'inizio non tornano più: si decodifica fino al punto, in avanti da
/// dove si è o da capo per tornare indietro. NVorbis decodifica qualche centinaio di volte più in fretta del tempo
/// reale: un salto lungo costa qualche decimo di secondo, preciso al campione.
/// </summary>
internal sealed class VorbisDecodificato : FlussoDecodificato
{
    private VorbisReader lettore;
    private readonly Stream flusso;
    private readonly bool possiedi;
    private readonly long inizio;
    private readonly long frames;
    private float[] scarto = [];
    private bool finito;

    private VorbisDecodificato(VorbisReader lettore, Stream flusso, bool possiedi, long inizio) : base(lettore.SampleRate, lettore.Channels)
    {
        this.lettore = lettore;
        this.flusso = flusso;
        this.possiedi = possiedi;
        this.inizio = inizio;
        // La durata vuole l'ultima pagina: su un file che si scarica la si lascia stare (il motore usa quella del catalogo).
        try { frames = LunghezzaPronta(flusso) ? Math.Max(lettore.TotalSamples, 0) : 0; }
        catch (Exception) { frames = 0; }
        try
        {
            Commenti = Raccogli(lettore.Tags.All.Where(t => t.Value.Count > 0).Select(t => KeyValuePair.Create(t.Key, t.Value[0])));
        }
        catch (Exception) { }
    }

    /// <summary>Apre il flusso. Se <paramref name="possiedi"/> è vero il flusso si chiude con questo (anche se l'apertura fallisce).</summary>
    public static VorbisDecodificato Apri(Stream flusso, bool possiedi)
    {
        try
        {
            var inizio = flusso.Position;
            var lettore = new VorbisReader(flusso, closeOnDispose: false);
            if (lettore.Channels < 1 || lettore.SampleRate <= 0)
            {
                lettore.Dispose();
                throw new InvalidDataException("not a Vorbis stream");
            }
            return new VorbisDecodificato(lettore, flusso, possiedi, inizio);
        }
        catch
        {
            if (possiedi) flusso.Dispose();
            throw;
        }
    }

    public override long Frames => frames;

    protected override int Leggi(Span<float> destinazione)
    {
        if (finito) return 0;
        var totale = 0;
        while (totale < destinazione.Length)
        {
            var n = lettore.ReadSamples(destinazione[totale..]);
            if (n <= 0)
            {
                finito = true;
                break;
            }
            totale += n;
        }
        return totale;
    }

    protected override void Salta(long frame)
    {
        var qui = FrameAttuale;
        if (frame < qui)
        {
            // Indietro: si riparte da capo con un lettore nuovo.
            lettore.Dispose();
            flusso.Position = inizio;
            lettore = new VorbisReader(flusso, closeOnDispose: false);
            finito = false;
            qui = 0;
        }
        // Avanti: si decodifica e si butta fino al punto (oltre la fine il brano resta finito).
        var canali = Canali;
        if (scarto.Length == 0) scarto = new float[4096 * canali];
        while (qui < frame && !finito)
        {
            var quanti = (int)Math.Min(frame - qui, 4096) * canali;
            var n = Leggi(scarto.AsSpan(0, quanti));
            qui += n / canali;
        }
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing)
        {
            lettore.Dispose();
            if (possiedi) flusso.Dispose();
        }
        base.Dispose(disposing);
    }
}

/// <summary>
/// Opus dentro Ogg (RFC 7845) con il decodificatore gestito di Concentus. Il primo campione è quello dopo il
/// pre-skip; la pagina finale taglia quello che avanza; un salto riparte 80 ms prima del punto voluto.
/// </summary>
internal sealed class OpusDecodificato : FlussoDecodificato
{
    private const int Frequenza = 48_000;
    /// <summary>Il pacchetto più lungo: 120 ms.</summary>
    private const int MassimoPacchetto = 5760;
    /// <summary>Quanto decodificare prima del punto voluto dopo un salto, perché il decodificatore si assesti.</summary>
    private const int Rincorsa = 3840;

    static OpusDecodificato()
    {
        // Solo codice gestito: una libopus trovata sul sistema darebbe risultati diversi da una macchina all'altra.
        OpusCodecFactory.AttemptToUseNativeLibrary = false;
    }

    private readonly Stream flusso;
    private readonly bool possiedi;
    private readonly IOpusDecoder decodificatore;
    private readonly OggPagine pagine;
    private readonly float guadagno;
    private readonly long inizioAudio;
    /// <summary>Il granulo del primo campione del flusso (di solito zero).</summary>
    private readonly long primoGranulo;
    /// <summary>Il granulo che diventa il campione zero: il primo più il pre-skip.</summary>
    private readonly long granuloZero;
    private readonly long frames;
    private readonly float[] decodificati;
    private readonly float[] pronti;
    private int prontiInizio;
    private int prontiFine;
    private long granulo;
    private long scartaFinoA;
    private bool finito;

    private OpusDecodificato(Stream flusso, bool possiedi, OggPagine pagine, int canali, int preskip, short guadagnoQ8,
                             long inizioAudio, long primoGranulo, IReadOnlyDictionary<string, string> commenti) : base(Frequenza, canali)
    {
        this.flusso = flusso;
        this.possiedi = possiedi;
        this.pagine = pagine;
        this.inizioAudio = inizioAudio;
        this.primoGranulo = primoGranulo;
        granuloZero = primoGranulo + preskip;
        guadagno = guadagnoQ8 == 0 ? 1 : (float)Math.Pow(10, guadagnoQ8 / 256.0 / 20);
        decodificatore = OpusCodecFactory.CreateDecoder(Frequenza, canali, null);
        decodificati = new float[MassimoPacchetto * canali];
        pronti = new float[MassimoPacchetto * canali];
        Commenti = commenti;
        granulo = primoGranulo;
        scartaFinoA = granuloZero;
        long ultimo = -1;
        try { if (LunghezzaPronta(flusso)) ultimo = pagine.UltimoGranulo(); }
        catch (Exception) { ultimo = -1; }
        frames = ultimo > granuloZero ? ultimo - granuloZero : 0;
        pagine.VaiA(inizioAudio);
    }

    /// <summary>Apre il flusso. Se <paramref name="possiedi"/> è vero il flusso si chiude con questo (anche se l'apertura fallisce).</summary>
    public static OpusDecodificato Apri(Stream flusso, bool possiedi)
    {
        try
        {
            var pagine = new OggPagine(flusso);
            var testa = pagine.ProssimoPacchetto() ?? throw new InvalidDataException("empty Ogg stream");
            var t = testa.Dati;
            if (t.Length < 19 || !t.AsSpan(0, 8).SequenceEqual("OpusHead"u8)) throw new InvalidDataException("not an Opus stream");
            if ((t[8] & 0xF0) != 0) throw new InvalidDataException($"Opus version {t[8]} is not supported");
            int canali = t[9];
            var preskip = BinaryPrimitives.ReadUInt16LittleEndian(t.AsSpan(10));
            var guadagno = BinaryPrimitives.ReadInt16LittleEndian(t.AsSpan(16));
            var famiglia = t[18];
            // Uno o due canali: famiglia 0, o famiglia 1 con un flusso solo (la stessa cosa scritta per esteso).
            var semplice = famiglia == 0 || (famiglia == 1 && t.Length >= 21 && t[19] == 1 && t[20] == canali - 1);
            if (canali is < 1 or > 2 || !semplice) throw new NotSupportedException("Opus with more than two channels is not supported");

            var commenti = pagine.ProssimoPacchetto() is { } etichette ? Etichette(etichette.Dati) : new Dictionary<string, string>();
            // L'audio comincia sempre su una pagina nuova, dopo le intestazioni.
            var inizioAudio = pagine.Posizione;
            var primoGranulo = pagine.PrimoGranulo(inizioAudio);
            return new OpusDecodificato(flusso, possiedi, pagine, canali, preskip, guadagno, inizioAudio, primoGranulo, commenti);
        }
        catch
        {
            if (possiedi) flusso.Dispose();
            throw;
        }
    }

    public override long Frames => frames;

    protected override int Leggi(Span<float> destinazione)
    {
        var totale = 0;
        while (totale < destinazione.Length)
        {
            if (prontiInizio < prontiFine)
            {
                var n = Math.Min(prontiFine - prontiInizio, destinazione.Length - totale);
                pronti.AsSpan(prontiInizio, n).CopyTo(destinazione[totale..]);
                prontiInizio += n;
                totale += n;
                continue;
            }
            if (finito || !Decodifica()) break;
        }
        return totale;
    }

    /// <summary>Decodifica il pacchetto dopo e tiene la parte da suonare. Falso alla fine del flusso.</summary>
    private bool Decodifica()
    {
        if (pagine.ProssimoPacchetto() is not { } pacchetto)
        {
            finito = true;
            return false;
        }
        prontiInizio = prontiFine = 0;
        if (pacchetto.Dati.Length == 0) return true;
        int n;
        try { n = decodificatore.Decode(pacchetto.Dati, decodificati, MassimoPacchetto, false); }
        catch (Exception)
        {
            // Un pacchetto rotto: si salta, contando i campioni che avrebbe dato, così i tempi restano giusti.
            granulo += OggPagine.CampioniOpus(pacchetto.Dati);
            return true;
        }
        var inizio = granulo;
        granulo += n;
        var da = Math.Max(inizio, scartaFinoA);
        var a = pacchetto.PaginaFinale && pacchetto.GranuloPagina >= 0 ? Math.Min(granulo, pacchetto.GranuloPagina) : granulo;
        if (a <= da) return true;
        var canali = Canali;
        var primo = (int)(da - inizio) * canali;
        var quanti = (int)(a - da) * canali;
        var sorgente = decodificati.AsSpan(primo, quanti);
        if (guadagno != 1) for (var i = 0; i < sorgente.Length; i++) pronti[i] = sorgente[i] * guadagno;
        else sorgente.CopyTo(pronti);
        prontiFine = quanti;
        return true;
    }

    protected override void Salta(long frame)
    {
        var voluto = granuloZero + frame;
        prontiInizio = prontiFine = 0;
        finito = false;
        decodificatore.ResetState();
        scartaFinoA = voluto;
        // Una pagina che finisce almeno 80 ms prima del punto: da lì il decodificatore ha il tempo di assestarsi.
        var pagina = pagine.PaginaPrima(voluto - Rincorsa, inizioAudio);
        if (pagina is { } p)
        {
            pagine.RiprendiDopo(p);
            granulo = p.Granulo;
        }
        else
        {
            pagine.VaiA(inizioAudio);
            granulo = primoGranulo;
        }
    }

    /// <summary>I commenti del pacchetto «OpusTags»: produttore, poi coppie «CHIAVE=valore».</summary>
    private static Dictionary<string, string> Etichette(byte[] dati)
    {
        var coppie = new List<KeyValuePair<string, string>>();
        try
        {
            if (dati.Length < 16 || !dati.AsSpan(0, 8).SequenceEqual("OpusTags"u8)) return [];
            var p = 8;
            var produttore = (int)BinaryPrimitives.ReadUInt32LittleEndian(dati.AsSpan(p));
            p += 4 + produttore;
            var quanti = (int)BinaryPrimitives.ReadUInt32LittleEndian(dati.AsSpan(p));
            p += 4;
            for (var i = 0; i < quanti && p + 4 <= dati.Length; i++)
            {
                var lunghezza = (int)BinaryPrimitives.ReadUInt32LittleEndian(dati.AsSpan(p));
                p += 4;
                if (lunghezza < 0 || p + lunghezza > dati.Length) break;
                var testo = Encoding.UTF8.GetString(dati, p, lunghezza);
                p += lunghezza;
                var uguale = testo.IndexOf('=');
                if (uguale > 0) coppie.Add(KeyValuePair.Create(testo[..uguale], testo[(uguale + 1)..]));
            }
        }
        catch (Exception) { }
        return Raccogli(coppie);
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing && possiedi) flusso.Dispose();
        base.Dispose(disposing);
    }
}

/// <summary>
/// Le pagine di un file Ogg e i pacchetti che portano, per un flusso logico solo (il primo). Tiene l'elenco delle
/// pagine già viste (dove cominciano, dove finiscono, il granulo) per i salti.
/// </summary>
internal sealed class OggPagine(Stream flusso)
{
    /// <param name="GranuloPagina">Il granulo della pagina su cui il pacchetto finisce (-1 se non c'è).</param>
    /// <param name="PaginaFinale">Vero se quella pagina chiude il flusso: il suo granulo taglia quello che avanza.</param>
    public readonly record struct Pacchetto(byte[] Dati, long GranuloPagina, bool PaginaFinale);

    public readonly record struct Voce(long Inizio, long Fine, long Granulo);

    private readonly record struct Pagina(long Inizio, long Fine, byte Tipo, long Granulo, int Seriale, byte[] Segmenti, byte[] Corpo)
    {
        public bool Continua => (Tipo & 0x01) != 0;
        public bool Ultima => (Tipo & 0x04) != 0;
    }

    private readonly Queue<Pacchetto> pronti = new();
    private readonly List<byte> parziale = [];
    private readonly List<Voce> indice = [];
    private int? seriale;
    private bool chiuso;

    public long Posizione => flusso.Position;

    /// <summary>Il pacchetto dopo; null alla fine del flusso logico.</summary>
    public Pacchetto? ProssimoPacchetto()
    {
        while (pronti.Count == 0)
        {
            if (chiuso || LeggiPagina() is not { } pagina) return null;
            Componi(pagina, tieni: true);
        }
        return pronti.Dequeue();
    }

    /// <summary>Riparte dall'inizio di una pagina, senza niente in mano.</summary>
    public void VaiA(long inizio)
    {
        flusso.Position = inizio;
        pronti.Clear();
        parziale.Clear();
        chiuso = false;
    }

    /// <summary>
    /// Riparte subito dopo una pagina già vista: i pacchetti che finiscono su di lei sono già suonati; quello che comincia
    /// lì e finisce sulla pagina dopo si tiene.
    /// </summary>
    public void RiprendiDopo(Voce voce)
    {
        VaiA(voce.Inizio);
        if (LeggiPagina() is { } pagina) Componi(pagina, tieni: false);
    }

    /// <summary>L'ultima pagina conosciuta che finisce al più a <paramref name="granulo"/>, leggendo avanti se serve.</summary>
    public Voce? PaginaPrima(long granulo, long inizioAudio)
    {
        // Si scorre in avanti finché l'elenco arriva oltre il punto (o il file finisce).
        if (indice.Count == 0 || indice[^1].Granulo < granulo)
        {
            var tornaA = flusso.Position;
            flusso.Position = indice.Count > 0 ? indice[^1].Fine : inizioAudio;
            while (LeggiPagina() is { } pagina)
            {
                if (pagina.Granulo >= granulo || pagina.Ultima) break;
            }
            flusso.Position = tornaA;
        }
        Voce? scelta = null;
        foreach (var voce in indice)
        {
            if (voce.Inizio < inizioAudio || voce.Granulo < 0) continue;
            if (voce.Granulo > granulo) break;
            scelta = voce;
        }
        return scelta;
    }

    /// <summary>
    /// Il granulo del primo campione: quello della prima pagina audio meno i campioni dei pacchetti che finiscono lì
    /// (un flusso tagliato può non cominciare da zero). La posizione resta dov'era.
    /// </summary>
    public long PrimoGranulo(long inizioAudio)
    {
        var tornaA = flusso.Position;
        try
        {
            flusso.Position = inizioAudio;
            if (LeggiPagina() is not { } pagina || pagina.Granulo < 0 || pagina.Ultima) return 0;
            long campioni = 0;
            var inizio = 0;
            var posto = 0;
            var primo = true;
            for (var i = 0; i < pagina.Segmenti.Length; i++)
            {
                posto += pagina.Segmenti[i];
                if (pagina.Segmenti[i] == 255) continue;
                // Un pezzo di pacchetto cominciato sulla pagina prima non conta: i suoi campioni sono di prima.
                if (!(primo && pagina.Continua)) campioni += CampioniOpus(pagina.Corpo.AsSpan(inizio, posto - inizio));
                primo = false;
                inizio = posto;
            }
            return Math.Max(pagina.Granulo - campioni, 0);
        }
        finally
        {
            flusso.Position = tornaA;
        }
    }

    /// <summary>Il granulo dell'ultima pagina del flusso, letto dalla coda del file; -1 se non si trova.</summary>
    public long UltimoGranulo()
    {
        var lunghezza = flusso.Length;
        var tornaA = flusso.Position;
        try
        {
            // Si guarda la coda, allargando la finestra finché si trova una pagina del flusso (al più 1 MB).
            for (long finestra = 64 * 1024; ; finestra *= 4)
            {
                var da = Math.Max(lunghezza - finestra, 0);
                var dati = new byte[lunghezza - da];
                flusso.Position = da;
                var letti = flusso.ReadAtLeast(dati, dati.Length, throwOnEndOfStream: false);
                for (var i = letti - 27; i >= 0; i--)
                {
                    if (dati[i] != (byte)'O' || !dati.AsSpan(i, 4).SequenceEqual("OggS"u8) || dati[i + 4] != 0) continue;
                    var s = BinaryPrimitives.ReadInt32LittleEndian(dati.AsSpan(i + 14));
                    if (seriale is { } mio && s != mio) continue;
                    var g = BinaryPrimitives.ReadInt64LittleEndian(dati.AsSpan(i + 6));
                    if (g >= 0) return g;
                }
                if (da == 0 || finestra >= 1024 * 1024) return -1;
            }
        }
        finally
        {
            flusso.Position = tornaA;
        }
    }

    /// <summary>
    /// I campioni a 48 kHz di un pacchetto Opus, dal suo primo byte (RFC 6716, 3.1): la durata di una trama secondo la
    /// configurazione, per il numero di trame.
    /// </summary>
    public static int CampioniOpus(ReadOnlySpan<byte> pacchetto)
    {
        if (pacchetto.IsEmpty) return 0;
        var toc = pacchetto[0];
        var configurazione = toc >> 3;
        int trama = configurazione switch
        {
            < 12 => new[] { 480, 960, 1920, 2880 }[configurazione % 4],
            < 16 => configurazione % 2 == 0 ? 480 : 960,
            _ => new[] { 120, 240, 480, 960 }[configurazione % 4],
        };
        var trame = (toc & 3) switch
        {
            0 => 1,
            1 or 2 => 2,
            _ => pacchetto.Length > 1 ? pacchetto[1] & 0x3F : 0,
        };
        return trama * trame;
    }

    /// <summary>Mette in fila i pacchetti che finiscono sulla pagina; con <paramref name="tieni"/> falso li butta.</summary>
    private void Componi(Pagina pagina, bool tieni)
    {
        // Una pagina che non continua niente: un pezzo rimasto in mano è di un pacchetto perso, via.
        if (!pagina.Continua) parziale.Clear();
        // Una pagina che continua un pacchetto di cui non si ha l'inizio (dopo un salto): quel pezzo non serve.
        var scarta = pagina.Continua && parziale.Count == 0;
        var posto = 0;
        foreach (var lunghezza in pagina.Segmenti)
        {
            if (!scarta) parziale.AddRange(pagina.Corpo.AsSpan(posto, lunghezza));
            posto += lunghezza;
            if (lunghezza == 255) continue;
            if (!scarta && tieni) pronti.Enqueue(new Pacchetto([.. parziale], pagina.Granulo, pagina.Ultima));
            parziale.Clear();
            scarta = false;
        }
        if (pagina.Ultima) chiuso = true;
    }

    /// <summary>Legge la pagina che comincia qui (o la prima dopo, se qui non c'è l'inizio di una pagina). Null alla fine.</summary>
    private Pagina? LeggiPagina()
    {
        Span<byte> testa = stackalloc byte[27];
        while (true)
        {
            var inizio = flusso.Position;
            if (flusso.ReadAtLeast(testa, 27, throwOnEndOfStream: false) < 27) return null;
            if (!testa[..4].SequenceEqual("OggS"u8) || testa[4] != 0)
            {
                // Un pezzo rovinato: si cerca la pagina dopo, un byte alla volta, al più per 1 MB.
                if (!Riallinea(inizio + 1)) return null;
                continue;
            }
            var tipo = testa[5];
            var granulo = BinaryPrimitives.ReadInt64LittleEndian(testa[6..]);
            var s = BinaryPrimitives.ReadInt32LittleEndian(testa[14..]);
            var segmenti = new byte[testa[26]];
            if (flusso.ReadAtLeast(segmenti, segmenti.Length, throwOnEndOfStream: false) < segmenti.Length) return null;
            var corpo = new byte[segmenti.Sum(b => (int)b)];
            if (flusso.ReadAtLeast(corpo, corpo.Length, throwOnEndOfStream: false) < corpo.Length) return null;
            seriale ??= s;
            if (s != seriale) continue;
            var pagina = new Pagina(inizio, flusso.Position, tipo, granulo, s, segmenti, corpo);
            if (indice.Count == 0 || inizio > indice[^1].Inizio) indice.Add(new Voce(inizio, pagina.Fine, granulo));
            return pagina;
        }
    }

    private bool Riallinea(long da)
    {
        flusso.Position = da;
        var finestra = new byte[4096];
        long letti = 0;
        while (letti < 1024 * 1024)
        {
            var posizione = flusso.Position;
            var n = flusso.ReadAtLeast(finestra, finestra.Length, throwOnEndOfStream: false);
            if (n < 4) return false;
            var trovato = finestra.AsSpan(0, n).IndexOf("OggS"u8);
            if (trovato >= 0)
            {
                flusso.Position = posizione + trovato;
                return true;
            }
            flusso.Position = posizione + n - 3;
            letti += n;
        }
        return false;
    }
}
