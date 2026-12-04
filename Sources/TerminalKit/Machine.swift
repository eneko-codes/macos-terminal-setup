import Darwin
import Foundation

/// The kernel's own numbers, read with sysctl and Mach calls: typed values,
/// no text to parse.
package enum Machine {
    // MARK: sysctl

    package static func integer<Value: FixedWidthInteger>(_ name: String, as type: Value.Type = Value.self) -> Value? {
        var value: Value = 0
        var size = MemoryLayout<Value>.size
        return sysctlbyname(name, &value, &size, nil, 0) == 0 ? value : nil
    }

    package static func string(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
    }

    // MARK: Identity

    package static var systemVersion: String { string("kern.osproductversion") ?? "?" }
    package static var systemBuild: String { string("kern.osversion") ?? "?" }
    /// Darwin's release, which `uname -r` prints.
    package static var kernelRelease: String { string("kern.osrelease") ?? "?" }
    /// The model identifier, such as Mac99,1.
    package static var modelIdentifier: String { string("hw.model") ?? "?" }

    package static var bootTime: Date? {
        var boot = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &boot, &size, nil, 0) == 0, boot.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(boot.tv_sec) + TimeInterval(boot.tv_usec) / 1e6)
    }

    // MARK: Processor

    package static var processorName: String { string("machdep.cpu.brand_string") ?? "?" }
    package static var coreCount: Int { Int(integer("hw.physicalcpu", as: Int32.self) ?? 0) }

    package struct CoreGroup: Equatable {
        /// The kernel's name for the level: "Performance", "Efficiency".
        package var name: String
        package var count: Int
    }

    /// Cores by performance level, fastest first. Empty on a processor whose
    /// cores are all alike, which has a single level.
    package static var coreGroups: [CoreGroup] {
        guard let levels = integer("hw.nperflevels", as: Int32.self), levels > 1 else { return [] }
        return (0..<levels).compactMap { level in
            guard let name = string("hw.perflevel\(level).name"),
                let count = integer("hw.perflevel\(level).physicalcpu", as: Int32.self)
            else { return nil }
            return CoreGroup(name: name, count: Int(count))
        }
    }

    /// Runnable threads averaged over 1, 5 and 15 minutes.
    package static var loadAverage: [Double] {
        var averages = [Double](repeating: 0, count: 3)
        return getloadavg(&averages, 3) == 3 ? averages : []
    }

    /// Busy share of all cores between two readings `interval` apart. One
    /// reading alone gives only the average since boot.
    package static func processorUse(over interval: TimeInterval) -> Double? {
        guard let before = processorTicks() else { return nil }
        Thread.sleep(forTimeInterval: interval)
        guard let after = processorTicks() else { return nil }
        return busyShare(before: before, after: after)
    }

    /// Ticks since boot. The kernel keeps them 32 bits wide and lets them
    /// wrap, so differences are taken at that width.
    package typealias Ticks = (busy: UInt32, idle: UInt32)

    /// Nil when no tick passed between the readings.
    package static func busyShare(before: Ticks, after: Ticks) -> Double? {
        let busy = Double(after.busy &- before.busy)
        let total = busy + Double(after.idle &- before.idle)
        return total > 0 ? busy / total : nil
    }

    private static func processorTicks() -> Ticks? {
        var load = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &load) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { return nil }
        let ticks = [load.cpu_ticks.0, load.cpu_ticks.1, load.cpu_ticks.2, load.cpu_ticks.3]
        let idle = ticks[Int(CPU_STATE_IDLE)]
        let busy = ticks.enumerated().filter { $0.offset != Int(CPU_STATE_IDLE) }.reduce(UInt32(0)) { $0 &+ $1.element }
        return (busy, idle)
    }

    // MARK: Memory

    /// Memory by the page counts of vm_statistics64 (mach/vm_statistics.h).
    /// "Used" is a sum of three of them: what apps hold, what the kernel
    /// wires and what the compressor occupies. The kernel's memory pressure
    /// level has no documented interface that reads it, so it is not here.
    package struct Memory {
        package var total: UInt64
        /// Anonymous pages that are not purgeable.
        package var app: UInt64
        package var wired: UInt64
        /// What the compressor occupies, not what it holds.
        package var compressed: UInt64
        /// File-backed pages and purgeable ones: released first when needed.
        package var cachedFiles: UInt64
        package var used: UInt64 { min(total, app + wired + compressed) }
        package var swapUsed: UInt64
        package var swapTotal: UInt64
    }

    package static var memory: Memory? {
        var statistics = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &statistics) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        var pageSize: vm_size_t = 0
        guard status == KERN_SUCCESS, host_page_size(mach_host_self(), &pageSize) == KERN_SUCCESS,
            let total = integer("hw.memsize", as: UInt64.self)
        else { return nil }
        let page = UInt64(pageSize)
        let anonymous = UInt64(statistics.internal_page_count), purgeable = UInt64(statistics.purgeable_count)

        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        let hasSwap = sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0
        return Memory(
            total: total, app: (anonymous > purgeable ? anonymous - purgeable : 0) * page,
            wired: UInt64(statistics.wire_count) * page, compressed: UInt64(statistics.compressor_page_count) * page,
            cachedFiles: (UInt64(statistics.external_page_count) + purgeable) * page,
            swapUsed: hasSwap ? swap.xsu_used : 0, swapTotal: hasSwap ? swap.xsu_total : 0)
    }
}
