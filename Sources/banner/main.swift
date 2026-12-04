import Foundation
import TerminalKit

// The summary a terminal shows when it opens. The shell runs this; it is not
// a command to type.
print(Banner.render(await Banner.facts(), on: Terminal.current))

/// The Mac at a glance: what it is and what it is doing. Nothing is sampled
/// and no other program is started, so it costs milliseconds; `status`
/// has the detail.
enum Banner {
    /// The Apple mark in braille dots, drawn from the system font's own
    /// glyph (U+F8FF) at three heights. Each line takes one of the five shades
    /// of `Palette.mark`, so the mark is the theme's hue from the main accent
    /// at the leaf to the secondary at the base.
    struct Mark {
        var lines: [String]
        var bands: [Int]
        var width: Int { lines.map(\.count).max() ?? 0 }
    }

    static let largeMark = Mark(
        lines: [
            "           ⣠⣶⣿⡇",
            "         ⢀⣾⣿⣿⡿⠁",
            "     ⢀⡀  ⠸⠿⠿⠋⢀⣀⡀",
            " ⢀⣴⣾⣿⣿⣿⣿⣷⣶⣶⣾⣿⣿⣿⣿⣿⣶⣄",
            "⢠⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⡿⠋",
            "⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⡿",
            "⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⡇",
            "⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣷⡀",
            "⢹⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣦⡄",
            " ⢿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⠃",
            "  ⠻⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⡿⠃",
            "   ⠙⢿⣿⣿⣿⠿⠿⠿⠿⣿⣿⣿⡿⠟",
        ], bands: [0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 4])

    static let mediumMark = Mark(
        lines: [
            "      ⢀⣴⣾⠃",
            "  ⢀⣀⣀⡀⠺⢛⣁⣀⣀",
            "⢠⣾⣿⣿⣿⣿⣿⣿⣿⣿⣿⠗",
            "⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⡏",
            "⢿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣷⡀",
            "⠘⢿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⠃",
            " ⠈⠻⣿⣿⠿⠿⠿⣿⣿⠟⠁",
        ], bands: [0, 1, 1, 2, 3, 4, 4])

    static let smallMark = Mark(
        lines: [
            "    ⢠⣶⠏",
            "⢀⣴⣶⣶⣬⣶⣶⣶⡄",
            "⣿⣿⣿⣿⣿⣿⣿⡏",
            "⢻⣿⣿⣿⣿⣿⣿⣿⣤",
            " ⠻⣿⣿⠿⢿⣿⡿⠃",
        ], bands: [0, 1, 2, 3, 4])

    struct Layout {
        var mark: Mark
        /// The mark to the left of the text, or above it.
        var isBeside: Bool
    }

    /// The mark by window width alone. The longest line of facts is about 85
    /// characters, so the large mark goes beside them from 110 columns (the
    /// Phosphor profile has 120), the medium one from 90, and a narrower
    /// window (Terminal's default is 80) gets the small mark above the text,
    /// which then has the whole width. Output that is not a terminal has no
    /// width and gets the large layout.
    static func layout(forColumns columns: Int) -> Layout {
        switch columns {
        case 0, 110...: Layout(mark: largeMark, isBeside: true)
        case 90..<110: Layout(mark: mediumMark, isBeside: true)
        default: Layout(mark: smallMark, isBeside: false)
        }
    }

    struct Facts {
        var title: String
        var lines: [(label: String, value: String)]
    }

    static func render(_ facts: Facts, on terminal: Terminal) -> String {
        let palette = terminal.palette
        let layout = layout(forColumns: terminal.columns)
        let mark = layout.mark
        // The text starts after " " + mark + "   " beside the mark, after " " below it.
        let room = terminal.columns > 0 ? terminal.columns - (layout.isBeside ? mark.width + 4 : 1) : 0
        let labelWidth = (facts.lines.map(\.label.count).max() ?? 0) + 2

        let text = ["\(palette.brand)\(facts.title.clipped(to: room))\(palette.reset)"]
            + facts.lines.map { line in
                let label = line.label.padding(toLength: labelWidth, withPad: " ", startingAt: 0)
                let value = line.value.clipped(to: room > 0 ? max(1, room - labelWidth) : 0)
                return "\(palette.secondary)\(label)\(palette.reset)\(palette.value)\(value)\(palette.reset)"
            }
        func art(_ line: Int) -> String {
            palette.mark[mark.bands[line]] + mark.lines[line].padding(toLength: mark.width, withPad: " ", startingAt: 0) + palette.reset
        }
        guard layout.isBeside else {
            return (mark.lines.indices.map { " " + art($0) } + text.map { " " + $0 }).joined(separator: "\n")
        }
        // The mark sits level with the middle of the text beside it.
        let top = max(0, (text.count - mark.lines.count) / 2)
        let blank = String(repeating: " ", count: mark.width)
        return (0..<max(mark.lines.count + top, text.count)).map { index in
            let art = mark.lines.indices.contains(index - top) ? art(index - top) : blank
            return " \(art)   \(index < text.count ? text[index] : "")"
        }.joined(separator: "\n")
    }

