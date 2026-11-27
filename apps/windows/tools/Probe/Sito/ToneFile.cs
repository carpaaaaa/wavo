using System.Buffers.Binary;
using System.Text;

namespace Probe.Sito;

/// <summary>
/// Un tono fatto sul posto, in un file che MediaSource sa mangiare: FLAC dentro MP4 a frammenti (come i brani del sito,
/// che arrivano a pezzi). Il FLAC è «verbatim», cioè senza compressione: niente codificatore, solo l'involucro giusto.
/// Mono, 16 bit, blocchi da 4096 campioni; il tipo per MediaSource è <see cref="MimeType"/>.
/// </summary>
public static class ToneFile
{
    public const string MimeType = "audio/mp4; codecs=\"flac\"";
    public const int BlockSize = 4096;
    const int FramesPerFragment = 32;

    /// <summary>Il file: <paramref name="seconds"/> di seno a <paramref name="frequency"/> Hz, arrotondati a blocchi interi.</summary>
    public static byte[] FlacMp4(double seconds, double frequency, int sampleRate = 48_000, double amplitude = 0.3)
    {
        if (sampleRate is not (48_000 or 44_100)) throw new ArgumentOutOfRangeException(nameof(sampleRate), "48000 or 44100 only");
        var frames = Math.Max(1, (int)Math.Ceiling(seconds * sampleRate / BlockSize));
        long totalSamples = (long)frames * BlockSize;
        var flacFrames = new List<byte[]>(frames);
        var samples = new short[BlockSize];
        for (var f = 0; f < frames; f++)
        {
            for (var i = 0; i < BlockSize; i++)
            {
                var n = (long)f * BlockSize + i;
                samples[i] = (short)Math.Round(32767 * amplitude * Math.Sin(2 * Math.PI * frequency * n / sampleRate));
            }
            flacFrames.Add(Frame(f, samples, sampleRate));
        }
        var output = new MemoryStream();
        Write(output, Ftyp());
        Write(output, Moov(sampleRate, totalSamples));
        for (int start = 0, sequence = 1; start < frames; start += FramesPerFragment, sequence++)
        {
            var chunk = flacFrames.Skip(start).Take(FramesPerFragment).ToList();
            WriteFragment(output, sequence, (ulong)start * BlockSize, chunk);
        }
        return output.ToArray();
    }

    // FLAC

    /// <summary>Un blocco FLAC: intestazione col suo CRC-8, un sottoblocco verbatim, CRC-16 in coda.</summary>
    internal static byte[] Frame(int number, short[] samples, int sampleRate)
    {
        var b = new List<byte>(8 + samples.Length * 2 + 4)
        {
            0xFF, 0xF8, // sincronia, blocchi di misura fissa
            // misura del blocco 4096 (1100) e frequenza (1010 = 48 kHz, 1001 = 44,1 kHz)
            (byte)(0b1100_0000 | (sampleRate == 48_000 ? 0b1010 : 0b1001)),
            // mono (0000), 16 bit (100), bit riservato
            0b0000_1000,
        };
        b.AddRange(Utf8Number(number));
        b.Add(Crc8(b));
        b.Add(0b0000_0010); // sottoblocco verbatim, niente bit sprecati
        foreach (var s in samples) { b.Add((byte)(s >> 8)); b.Add((byte)s); }
        var crc = Crc16(b);
        b.Add((byte)(crc >> 8)); b.Add((byte)crc);
        return b.ToArray();
    }

    /// <summary>Il numero del blocco nella codifica «tipo UTF-8» di FLAC.</summary>
    internal static byte[] Utf8Number(int value)
    {
        if (value < 0x80) return [(byte)value];
        if (value < 0x800) return [(byte)(0xC0 | (value >> 6)), (byte)(0x80 | (value & 0x3F))];
        if (value < 0x10000) return [(byte)(0xE0 | (value >> 12)), (byte)(0x80 | ((value >> 6) & 0x3F)), (byte)(0x80 | (value & 0x3F))];
        return [(byte)(0xF0 | (value >> 18)), (byte)(0x80 | ((value >> 12) & 0x3F)), (byte)(0x80 | ((value >> 6) & 0x3F)), (byte)(0x80 | (value & 0x3F))];
    }

    internal static byte Crc8(IEnumerable<byte> data)
    {
        byte crc = 0;
        foreach (var d in data)
        {
            crc ^= d;
            for (var i = 0; i < 8; i++) crc = (byte)((crc & 0x80) != 0 ? (crc << 1) ^ 0x07 : crc << 1);
        }
        return crc;
    }

    internal static ushort Crc16(IEnumerable<byte> data)
    {
        ushort crc = 0;
        foreach (var d in data)
        {
            crc ^= (ushort)(d << 8);
            for (var i = 0; i < 8; i++) crc = (ushort)((crc & 0x8000) != 0 ? (crc << 1) ^ 0x8005 : crc << 1);
        }
        return crc;
    }

