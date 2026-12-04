import CoreWLAN
import Darwin
import Foundation
import SystemConfiguration

/// The network as the system holds it: System Configuration's dynamic store
/// and preferences, the kernel's interface list and CoreWLAN.
package enum Network {
    private static var store: SCDynamicStore? { SCDynamicStoreCreate(nil, "macos-terminal-setup" as CFString, nil, nil) }

    private static func state(_ key: String) -> [String: Any]? {
        guard let store else { return nil }
        return SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any]
    }

    // MARK: Interfaces

    package struct Address: Equatable {
        package var text: String
        package var prefixLength: Int
        package var isIPv6: Bool
        /// "192.0.2.10/24".
        package var withPrefix: String { "\(text)/\(prefixLength)" }
    }

    package struct Interface {
        /// BSD name: en0, utun4.
        package var name: String
        /// The name System Settings gives a network port: Wi-Fi, Ethernet.
        package var displayName: String?
        package var isUp: Bool
        package var isRunning: Bool
        /// Link-local IPv6 addresses are left out: every interface has one.
        package var addresses: [Address] = []
        /// The MAC address the interface uses now, which the network sees.
        /// With Private Wi-Fi Address on it differs from the hardware's. Nil
        /// when there is none, or when macOS withholds it: see `withheldAddress`.
        package var linkAddress: String?
        /// The MAC address burned into the hardware, for network ports.
        package var hardwareAddress: String?

        package var ipv4: [Address] { addresses.filter { !$0.isIPv6 } }
        package var ipv6: [Address] { addresses.filter(\.isIPv6) }
    }

    /// Every interface the kernel has, in its order.
    package static var interfaces: [Interface] {
        var displayNames: [String: String] = [:]
        var hardwareAddresses: [String: String] = [:]
        for interface in (SCNetworkInterfaceCopyAll() as? [SCNetworkInterface]) ?? [] {
            guard let bsd = SCNetworkInterfaceGetBSDName(interface) as String? else { continue }
            displayNames[bsd] = SCNetworkInterfaceGetLocalizedDisplayName(interface) as String?
            hardwareAddresses[bsd] = (SCNetworkInterfaceGetHardwareAddressString(interface) as String?)?.lowercased()
        }
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        var order: [String] = []
        var byName: [String: Interface] = [:]
        var cursor = list
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            let name = String(cString: entry.pointee.ifa_name)
            if byName[name] == nil {
                order.append(name)
                let flags = Int32(entry.pointee.ifa_flags)
                byName[name] = Interface(
                    name: name, displayName: displayNames[name], isUp: flags & IFF_UP != 0, isRunning: flags & IFF_RUNNING != 0,
                    hardwareAddress: hardwareAddresses[name])
            }
            if let address = entry.pointee.ifa_addr, Int32(address.pointee.sa_family) == AF_LINK {
                byName[name]?.linkAddress = linkAddress(address)
                continue
            }
            guard let address = entry.pointee.ifa_addr,
                [AF_INET, AF_INET6].contains(Int32(address.pointee.sa_family)),
                let text = numericHost(address), !text.lowercased().hasPrefix("fe80:")
            else { continue }
            let isIPv6 = Int32(address.pointee.sa_family) == AF_INET6
            byName[name]?.addresses.append(
                Address(text: text, prefixLength: prefixLength(entry.pointee.ifa_netmask, isIPv6: isIPv6), isIPv6: isIPv6))
        }
        return order.compactMap { byName[$0] }
    }

    /// The six bytes of an Ethernet-style address in a sockaddr_dl, after
    /// the interface's name. Nil for links without one (loopback, tunnels).
    private static func linkAddress(_ address: UnsafePointer<sockaddr>) -> String? {
        address.withMemoryRebound(to: sockaddr_dl.self, capacity: 1) { link in
            let nameLength = Int(link.pointee.sdl_nlen), length = Int(link.pointee.sdl_alen)
            guard length == 6 else { return nil }
            // sdl_data is declared 12 bytes long but runs to the end of
            // sdl_len, so it is read through the pointer, not the copy.
            let start = UnsafeRawPointer(link).advanced(by: MemoryLayout<sockaddr_dl>.offset(of: \.sdl_data)! + nameLength)
            let text = macText(Array(UnsafeRawBufferPointer(start: start, count: length)))
            return text == withheldAddress ? nil : text
        }
    }

    /// What getifaddrs and the routing sysctl give a process macOS does not
    /// entitle to see the MAC address in use. The hardware address, from
    /// SystemConfiguration, stays readable.
    package static let withheldAddress = "02:00:00:00:00:00"

    /// "00:00:5e:00:53:01".
    package static func macText(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02x", $0) }.joined(separator: ":")
    }

    private static func numericHost(_ address: UnsafePointer<sockaddr>) -> String? {
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0
        else { return nil }
        return String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func prefixLength(_ mask: UnsafeMutablePointer<sockaddr>?, isIPv6: Bool) -> Int {
        guard let mask else { return isIPv6 ? 128 : 32 }
        let bytes: [UInt8] = isIPv6
            ? mask.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { pointer in withUnsafeBytes(of: pointer.pointee.sin6_addr) { Array($0) } }
            : mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { pointer in withUnsafeBytes(of: pointer.pointee.sin_addr) { Array($0) } }
        return prefixLength(mask: bytes)
    }

    /// The leading one bits of a netmask.
    package static func prefixLength(mask: [UInt8]) -> Int {
        var length = 0
        for byte in mask {
            length += byte.leadingZeroBitCount == 0 ? (~byte).leadingZeroBitCount : 0
            if byte != 0xFF { break }
        }
        return length
    }

    // MARK: The primary connection

    package struct Primary {
        package var interface: String
        package var displayName: String?
        package var addresses: [Address]
        package var ipv4Router: String?
        package var ipv6Router: String?
        package var linkAddress: String?
        package var hardwareAddress: String?
        package var ipv4: [Address] { addresses.filter { !$0.isIPv6 } }
        package var ipv6: [Address] { addresses.filter(\.isIPv6) }
        /// The default route leaves through a tunnel: a VPN carries it.
        package var isTunnel: Bool { ["utun", "ipsec", "ppp"].contains { interface.hasPrefix($0) } }
    }

    /// The interface the default route leaves by, IPv4 first; IPv6 for a
    /// network that has no IPv4. Nil when the Mac has no default route.
    package static var primary: Primary? {
        let ipv4 = state("State:/Network/Global/IPv4"), ipv6 = state("State:/Network/Global/IPv6")
        guard let name = ipv4?["PrimaryInterface"] as? String ?? ipv6?["PrimaryInterface"] as? String else { return nil }
        let interface = interfaces.first { $0.name == name }
        // Each family's router counts only when that family leaves by the same interface.
        func router(_ global: [String: Any]?) -> String? {
            global?["PrimaryInterface"] as? String == name ? global?["Router"] as? String : nil
        }
        return Primary(
            interface: name, displayName: interface?.displayName, addresses: interface?.addresses ?? [],
            ipv4Router: router(ipv4), ipv6Router: router(ipv6), linkAddress: interface?.linkAddress,
            hardwareAddress: interface?.hardwareAddress)
    }

    // MARK: Traffic

    package struct Traffic {
        package var received: UInt64
        package var sent: UInt64
    }

    /// Bytes per second through one interface, between two readings
    /// `interval` apart.
    package static func throughput(of interface: String, over interval: TimeInterval) -> Traffic? {
        guard interval > 0, let before = counters(of: interface) else { return nil }
        Thread.sleep(forTimeInterval: interval)
        guard let after = counters(of: interface) else { return nil }
        return rate(from: before, to: after, over: interval)
    }

    /// Nil when a counter went down between the readings: the interface was
    /// recreated and counts again from zero, so the difference means nothing.
    package static func rate(from before: Traffic, to after: Traffic, over interval: TimeInterval) -> Traffic? {
        guard interval > 0, after.received >= before.received, after.sent >= before.sent else { return nil }
        return Traffic(
            received: UInt64(Double(after.received - before.received) / interval),
            sent: UInt64(Double(after.sent - before.sent) / interval))
    }

    /// Bytes since the interface came up. From the routing sysctl, whose
    /// counters are 64-bit; the ones getifaddrs carries wrap at 4 GiB.
    package static func counters(of interface: String) -> Traffic? {
        let index = if_nametoindex(interface)
        guard index != 0 else { return nil }
        var request: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, Int32(index)]
        var length = 0
        guard sysctl(&request, UInt32(request.count), nil, &length, nil, 0) == 0, length > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&request, UInt32(request.count), &buffer, &length, nil, 0) == 0 else { return nil }

        var offset = 0
        while offset + MemoryLayout<if_msghdr>.size <= length {
            let header = buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self) }
            let messageLength = Int(header.ifm_msglen)
            guard messageLength > 0, offset + messageLength <= length else { break }
            if Int32(header.ifm_type) == RTM_IFINFO2, messageLength >= MemoryLayout<if_msghdr2>.size {
                let message = buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self) }
                return Traffic(received: message.ifm_data.ifi_ibytes, sent: message.ifm_data.ifi_obytes)
            }
            offset += messageLength
        }
        return nil
    }

    // MARK: Wi-Fi

    package struct WiFi {
        package var interface: String
        package var isOn: Bool
        /// Joined to a network.
        package var isAssociated: Bool
        package var security: String
        package var standard: String?
        package var band: String?
        package var channel: Int?
        package var channelWidth: String?
        /// Megabits per second the link is negotiated at.
        package var transmitRate: Double
        /// dBm.
        package var signal: Int
        package var noise: Int
    }

    /// The network's name needs Location Services, which a terminal does not
    /// normally have; everything here is readable without it.
    package static var wifi: WiFi? {
        guard let interface = CWWiFiClient.shared().interface(), let name = interface.interfaceName else { return nil }
        let standards: [CWPHYMode: String] = [
            .mode11a: "802.11a", .mode11b: "802.11b", .mode11g: "802.11g", .mode11n: "Wi-Fi 4", .mode11ac: "Wi-Fi 5",
            .mode11ax: "Wi-Fi 6", .mode11be: "Wi-Fi 7",
        ]
        let bands: [CWChannelBand: String] = [.band2GHz: "2.4 GHz", .band5GHz: "5 GHz", .band6GHz: "6 GHz"]
        let widths: [CWChannelWidth: String] = [.width20MHz: "20 MHz", .width40MHz: "40 MHz", .width80MHz: "80 MHz", .width160MHz: "160 MHz"]
        let mode = interface.activePHYMode()
        let channel = interface.wlanChannel()
        return WiFi(
            interface: name, isOn: interface.powerOn(), isAssociated: mode != .modeNone,
            security: securityName(interface.security()), standard: standards[mode], band: channel.flatMap { bands[$0.channelBand] },
            channel: channel.map(\.channelNumber), channelWidth: channel.flatMap { widths[$0.channelWidth] },
            transmitRate: interface.transmitRate(), signal: interface.rssiValue(), noise: interface.noiseMeasurement())
    }

    private static func securityName(_ security: CWSecurity) -> String {
        switch security {
        case .none: "open"
        case .WEP, .dynamicWEP: "WEP"
        case .wpaPersonal, .wpaPersonalMixed: "WPA Personal"
        case .wpa2Personal, .personal: "WPA2 Personal"
        case .wpa3Personal: "WPA3 Personal"
        case .wpa3Transition: "WPA2/WPA3 Personal"
        case .wpaEnterprise, .wpaEnterpriseMixed: "WPA Enterprise"
        case .wpa2Enterprise, .enterprise: "WPA2 Enterprise"
        case .wpa3Enterprise: "WPA3 Enterprise"
        case .OWE, .oweTransition: "Enhanced Open"
        default: "unknown"
        }
    }

    // MARK: Names, DNS and proxies

    /// The name System Settings › General › Sharing shows.
    package static var computerName: String? { SCDynamicStoreCopyComputerName(store, nil) as String? }

    /// The Bonjour name, without ".local".
    package static var localHostName: String? { SCDynamicStoreCopyLocalHostName(store) as String? }

    /// The resolvers ordinary lookups go to, and the domains they append.
    package static var dns: (servers: [String], searchDomains: [String]) {
        let dns = state("State:/Network/Global/DNS") ?? [:]
        return (
            dns[kSCPropNetDNSServerAddresses as String] as? [String] ?? [],
            dns[kSCPropNetDNSSearchDomains as String] as? [String] ?? []
        )
    }

    /// Each proxy the system has switched on: "HTTPS proxy.example.com:8080".
    package static var proxies: [String] {
        guard let settings = SCDynamicStoreCopyProxies(store) as? [String: Any] else { return [] }
        func enabled(_ key: CFString) -> Bool { (settings[key as String] as? Int) == 1 }
        func server(_ name: String, _ enable: CFString, _ host: CFString, _ port: CFString) -> String? {
            guard enabled(enable) else { return nil }
            let port = (settings[port as String] as? Int).map { ":\($0)" } ?? ""
            return "\(name) \(settings[host as String] as? String ?? "?")\(port)"
        }
        var found = [
            server("HTTP", kSCPropNetProxiesHTTPEnable, kSCPropNetProxiesHTTPProxy, kSCPropNetProxiesHTTPPort),
            server("HTTPS", kSCPropNetProxiesHTTPSEnable, kSCPropNetProxiesHTTPSProxy, kSCPropNetProxiesHTTPSPort),
            server("SOCKS", kSCPropNetProxiesSOCKSEnable, kSCPropNetProxiesSOCKSProxy, kSCPropNetProxiesSOCKSPort),
        ].compactMap { $0 }
        if enabled(kSCPropNetProxiesProxyAutoConfigEnable) {
            found.append("automatic configuration \(settings[kSCPropNetProxiesProxyAutoConfigURLString as String] as? String ?? "")")
        }
        if enabled(kSCPropNetProxiesProxyAutoDiscoveryEnable) { found.append("automatic discovery") }
        return found
    }

    // MARK: VPN

    package struct VPN {
        package var name: String
        package var status: String
    }

    /// The VPN services of the current network location and the state of each.
    package static var vpns: [VPN] {
        guard let preferences = SCPreferencesCreate(nil, "macos-terminal-setup" as CFString, nil),
            let set = SCNetworkSetCopyCurrent(preferences),
            let services = SCNetworkSetCopyServices(set) as? [SCNetworkService]
        else { return [] }
        // A NetworkExtension VPN's interface type is "VPN", which has no
        // public constant; the others are the built-in protocols.
        let types = ["VPN", kSCNetworkInterfaceTypeIPSec as String, kSCNetworkInterfaceTypeL2TP as String, kSCNetworkInterfaceTypePPP as String]
        return services.compactMap { service in
            guard SCNetworkServiceGetEnabled(service),
                let interface = SCNetworkServiceGetInterface(service),
                let type = SCNetworkInterfaceGetInterfaceType(interface) as String?, types.contains(type),
                let identifier = SCNetworkServiceGetServiceID(service),
                let connection = SCNetworkConnectionCreateWithServiceID(nil, identifier, nil, nil)
            else { return nil }
            let status: String
            switch SCNetworkConnectionGetStatus(connection) {
            case .connected: status = "connected"
            case .connecting: status = "connecting"
            case .disconnecting: status = "disconnecting"
            case .disconnected: status = "disconnected"
            default: status = "unknown"
            }
            return VPN(name: SCNetworkServiceGetName(service) as String? ?? "VPN", status: status)
        }
    }
}
