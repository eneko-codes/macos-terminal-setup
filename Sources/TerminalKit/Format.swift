import Foundation

package enum Format {
    /// Storage and traffic in powers of 1000, as Finder counts: "250 GB".
    package static func bytes(_ count: UInt64) -> String {
        scaled(count, base: 1000, units: ["B", "kB", "MB", "GB", "TB", "PB"])
    }

    /// Memory in powers of 1024 with the unit Apple sells it by: 8 GB, not 8.6.
    package static func memory(_ count: UInt64) -> String {
        scaled(count, base: 1024, units: ["B", "KB", "MB", "GB", "TB", "PB"])
    }

    private static func scaled(_ count: UInt64, base: Double, units: [String]) -> String {
        var value = Double(count)
        var unit = 0
        // Up a unit while the number would print as `base` or more:
        // 999.96 kB prints as "1 MB", not "1000 kB".
        while unit < units.count - 1, shown(value) >= base {
            value /= base
            unit += 1
        }
        let number = shown(value)
        let text = number == number.rounded() ? String(Int(number)) : String(format: "%.1f", number)
        return "\(text) \(units[unit])"
    }

    /// One decimal below 100, where it carries information; none above.
    private static func shown(_ value: Double) -> Double {
        let tenths = (value * 10).rounded() / 10
        return tenths >= 100 ? value.rounded() : tenths
    }

    /// The two largest units of a span: "3d 4h", "3h 12m", "45s". A unit
    /// that is zero is left out: "33m", not "33m 0s".
    package static func duration(_ interval: TimeInterval) -> String {
        guard interval.isFinite, interval >= 1 else { return "0s" }
        let seconds = Int(min(interval, 1e15))
        let parts = [(seconds / 86400, "d"), (seconds % 86400 / 3600, "h"), (seconds % 3600 / 60, "m"), (seconds % 60, "s")]
        let first = parts.firstIndex { $0.0 > 0 }!
        return parts[first...].prefix(2).filter { $0.0 > 0 }.map { "\($0.0)\($0.1)" }.joined(separator: " ")
    }

    /// "2027-01-15", in the Mac's time zone.
    package static func day(_ date: Date, in timeZone: TimeZone = .current) -> String {
        formatter("yyyy-MM-dd", timeZone).string(from: date)
    }

    /// "2027-01-15 05:00", in the Mac's time zone.
    package static func moment(_ date: Date, in timeZone: TimeZone = .current) -> String {
        formatter("yyyy-MM-dd HH:mm", timeZone).string(from: date)
    }

    private static func formatter(_ pattern: String, _ timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        // The fixed locale keeps the Gregorian calendar and Western digits
        // whatever the region setting.
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = pattern
        return formatter
    }

    package static func plural(_ count: Int, _ singular: String, _ plural: String? = nil) -> String {
        "\(count) \(count == 1 ? singular : plural ?? singular + "s")"
    }

    /// "9.5 / 32 GB": the unit once when both sides share it.
    package static func pair(_ used: UInt64, _ total: UInt64, _ format: (UInt64) -> String) -> String {
        let usedText = format(used), totalText = format(total)
        let usedParts = usedText.split(separator: " "), totalParts = totalText.split(separator: " ")
        guard usedParts.count == 2, totalParts.count == 2, usedParts[1] == totalParts[1] else {
            return "\(usedText) / \(totalText)"
        }
        return "\(usedParts[0]) / \(totalText)"
    }

    /// A whole percentage of a share, rounded half away from zero.
    package static func percent(_ part: Double, of whole: Double) -> String {
        guard whole > 0, part.isFinite else { return "0%" }
        return "\(Int((part / whole * 100).rounded()))%"
    }
}