    /// <summary>Il blocco STREAMINFO: misure dei blocchi, frequenza, canali, bit, campioni totali; niente MD5.</summary>
    internal static byte[] StreamInfo(int sampleRate, long totalSamples)
    {
        var s = new byte[34];
        BinaryPrimitives.WriteUInt16BigEndian(s.AsSpan(0), BlockSize);
        BinaryPrimitives.WriteUInt16BigEndian(s.AsSpan(2), BlockSize);
        // misure minima e massima dei blocchi in byte: zero, non si dicono
        // 20 bit frequenza, 3 bit canali meno uno, 5 bit bit-per-campione meno uno, 36 bit campioni
        ulong packed = ((ulong)sampleRate << 44) | (0UL << 41) | (15UL << 36) | ((ulong)totalSamples & 0xF_FFFF_FFFF);
        BinaryPrimitives.WriteUInt64BigEndian(s.AsSpan(10), packed);
        return s;
    }

    // MP4

    static void Write(Stream s, byte[] box) => s.Write(box);

    static byte[] Box(string type, params byte[][] parts)
    {
        var size = 8 + parts.Sum(p => p.Length);
        var b = new byte[size];
        BinaryPrimitives.WriteUInt32BigEndian(b, (uint)size);
        Encoding.ASCII.GetBytes(type).CopyTo(b, 4);
        var at = 8;
        foreach (var p in parts) { p.CopyTo(b, at); at += p.Length; }
        return b;
    }

    static byte[] Full(string type, byte version, uint flags, params byte[][] parts) =>
        Box(type, [[version, (byte)(flags >> 16), (byte)(flags >> 8), (byte)flags], .. parts]);

    static byte[] U32(uint v) { var b = new byte[4]; BinaryPrimitives.WriteUInt32BigEndian(b, v); return b; }
    static byte[] U64(ulong v) { var b = new byte[8]; BinaryPrimitives.WriteUInt64BigEndian(b, v); return b; }
    static byte[] U16(ushort v) { var b = new byte[2]; BinaryPrimitives.WriteUInt16BigEndian(b, v); return b; }
    static byte[] Zero(int n) => new byte[n];
    static byte[] Ascii(string s) => Encoding.ASCII.GetBytes(s);

    static readonly byte[] Matrix = [.. U32(0x00010000), .. U32(0), .. U32(0), .. U32(0), .. U32(0x00010000), .. U32(0), .. U32(0), .. U32(0), .. U32(0x40000000)];

    static byte[] Ftyp() => Box("ftyp", Ascii("iso6"), U32(0), Ascii("iso6"), Ascii("mp41"), Ascii("isom"));

    static byte[] Moov(int sampleRate, long totalSamples)
    {
        var mvhd = Full("mvhd", 0, 0, U32(0), U32(0), U32(1000), U32(0), U32(0x00010000), U16(0x0100), Zero(10), Matrix, Zero(24), U32(2));
        var tkhd = Full("tkhd", 0, 3, U32(0), U32(0), U32(1), Zero(4), U32(0), Zero(8), U16(0), U16(0), U16(0x0100), Zero(2), Matrix, U32(0), U32(0));
        var mdhd = Full("mdhd", 0, 0, U32(0), U32(0), U32((uint)sampleRate), U32(0), U16(0x55C4), U16(0));
        var hdlr = Full("hdlr", 0, 0, U32(0), Ascii("soun"), Zero(12), Ascii("SoundHandler\0"));
        var smhd = Full("smhd", 0, 0, U16(0), U16(0));
        var dinf = Box("dinf", Full("dref", 0, 0, U32(1), Full("url ", 0, 1)));
        var dfla = Full("dfLa", 0, 0, [0x80, 0, 0, 34], StreamInfo(sampleRate, totalSamples));
        var entry = Box("fLaC", Zero(6), U16(1), Zero(8), U16(1), U16(16), U16(0), U16(0), U32((uint)sampleRate << 16), dfla);
        var stbl = Box("stbl",
            Full("stsd", 0, 0, U32(1), entry),
            Full("stts", 0, 0, U32(0)),
            Full("stsc", 0, 0, U32(0)),
            Full("stsz", 0, 0, U32(0), U32(0)),
            Full("stco", 0, 0, U32(0)));
        var minf = Box("minf", smhd, dinf, stbl);
        var mdia = Box("mdia", mdhd, hdlr, minf);
        var trak = Box("trak", tkhd, mdia);
        var trex = Full("trex", 0, 0, U32(1), U32(1), U32(BlockSize), U32(0), U32(0));
        return Box("moov", mvhd, trak, Box("mvex", trex));
    }

    static void WriteFragment(Stream output, int sequence, ulong baseTime, List<byte[]> frames)
    {
        byte[] Moof(int dataOffset)
        {
            var sizes = frames.SelectMany(f => U32((uint)f.Length)).ToArray();
            var trun = Full("trun", 0, 0x000201, U32((uint)frames.Count), U32((uint)dataOffset), sizes);
            var traf = Box("traf", Full("tfhd", 0, 0x020000, U32(1)), Full("tfdt", 1, 0, U64(baseTime)), trun);
            return Box("moof", Full("mfhd", 0, 0, U32((uint)sequence)), traf);
        }
        // il primo campione sta subito dopo l'intestazione di mdat, contando dall'inizio di moof
        var size = Moof(0).Length;
        output.Write(Moof(size + 8));
        output.Write(Box("mdat", [.. frames.SelectMany(f => f)]));
    }
}
