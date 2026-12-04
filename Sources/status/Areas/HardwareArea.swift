import AppKit
import DiskArbitration
import Foundation
import Metal
import TerminalKit

/// The machine: CPU, GPU, memory, storage, displays and power.
enum HardwareArea {
    /// How long the CPU is watched to measure its use.
    static let sample: TimeInterval = 0.3

    static func report() async -> Report {
        async let processorUse = Machine.processorUse(over: sample)

        var processor = [Row("Chip", Machine.processorName), Row("Cores", "\(Machine.coreCount)")]
        processor += Machine.coreGroups.map { Row("\($0.name) cores", "\($0.count)") }
        if let use = await processorUse { processor.append(Row("In use", Format.percent(use, of: 1))) }
        let load = Machine.loadAverage
        if load.count == 3 {
            processor += zip(["1 min", "5 min", "15 min"], load).map { Row("Load, \($0)", String(format: "%.2f", $1)) }
        }

        return Report(
            area: "hardware",
            sections: [
                Section(title: "Mac", rows: [
                    Row("Computer name", Network.computerName ?? "not set"), Row("Identifier", Machine.modelIdentifier),
                ]),
                Section(title: "CPU", rows: processor),
                Section(title: "GPU", rows: graphicsRows()),
                Section(title: "Memory", rows: memoryRows()),
                Section(title: "Storage", table: storageTable()),
                Section(title: "Displays", table: displayTable()),
                Section(title: "Power", rows: powerRows()),
            ])
    }

    /// Every GPU Metal can use, by the name Metal gives it.
    private static func graphicsRows() -> [Row] {
        let devices = MTLCopyAllDevices()
        guard !devices.isEmpty else { return [Row("GPU", "none reported")] }
        return devices.flatMap { device in
            [Row("Chip", device.name), Row("Memory", device.hasUnifiedMemory ? "unified with the CPU" : "its own")]
        }
    }

    /// "Used" is app, wired and compressed memory, as Activity Monitor counts.
    private static func memoryRows() -> [Row] {
        guard let memory = Machine.memory else { return [Row("Memory", "not readable")] }
        return [
            Row("Installed", Format.memory(memory.total)), Row("Used", Format.memory(memory.used)),
            Row("App", Format.memory(memory.app)), Row("Wired", Format.memory(memory.wired)),
            Row("Compressed", Format.memory(memory.compressed)), Row("Cached files", Format.memory(memory.cachedFiles)),
            Row("Swap used", Format.memory(memory.swapUsed)), Row("Swap size", Format.memory(memory.swapTotal)),
        ]
    }

    /// Each local volume, with DiskArbitration's word on whether the medium
    /// under it is encrypted. "/" is the sealed system snapshot; what is
    /// written goes to its Data volume, so that one is asked.
    private static func storageTable() -> Table {
        let session = DASessionCreate(nil)
        let rows = Hardware.localVolumes.map { volume -> [String] in
            let path = volume.mountPoint == "/" ? "/System/Volumes/Data" : volume.mountPoint
            let description = session
                .flatMap { DADiskCreateFromVolumePath(nil, $0, URL(fileURLWithPath: path) as CFURL) }
                .flatMap { DADiskCopyDescription($0) as? [String: Any] }
            let encrypted = (description?[kDADiskDescriptionMediaEncryptedKey as String] as? Bool).map { $0 ? "yes" : "no" } ?? "unknown"
            return [
                volume.name, Format.bytes(volume.total), Format.bytes(volume.used), Format.bytes(volume.available), volume.format,
                encrypted, volume.isReadOnly ? "no" : "yes", volume.mountPoint,
            ]
        }
        return Table(["Volume", "Size", "Used", "Available", "Format", "Encrypted", "Writable", "Mounted at"], rows)
    }

    private static func displayTable() -> Table {
        // The name is AppKit's alone; Core Graphics has the modes.
        var names: [CGDirectDisplayID: String] = [:]
        for screen in NSScreen.screens {
            if let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                names[number.uint32Value] = screen.localizedName
            }
        }
        let rows = Hardware.displays.map { display -> [String] in
            let native = Hardware.nativeResolution(of: display.identifier).map { "\($0.width) × \($0.height)" } ?? "unknown"
            return [
                names[display.identifier] ?? (display.isBuiltIn ? "Built-in display" : "External display"),
                display.isBuiltIn ? "built-in" : "external", "\(display.pointWidth) × \(display.pointHeight)",
                "\(display.pixelWidth) × \(display.pixelHeight)", native,
                display.refreshRate > 0 ? "\(Int(display.refreshRate.rounded())) Hz" : "unknown", display.isMain ? "yes" : "no",
            ]
        }
        return Table(["Display", "Connection", "Looks like", "Rendered", "Native", "Refresh", "Main"], rows, empty: "none in this session")
    }

    private static func powerRows() -> [Row] {
        var rows: [Row] = []
        if let battery = Hardware.battery {
            rows.append(Row("Battery", "\(battery.percent)%"))
            rows.append(Row("State", battery.isCharging ? "charging" : battery.isCharged ? "charged" : "not charging"))
            if let minutes = battery.minutesRemaining {
                rows.append(Row(battery.isCharging ? "Until full" : "Remaining", Format.duration(TimeInterval(minutes * 60))))
            }
            rows.append(Row("Source", battery.onExternalPower ? "power adapter" : "battery"))
        } else {
            rows.append(Row("Battery", "none"))
        }
        let thermal: String
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermal = "nominal"
        case .fair: thermal = "fair"
        case .serious: thermal = "serious"
        case .critical: thermal = "critical"
        @unknown default: thermal = "unknown"
        }
        rows.append(Row("Thermal state", thermal))
        return rows
    }
}
