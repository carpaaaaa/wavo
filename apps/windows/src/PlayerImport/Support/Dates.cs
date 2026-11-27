// Traduzione di Packages/PlayerImport/Sources/PlayerImport/Support/Dates.swift.
using System.Text;

namespace PlayerImport;

/// <summary>
/// Le date come le scrivono i servizi. Si leggono e si scrivono a mano: niente formattatori, che cambiano da una
/// piattaforma all'altra e dalla lingua del sistema.
/// </summary>
internal static class ImportDates
{
    const long MinSeconds = -62_135_596_800, MaxSeconds = 253_402_300_799;

    /// <summary>
    /// <c>2023-08-01</c>, <c>2023-08-01T10:20:30Z</c>, <c>2023-08-01 10:20:30 UTC</c>, <c>2023-08-01T10:20:30.123+02:00</c>.
    /// Un formato ambiguo (giorno e mese scambiabili) non si indovina: torna <c>null</c>.
    /// </summary>
    public static DateTimeOffset? Parse(string raw)
    {
        var bytes = Encoding.UTF8.GetBytes(raw.Trimmed());
        var i = 0;

        int? Number(int digits)
        {
            if (i + digits > bytes.Length) return null;
            var value = 0;
            for (var k = 0; k < digits; k++)
            {
                var b = bytes[i + k];
                if (b is < 48 or > 57) return null;
                value = value * 10 + (b - 48);
            }
            i += digits;
            return value;
        }
        bool Eat(byte character)
        {
            if (i >= bytes.Length || bytes[i] != character) return false;
            i++;
            return true;
        }

        if (Number(4) is not int year || !Eat(45) || Number(2) is not int month || !Eat(45) || Number(2) is not int day) return null;
        int hour = 0, minute = 0, second = 0, offset = 0;
        var fraction = 0.0;
        if (i < bytes.Length)
        {
            if (bytes[i] is not (84 or 116 or 32)) return null; // T, t o spazio
            i++;
            if (Number(2) is not int h || !Eat(58) || Number(2) is not int m) return null;
            hour = h; minute = m;
            if (Eat(58))
            {
                if (Number(2) is not int s) return null;
                second = s;
                if (Eat(46) || Eat(44))
                {
                    var scale = 0.1;
                    while (i < bytes.Length && bytes[i] is >= 48 and <= 57)
                    {
                        fraction += (bytes[i] - 48) * scale;
                        scale /= 10;
                        i++;
                    }
                }
            }
            while (i < bytes.Length && bytes[i] == 32) i++;
            if (i < bytes.Length)
            {
                if (bytes[i] is 90 or 122) // Z
                {
                    i++;
                }
                else if (bytes[i] is 43 or 45)
                {
                    var sign = bytes[i] == 43 ? 1 : -1;
                    i++;
                    if (Number(2) is not int oh) return null;
                    Eat(58);
                    var om = Number(2) ?? 0;
                    offset = sign * (oh * 3600 + om * 60);
                }
                else
                {
                    var rest = Encoding.UTF8.GetString(bytes, i, bytes.Length - i).ToUpperInvariant();
                    if (rest is not ("UTC" or "GMT")) return null;
                    i = bytes.Length;
                }
            }
            if (i != bytes.Length) return null;
        }
        if (month is < 1 or > 12 || day is < 1 or > 31 || hour >= 24 || minute >= 60 || second > 60) return null;
        var seconds = DaysFromCivil(year, month, day) * 86_400L + hour * 3600 + minute * 60 + second - offset;
        return FromUnix(seconds, fraction);
    }

    /// <summary>Secondi dal primo gennaio 1970, anche con la parte decimale; fuori dal calendario torna <c>null</c>.</summary>
    public static DateTimeOffset? FromUnix(long seconds, double fraction = 0)
    {
        if (seconds < MinSeconds || seconds > MaxSeconds) return null;
        var ticks = DateTimeOffset.UnixEpoch.UtcTicks + seconds * TimeSpan.TicksPerSecond + (long)Math.Round(fraction * TimeSpan.TicksPerSecond);
        if (ticks < DateTimeOffset.MinValue.UtcTicks || ticks > DateTimeOffset.MaxValue.UtcTicks) return null;
        return new DateTimeOffset(ticks, TimeSpan.Zero);
    }

