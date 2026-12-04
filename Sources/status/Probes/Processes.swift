import Darwin
import Foundation

/// Running processes and their open files, through libproc
/// (sys/proc_info.h), the interface `ps` and `lsof` use. Every process's name
/// and executable can be read; its files only for this user's processes.
enum Processes {
    static var identifiers: [Int32] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        // Room for processes started between the two calls.
        var pids = [Int32](repeating: 0, count: Int(count) + 64)
        let filled = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size))
        return pids.prefix(Int(max(0, filled))).filter { $0 > 0 }
    }

    static func name(of pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXCOMLEN))
        let length = proc_name(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self) : nil
    }

    static func executablePath(of pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self) : nil
    }

    /// The descriptors of one type a process has open.
    static func descriptors(of pid: Int32, type: Int32) -> [Int32] {
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return [] }
        var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / MemoryLayout<proc_fdinfo>.stride)
        let filled = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &descriptors, size)
        return descriptors.prefix(Int(max(0, filled)) / MemoryLayout<proc_fdinfo>.stride)
            .filter { $0.proc_fdtype == UInt32(type) }.map(\.proc_fd)
    }

    /// Paths of the files a process has open.
    static func openFiles(of pid: Int32) -> [String] {
        descriptors(of: pid, type: PROX_FDTYPE_VNODE).compactMap { descriptor in
            var information = vnode_fdinfowithpath()
            let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
            guard proc_pidfdinfo(pid, descriptor, PROC_PIDFDVNODEPATHINFO, &information, size) == size else { return nil }
            return withUnsafeBytes(of: information.pvip.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        }
    }

    // MARK: Listening sockets

    struct Listener: Hashable {
        /// "tcp" or "udp".
        var transport: String
        var port: Int
        /// "*" for every address of its family.
        var address: String
        var isIPv6: Bool
        var pid: Int32
        var command: String
    }

    /// TCP sockets in the listening state and UDP sockets bound to a port
    /// but connected to no peer, loopback left out.
    static var listeners: [Listener] {
        var found = Set<Listener>()
        for pid in identifiers {
            for descriptor in descriptors(of: pid, type: PROX_FDTYPE_SOCKET) {
                var information = socket_fdinfo()
                let size = Int32(MemoryLayout<socket_fdinfo>.size)
                guard proc_pidfdinfo(pid, descriptor, PROC_PIDFDSOCKETINFO, &information, size) == size else { continue }
                let socket = information.psi
                let internet: in_sockinfo
                let transport: String
                if socket.soi_kind == SOCKINFO_TCP, socket.soi_proto.pri_tcp.tcpsi_state == TSI_S_LISTEN {
                    (internet, transport) = (socket.soi_proto.pri_tcp.tcpsi_ini, "tcp")
                } else if socket.soi_kind == SOCKINFO_IN, socket.soi_protocol == IPPROTO_UDP, socket.soi_proto.pri_in.insi_fport == 0 {
                    (internet, transport) = (socket.soi_proto.pri_in, "udp")
                } else {
                    continue
                }
                // The port is stored in network byte order in the low 16 bits.
                let port = Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: internet.insi_lport)))
                let isIPv6 = internet.insi_vflag & UInt8(INI_IPV6) != 0
                let address = isIPv6
                    ? withUnsafeBytes(of: internet.insi_laddr.ina_6) { text(family: AF_INET6, bytes: Array($0)) }
                    : withUnsafeBytes(of: internet.insi_laddr.ina_46.i46a_addr4) { text(family: AF_INET, bytes: Array($0)) }
                guard port != 0, !isLoopback(address) else { continue }
                found.insert(
                    Listener(transport: transport, port: port, address: address, isIPv6: isIPv6, pid: pid, command: name(of: pid) ?? "?"))
            }
        }
        return found.sorted { ($0.port, $0.transport, $0.isIPv6 ? 1 : 0, $0.pid) < ($1.port, $1.transport, $1.isIPv6 ? 1 : 0, $1.pid) }
    }

    /// An address in the form inet_ntop writes, "*" for the unspecified one.
    static func text(family: Int32, bytes: [UInt8]) -> String {
        guard bytes.contains(where: { $0 != 0 }) else { return "*" }
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_ntop(family, bytes, &buffer, socklen_t(buffer.count)) != nil else { return "?" }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// 127.0.0.0/8, ::1 and IPv4 loopback mapped into IPv6.
    static func isLoopback(_ address: String) -> Bool {
        address.hasPrefix("127.") || address == "::1" || address.lowercased().hasPrefix("::ffff:127.")
    }
}
