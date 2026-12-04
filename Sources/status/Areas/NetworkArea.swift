import Foundation
import ServiceManagement
import TerminalKit

/// The connection, Wi-Fi, VPN services, what the Mac shares, the sockets
/// that accept connections, and every interface that carries an address.
enum NetworkArea {
    /// How long the primary interface is watched to measure its traffic.
    static let sample: TimeInterval = 0.3

    static func report() async -> Report {
        let primary = Network.primary
        async let traffic = primary.map { Network.throughput(of: $0.interface, over: sample) } ?? nil
        let interfaces = Network.interfaces

        var connection: [Row] = []
        if let primary {
            connection.append(Row("Interface", primary.displayName ?? primary.interface))
            connection.append(Row("Device", primary.interface))
            connection += primary.ipv4.map { Row("IPv4", $0.withPrefix) }
            if let router = primary.ipv4Router { connection.append(Row("Router", router)) }
            connection += primary.ipv6.map { Row("IPv6", $0.withPrefix) }
            if let router = primary.ipv6Router { connection.append(Row("IPv6 router", router)) }
            if let hardware = primary.hardwareAddress { connection.append(Row("Hardware MAC", hardware)) }
            connection.append(Row("MAC in use", primary.linkAddress ?? "withheld by macOS"))
        } else {
            connection.append(Row("Interface", "no default route"))
        }
        let dns = Network.dns
        connection += dns.servers.isEmpty ? [Row("DNS server", "none")] : dns.servers.map { Row("DNS server", $0) }
        connection += dns.searchDomains.map { Row("Search domain", $0) }
        let proxies = Network.proxies
        connection += proxies.isEmpty ? [Row("Proxy", "none")] : proxies.map { Row("Proxy", $0) }
        if let name = Network.localHostName { connection.append(Row("Local name", "\(name).local")) }
        if let traffic = await traffic {
            connection.append(Row("Download", "\(Format.bytes(traffic.received))/s"))
            connection.append(Row("Upload", "\(Format.bytes(traffic.sent))/s"))
        }
        let active = interfaces.filter { $0.isUp && $0.isRunning && !$0.addresses.isEmpty }

        return Report(
            area: "network",
            sections: [
                Section(title: "Connection", rows: connection),
                Section(title: "Wi-Fi", rows: wifiRows()),
                Section(title: "VPN", table: vpnTable()),
                Section(title: "Sharing", rows: sharingRows()),
                Section(title: "Listening sockets of your processes", table: listenerTable()),
                Section(title: "Interfaces", rows: [
                    Row("Active", "\(active.count)"), Row("Inactive", "\(interfaces.count - active.count)"),
                ]),
                Section(title: "Active interfaces", table: interfaceTable(active)),
            ])
    }

    private static func wifiRows() -> [Row] {
        guard let wifi = Network.wifi else { return [Row("Wi-Fi", "no Wi-Fi interface")] }
        guard wifi.isOn else { return [Row("Wi-Fi", "off")] }
        guard wifi.isAssociated else { return [Row("Wi-Fi", "on, not joined")] }
        var rows = [Row("Security", wifi.security), Row("Standard", wifi.standard ?? "unknown")]
        rows.append(Row("Link rate", "\(Int(wifi.transmitRate)) Mbit/s"))
        if let channel = wifi.channel { rows.append(Row("Channel", "\(channel)")) }
        if let band = wifi.band { rows.append(Row("Band", band)) }
        if let width = wifi.channelWidth { rows.append(Row("Channel width", width)) }
        rows.append(Row("Signal", "\(wifi.signal) dBm"))
        rows.append(Row("Noise", "\(wifi.noise) dBm"))
        return rows
    }

    /// The VPN services of the current network location and their state.
    /// Their names are the user's, so they are data in a table, not labels.
    private static func vpnTable() -> Table {
        Table(["Service", "State"], Network.vpns.map { [$0.name, $0.status] }, empty: "none configured")
    }

    /// Each Sharing service loads a launchd job in the system domain. The
    /// ServiceManagement call that reads one is deprecated without a
    /// successor and still answers.
    private static func sharingRows() -> [Row] {
        let services = [
            ("Remote Login", "com.openssh.sshd"), ("Screen Sharing", "com.apple.screensharing"),
            ("Remote Management", "com.apple.RemoteDesktop.agent"), ("File Sharing", "com.apple.smbd"),
            ("Remote Apple Events", "com.apple.AEServer"),
        ]
        return services.map { label, job in
            Row(label, SMJobCopyDictionary(kSMDomainSystemLaunchd, job as CFString)?.takeRetainedValue() != nil ? "on" : "off")
        }
    }

    /// One record per socket, titled by the process that holds it: a
    /// process listening on IPv4 and IPv6 has two.
    private static func listenerTable() -> Table {
        let rows = Processes.listeners.map { socket in
            [
                socket.command, "\(socket.port)", socket.transport.uppercased(),
                "\(socket.isIPv6 ? "IPv6" : "IPv4") \(socket.address == "*" ? "any" : socket.address)", "\(socket.pid)",
            ]
        }
        return Table(["Process", "Port", "Protocol", "Address", "PID"], rows)
    }

    private static func interfaceTable(_ interfaces: [Network.Interface]) -> Table {
        let rows = interfaces.map { interface -> [String] in
            let counters = Network.counters(of: interface.name)
            return [
                interface.name, interface.displayName ?? "", interface.ipv4.map(\.withPrefix).joined(separator: " "),
                counters.map { Format.bytes($0.received) } ?? "", counters.map { Format.bytes($0.sent) } ?? "",
                interface.ipv6.map(\.withPrefix).joined(separator: " "),
            ]
        }
        return Table(["Interface", "Name", "IPv4", "Received", "Sent", "IPv6"], rows)
    }
}
