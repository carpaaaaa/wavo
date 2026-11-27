using System.Runtime.InteropServices;
using System.Runtime.Versioning;

namespace PlayerWindows;

/// <summary>I simboli dei tasti sotto l'anteprima: disegnati qui, pieni, senza immagini da caricare.</summary>
public enum ThumbGlyph { Previous, Play, Pause, Next }

/// <summary>
/// Disegna i simboli dei tasti in pixel (BGRA, alfa non premoltiplicato, righe dall'alto), con i bordi morbidi
/// (quattro per quattro campioni per pixel). La parte che disegna è codice puro; quella che ne fa un'icona di
/// Windows è in <see cref="ToIcon"/>.
/// </summary>
public static class ThumbIcons
{
    const int Samples = 4;

    /// <summary>I pixel di un simbolo quadrato di lato <paramref name="size"/>, nel colore dato (0xRRGGBB).</summary>
    public static uint[] Draw(ThumbGlyph glyph, int size, uint rgb)
    {
        var pixels = new uint[size * size];
        for (var y = 0; y < size; y++)
        for (var x = 0; x < size; x++)
        {
            var hits = 0;
            for (var sy = 0; sy < Samples; sy++)
            for (var sx = 0; sx < Samples; sx++)
            {
                // il punto nel quadrato da 0 a 1
                var u = (x + (sx + 0.5) / Samples) / size;
                var v = (y + (sy + 0.5) / Samples) / size;
                if (Inside(glyph, u, v)) hits++;
            }
            var alpha = (uint)Math.Round(255.0 * hits / (Samples * Samples));
            pixels[y * size + x] = alpha == 0 ? 0 : (alpha << 24) | (rgb & 0xFFFFFF);
        }
        return pixels;
    }

    /// <summary>La forma, in coordinate da 0 a 1: triangoli e barre come nei tasti dei lettori, con un po' d'aria intorno.</summary>
    internal static bool Inside(ThumbGlyph glyph, double u, double v) => glyph switch
    {
        ThumbGlyph.Play => Triangle(u, v, 0.30, 0.20, 0.30, 0.80, 0.78, 0.50),
        ThumbGlyph.Pause => Rect(u, v, 0.27, 0.20, 0.43, 0.80) || Rect(u, v, 0.57, 0.20, 0.73, 0.80),
        ThumbGlyph.Next => Triangle(u, v, 0.22, 0.22, 0.22, 0.78, 0.64, 0.50) || Rect(u, v, 0.66, 0.22, 0.78, 0.78),
        ThumbGlyph.Previous => Triangle(u, v, 0.78, 0.22, 0.78, 0.78, 0.36, 0.50) || Rect(u, v, 0.22, 0.22, 0.34, 0.78),
        _ => false,
    };

    static bool Rect(double u, double v, double x0, double y0, double x1, double y1) => u >= x0 && u <= x1 && v >= y0 && v <= y1;

    static bool Triangle(double px, double py, double ax, double ay, double bx, double by, double cx, double cy)
    {
        static double Side(double px, double py, double ax, double ay, double bx, double by) => (px - bx) * (ay - by) - (ax - bx) * (py - by);
        var d1 = Side(px, py, ax, ay, bx, by);
        var d2 = Side(px, py, bx, by, cx, cy);
        var d3 = Side(px, py, cx, cy, ax, ay);
        var negative = d1 < 0 || d2 < 0 || d3 < 0;
        var positive = d1 > 0 || d2 > 0 || d3 > 0;
        return !(negative && positive);
    }

    /// <summary>Un'icona di Windows da quei pixel. Va distrutta con <see cref="DestroyIcon"/>.</summary>
    [SupportedOSPlatform("windows")]
    public static unsafe IntPtr ToIcon(uint[] pixels, int size)
    {
        var header = new BITMAPINFOHEADER
        {
            biSize = (uint)sizeof(BITMAPINFOHEADER), biWidth = size, biHeight = -size, biPlanes = 1, biBitCount = 32, biCompression = 0,
        };
        var color = CreateDIBSection(IntPtr.Zero, &header, 0, out var bits, IntPtr.Zero, 0);
        if (color == IntPtr.Zero) return IntPtr.Zero;
        try
        {
            var values = Array.ConvertAll(pixels, p => unchecked((int)p));
            Marshal.Copy(values, 0, bits, values.Length);
            var maskBits = new byte[((size + 15) / 16) * 2 * size];
            IntPtr mask;
            fixed (byte* m = maskBits) mask = CreateBitmap(size, size, 1, 1, m);
            try
            {
                var info = new ICONINFO { fIcon = 1, hbmMask = mask, hbmColor = color };
                return CreateIconIndirect(&info);
            }
            finally { DeleteObject(mask); }
        }
        finally { DeleteObject(color); }
    }

    [SupportedOSPlatform("windows")]
    public static void DestroyIcon(IntPtr icon)
    {
        if (icon != IntPtr.Zero) NativeDestroyIcon(icon);
    }

    [StructLayout(LayoutKind.Sequential)]
    struct BITMAPINFOHEADER
    {
        public uint biSize;
        public int biWidth;
        public int biHeight;
        public ushort biPlanes;
        public ushort biBitCount;
        public uint biCompression;
        public uint biSizeImage;
        public int biXPelsPerMeter;
        public int biYPelsPerMeter;
        public uint biClrUsed;
        public uint biClrImportant;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct ICONINFO
    {
        public int fIcon;
        public int xHotspot;
        public int yHotspot;
        public IntPtr hbmMask;
        public IntPtr hbmColor;
    }

    [DllImport("gdi32.dll")]
    static extern unsafe IntPtr CreateDIBSection(IntPtr hdc, BITMAPINFOHEADER* info, uint usage, out IntPtr bits, IntPtr section, uint offset);

    [DllImport("gdi32.dll")]
    static extern unsafe IntPtr CreateBitmap(int width, int height, uint planes, uint bitsPerPixel, byte* bits);

    [DllImport("gdi32.dll")]
    static extern int DeleteObject(IntPtr handle);

    [DllImport("user32.dll")]
    static extern unsafe IntPtr CreateIconIndirect(ICONINFO* info);

    [DllImport("user32.dll", EntryPoint = "DestroyIcon")]
    static extern int NativeDestroyIcon(IntPtr icon);
}