    /// Each line is left out when the Mac has nothing to show for it: no
    /// battery, no VPN connected.
    static func facts() async -> Facts {
        // The three answers that take a round trip to another process run
        // side by side: the disk space Finder shows (CacheDelete), the
        // displays (the window server) and the network ports (configd).
        async let disk = Hardware.startupVolume
        async let displays = Hardware.displays
        async let primary = Network.primary
        var lines: [(String, String)] = []

        lines.append(("OS", "macOS \(Machine.systemVersion) (\(Machine.systemBuild)) · Darwin \(Machine.kernelRelease)"))
        if let boot = Machine.bootTime {
            lines.append(("Uptime", "\(Format.duration(Date().timeIntervalSince(boot))) · since \(Format.moment(boot))"))
        }

        // Core types, the model identifier and the load are in `status hardware`.
        lines.append(("CPU", "\(Machine.processorName) · \(Format.plural(Machine.coreCount, "core"))"))

        if let memory = Machine.memory {
            var text = Format.pair(memory.used, memory.total, Format.memory)
            if memory.swapUsed > 0 { text += " · swap \(Format.memory(memory.swapUsed))" }
            lines.append(("Memory", text))
        }
        if let disk = await disk {
            lines.append(("Disk", "\(Format.pair(disk.used, disk.total, Format.bytes)) · \(Format.bytes(disk.available)) available"))
        }
        let screens = await displays.map(Hardware.describe)
        if !screens.isEmpty { lines.append((screens.count == 1 ? "Display" : "Displays", screens.joined(separator: ", "))) }
        if let battery = Hardware.battery { lines.append(("Battery", describe(battery))) }

        // One fact a line: the connection, each address family, each router,
        // then DNS. The MAC addresses are in `status network`.
        if let primary = await primary {
            var connection = [primary.displayName.map { "\($0) (\(primary.interface))" } ?? primary.interface]
            if let wifi = Network.wifi, wifi.interface == primary.interface, wifi.isAssociated {
                connection += [wifi.standard, wifi.band, "\(wifi.signal) dBm", "\(Int(wifi.transmitRate)) Mbit/s"].compactMap { $0 }
            }
            lines.append(("Network", connection.joined(separator: " · ")))
            if !primary.ipv4.isEmpty { lines.append(("IPv4", primary.ipv4.map(\.withPrefix).joined(separator: ", "))) }
            if !primary.ipv6.isEmpty { lines.append(("IPv6", primary.ipv6.map(\.withPrefix).joined(separator: ", "))) }
            if let router = primary.ipv4Router { lines.append(("Router", router)) }
            if let router = primary.ipv6Router { lines.append(("IPv6 router", router)) }
        } else {
            lines.append(("Network", "no default route"))
        }
        let servers = Network.dns.servers
        if !servers.isEmpty { lines.append(("DNS", servers.joined(separator: ", "))) }
        // A configured VPN that is not connected carries no traffic: only
        // connected ones are shown. `status network` lists them all.
        let vpns = Network.vpns.filter { $0.status == "connected" }.map(\.name)
        if !vpns.isEmpty { lines.append(("VPN", vpns.joined(separator: ", "))) }

        let name = Network.computerName ?? ProcessInfo.processInfo.hostName
        return Facts(title: "\(NSUserName())@\(name)", lines: lines)
    }

    /// "100% · charged · on power adapter". The rest of what IOKit's power
    /// sources say is in `status hardware`.
    static func describe(_ battery: Hardware.Battery) -> String {
        var parts = ["\(battery.percent)%"]
        if battery.isCharging {
            parts.append("charging")
        } else if battery.isCharged {
            parts.append("charged")
        }
        parts.append(battery.onExternalPower ? "on power adapter" : "on battery")
        if let minutes = battery.minutesRemaining {
            parts.append("\(Format.duration(TimeInterval(minutes * 60))) \(battery.isCharging ? "to full" : "left")")
        }
        return parts.joined(separator: " · ")
    }
}
