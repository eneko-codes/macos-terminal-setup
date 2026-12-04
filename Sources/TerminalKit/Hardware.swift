import CoreGraphics
import Darwin
import Foundation
import IOKit
import IOKit.graphics
import IOKit.ps

/// Storage, power and displays, each through the framework that owns it.
package enum Hardware {
    // MARK: Storage

    package struct Volume {
        package var name: String
        package var mountPoint: String
        /// "APFS", "ExFAT": the description Finder shows.
        package var format: String
        package var total: UInt64
        /// What Finder calls available: free space plus what macOS would
        /// purge to make room. `df` leaves the purgeable part out.
        package var available: UInt64
        package var isReadOnly: Bool
        package var used: UInt64 { total > available ? total - available : 0 }
    }

    /// The startup volume. On APFS its capacity is the container's, shared
    /// with the Data volume where everything that is not the sealed system lives.
    package static var startupVolume: Volume? { volume(at: "/", isReadOnly: false) }

    /// The local volumes Finder shows. getfsstat with MNT_NOWAIT answers from
    /// the kernel's cache, so a network volume whose server is gone cannot
    /// stall it; network volumes are left out, since asking one for its
    /// capacity can.
    package static var localVolumes: [Volume] {
        let count = getfsstat(nil, 0, MNT_NOWAIT)
        guard count > 0 else { return [] }
        // Annotated: in an expression, `statfs` names the function.
        var mounts: [statfs] = Array(repeating: .init(), count: Int(count))
        let filled = getfsstat(&mounts, Int32(mounts.count * MemoryLayout<statfs>.stride), MNT_NOWAIT)
        return mounts.prefix(Int(max(0, filled))).compactMap { mount in
            let flags = Int32(bitPattern: mount.f_flags)
            guard flags & MNT_LOCAL != 0, flags & MNT_DONTBROWSE == 0 else { return nil }
            let point = withUnsafeBytes(of: mount.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            // "/" is the sealed system snapshot, read-only by design; what is
            // written to the startup disk goes to its Data volume.
            return volume(at: point, isReadOnly: flags & MNT_RDONLY != 0 && point != "/")
        }
    }

    private static func volume(at path: String, isReadOnly: Bool) -> Volume? {
        let keys: Set<URLResourceKey> = [
            .volumeLocalizedNameKey, .volumeLocalizedFormatDescriptionKey, .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
        ]
        guard let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: keys),
            let total = values.volumeTotalCapacity
        else { return nil }
        // The important-usage figure exists only where macOS manages
        // purgeable space; elsewhere plain free space is the same thing.
        let available = values.volumeAvailableCapacityForImportantUsage.map { Int($0) } ?? values.volumeAvailableCapacity ?? 0
        return Volume(
            name: values.volumeLocalizedName ?? path, mountPoint: path, format: values.volumeLocalizedFormatDescription ?? "?",
            total: UInt64(max(0, total)), available: UInt64(max(0, available)), isReadOnly: isReadOnly)
    }

    // MARK: Power

    package struct Battery {
        package var percent: Int
        package var isCharging: Bool
        package var isCharged: Bool
        package var onExternalPower: Bool
        /// Minutes until empty or full, when the system has an estimate.
        package var minutesRemaining: Int?
    }

    /// Nil on a Mac without a battery. From IOKit's power sources, whose
    /// keys IOPSKeys.h documents.
    package static var battery: Battery? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
            let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                let current = description[kIOPSCurrentCapacityKey] as? Int,
                let maximum = description[kIOPSMaxCapacityKey] as? Int, maximum > 0
            else { continue }
            let isCharging = description[kIOPSIsChargingKey] as? Bool ?? false
            let minutes = description[isCharging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey] as? Int
            return Battery(
                percent: current * 100 / maximum, isCharging: isCharging,
                isCharged: description[kIOPSIsChargedKey] as? Bool ?? false,
                onExternalPower: description[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue,
                // IOKit answers -1 while it is still estimating.
                minutesRemaining: minutes.flatMap { $0 > 0 ? $0 : nil })
        }
        return nil
    }

    // MARK: Displays

    package struct Display {
        package var identifier: CGDirectDisplayID
        package var pixelWidth: Int
        package var pixelHeight: Int
        /// The size apps lay out in: smaller than the pixels in a Retina mode.
        package var pointWidth: Int
        package var pointHeight: Int
        /// 0 when the display does not report one.
        package var refreshRate: Double
        package var isBuiltIn: Bool
        package var isMain: Bool
    }

    /// Displays that are drawing, main first. Empty without a window
    /// server, as over SSH.
    package static var displays: [Display] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var identifiers = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &identifiers, &count) == .success else { return [] }
        let displays = identifiers.prefix(Int(count)).compactMap { identifier -> Display? in
            guard let mode = CGDisplayCopyDisplayMode(identifier) else { return nil }
            return Display(
                identifier: identifier, pixelWidth: mode.pixelWidth, pixelHeight: mode.pixelHeight, pointWidth: mode.width,
                pointHeight: mode.height, refreshRate: mode.refreshRate,
                isBuiltIn: CGDisplayIsBuiltin(identifier) != 0, isMain: CGDisplayIsMain(identifier) != 0)
        }
        return displays.filter(\.isMain) + displays.filter { !$0.isMain }
    }

    /// "1920 × 1080 · 60 Hz": the size System Settings shows, the one apps
    /// lay out in, and the refresh rate.
    package static func describe(_ display: Display) -> String {
        var text = "\(display.pointWidth) × \(display.pointHeight)"
        if display.refreshRate > 0 { text += " · \(Int(display.refreshRate.rounded())) Hz" }
        return text
    }

    /// The panel's own resolution: the mode the display marks as native.
    /// Nil when it marks none, as some projectors and adapters do.
    package static func nativeResolution(of display: CGDirectDisplayID) -> (width: Int, height: Int)? {
        let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        guard let modes = CGDisplayCopyAllDisplayModes(display, options) as? [CGDisplayMode] else { return nil }
        let native = modes.filter { $0.ioFlags & UInt32(kDisplayModeNativeFlag) != 0 }.max { $0.pixelWidth < $1.pixelWidth }
        return native.map { ($0.pixelWidth, $0.pixelHeight) }
    }
}
