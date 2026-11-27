import Foundation

/// Le date come le scrivono i servizi. Si leggono e si scrivono a mano: niente formattatori, che cambiano da una
/// piattaforma all'altra e non si passano fra un compito e l'altro.
enum ImportDates {
    /// `2023-08-01`, `2023-08-01T10:20:30Z`, `2023-08-01 10:20:30 UTC`, `2023-08-01T10:20:30.123+02:00`.
    /// Un formato ambiguo (giorno e mese scambiabili) non si indovina: torna `nil`.
    static func parse(_ raw: String) -> Date? {
        let bytes = Array(raw.trimmed.utf8)
        var i = 0

        func number(_ digits: Int) -> Int? {
            guard i + digits <= bytes.count else { return nil }
            var value = 0
            for k in 0..<digits {
                let b = bytes[i + k]
                guard b >= 48, b <= 57 else { return nil }
                value = value * 10 + Int(b - 48)
            }
            i += digits
            return value
        }
        func eat(_ character: UInt8) -> Bool {
            guard i < bytes.count, bytes[i] == character else { return false }
            i += 1
            return true
        }

        guard let year = number(4), eat(45), let month = number(2), eat(45), let day = number(2) else { return nil }
        var hour = 0, minute = 0, second = 0, fraction = 0.0, offset = 0
        if i < bytes.count {
            guard bytes[i] == 84 || bytes[i] == 116 || bytes[i] == 32 else { return nil } // T, t o spazio
            i += 1
            guard let h = number(2), eat(58), let m = number(2) else { return nil }
            hour = h; minute = m
            if eat(58) {
                guard let s = number(2) else { return nil }
                second = s
                if eat(46) || eat(44) {
                    var scale = 0.1
                    while i < bytes.count, bytes[i] >= 48, bytes[i] <= 57 {
                        fraction += Double(bytes[i] - 48) * scale
                        scale /= 10
                        i += 1
                    }
                }
            }
            while i < bytes.count, bytes[i] == 32 { i += 1 }
            if i < bytes.count {
                if bytes[i] == 90 || bytes[i] == 122 { // Z
                    i += 1
                } else if bytes[i] == 43 || bytes[i] == 45 {
                    let sign = bytes[i] == 43 ? 1 : -1
                    i += 1
                    guard let h = number(2) else { return nil }
                    _ = eat(58)
                    let m = number(2) ?? 0
                    offset = sign * (h * 3600 + m * 60)
                } else {
                    let rest = String(decoding: bytes[i...], as: UTF8.self).uppercased()
                    guard rest == "UTC" || rest == "GMT" else { return nil }
                    i = bytes.count
                }
            }
            guard i == bytes.count else { return nil }
        }
        guard (1...12).contains(month), (1...31).contains(day), hour < 24, minute < 60, second <= 60 else { return nil }
        let seconds = daysFromCivil(year, month, day) * 86_400 + hour * 3600 + minute * 60 + second - offset
        return Date(timeIntervalSince1970: Double(seconds) + fraction)
    }

    /// Sempre in UTC, coi millesimi solo quando ci sono.
    static func format(_ date: Date) -> String {
        // una data fuori da ogni calendario si riporta ai bordi invece di far cadere la conversione
        let total = min(max(date.timeIntervalSince1970, -62_135_596_800), 253_402_300_799)
        var whole = Int(total.rounded(.down))
        var millis = Int(((total - Double(whole)) * 1000).rounded())
        if millis >= 1000 { whole += 1; millis = 0 }
        let days = Int((Double(whole) / 86_400).rounded(.down))
        let rest = whole - days * 86_400
        let (y, m, d) = civilFromDays(days)
        func pad(_ value: Int, _ width: Int = 2) -> String {
            let text = String(value)
            return String(repeating: "0", count: max(0, width - text.count)) + text
        }
        let time = "\(pad(rest / 3600)):\(pad(rest % 3600 / 60)):\(pad(rest % 60))"
        return "\(pad(y, 4))-\(pad(m))-\(pad(d))T\(time)" + (millis > 0 ? ".\(pad(millis, 3))" : "") + "Z"
    }

    /// Una durata ISO 8601 come `PT3M29S`, in millisecondi.
    static func isoDurationMs(_ raw: String) -> Int? {
        let text = raw.trimmed.uppercased()
        guard text.hasPrefix("PT") else { return nil }
        var seconds = 0.0, digits = "", found = false
        for character in text.dropFirst(2) {
            if character.isNumber || character == "." {
                digits.append(character)
            } else {
                guard let value = Double(digits) else { return nil }
                switch character {
                case "H": seconds += value * 3600
                case "M": seconds += value * 60
                case "S": seconds += value
                default: return nil
                }
                digits = ""; found = true
            }
        }
        return found && digits.isEmpty ? ImportText.plausibleMs(seconds * 1000) : nil
    }

    // I giorni dal primo gennaio 1970 e ritorno, col calendario gregoriano e senza fusi.
    static func daysFromCivil(_ year: Int, _ month: Int, _ day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    static func civilFromDays(_ days: Int) -> (year: Int, month: Int, day: Int) {
        let z = days + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let day = doy - (153 * mp + 2) / 5 + 1
        let month = mp < 10 ? mp + 3 : mp - 9
        return (yoe + era * 400 + (month <= 2 ? 1 : 0), month, day)
    }
}