    /// <summary>Da secondi in virgola mobile, come <c>Date(timeIntervalSince1970:)</c>.</summary>
    public static DateTimeOffset? FromUnix(double seconds)
    {
        if (!double.IsFinite(seconds)) return null;
        var whole = Math.Floor(seconds);
        if (whole < MinSeconds || whole > MaxSeconds) return null;
        return FromUnix((long)whole, seconds - whole);
    }

    /// <summary>I secondi dal primo gennaio 1970, come <c>timeIntervalSince1970</c>.</summary>
    public static double UnixSeconds(DateTimeOffset date) => (date.UtcTicks - DateTimeOffset.UnixEpoch.UtcTicks) / (double)TimeSpan.TicksPerSecond;

    /// <summary>Sempre in UTC, coi millesimi solo quando ci sono.</summary>
    public static string Format(DateTimeOffset date)
    {
        // una data fuori da ogni calendario si riporta ai bordi invece di far cadere la conversione
        var total = Math.Min(Math.Max(UnixSeconds(date), MinSeconds), MaxSeconds);
        var whole = (long)Math.Floor(total);
        var millis = (long)Numbers.Round((total - whole) * 1000);
        if (millis >= 1000) { whole += 1; millis = 0; }
        var days = (long)Math.Floor(whole / 86_400.0);
        var rest = whole - days * 86_400;
        var (y, m, d) = CivilFromDays(days);
        static string Pad(long value, int width = 2) => value.ToString(System.Globalization.CultureInfo.InvariantCulture).PadLeft(width, '0');
        var time = $"{Pad(rest / 3600)}:{Pad(rest % 3600 / 60)}:{Pad(rest % 60)}";
        return $"{Pad(y, 4)}-{Pad(m)}-{Pad(d)}T{time}" + (millis > 0 ? "." + Pad(millis, 3) : "") + "Z";
    }

    /// <summary>Una durata ISO 8601 come <c>PT3M29S</c>, in millisecondi.</summary>
    public static int? IsoDurationMs(string raw)
    {
        var text = raw.Trimmed().ToUpperInvariant();
        if (!text.StartsWith("PT", StringComparison.Ordinal)) return null;
        var seconds = 0.0;
        var digits = new StringBuilder();
        var found = false;
        foreach (var character in text[2..])
        {
            if (char.IsNumber(character) || character == '.')
            {
                digits.Append(character);
            }
            else
            {
                if (Numbers.ParseDouble(digits.ToString()) is not double value) return null;
                switch (character)
                {
                    case 'H': seconds += value * 3600; break;
                    case 'M': seconds += value * 60; break;
                    case 'S': seconds += value; break;
                    default: return null;
                }
                digits.Clear(); found = true;
            }
        }
        return found && digits.Length == 0 ? ImportText.PlausibleMs(seconds * 1000) : null;
    }

    // I giorni dal primo gennaio 1970 e ritorno, col calendario gregoriano e senza fusi.
    public static long DaysFromCivil(long year, long month, long day)
    {
        var y = month <= 2 ? year - 1 : year;
        var era = (y >= 0 ? y : y - 399) / 400;
        var yoe = y - era * 400;
        var doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1;
        var doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
        return era * 146_097 + doe - 719_468;
    }

    public static (long Year, long Month, long Day) CivilFromDays(long days)
    {
        var z = days + 719_468;
        var era = (z >= 0 ? z : z - 146_096) / 146_097;
        var doe = z - era * 146_097;
        var yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
        var doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
        var mp = (5 * doy + 2) / 153;
        var day = doy - (153 * mp + 2) / 5 + 1;
        var month = mp < 10 ? mp + 3 : mp - 9;
        return (yoe + era * 400 + (month <= 2 ? 1 : 0), month, day);
    }
}
