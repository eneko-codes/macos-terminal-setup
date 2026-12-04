import AppKit
import Foundation
import ServiceManagement
import TerminalKit
import Virtualization

/// What this Mac can virtualise, the virtual machines running now, and the
/// tools that run them: the Virtualization framework, libproc and launchd.
/// UTM's and Apple container's own files are not read: their formats are
/// not documented.
enum VirtualizationArea {
    static func report() -> Report {
        Report(
            area: "virtualization",
            sections: [
                Section(title: "This Mac", rows: hostRows()),
                Section(title: "Running virtual machines", table: runningTable()),
                Section(title: "UTM", rows: utmRows()),
                Section(title: "Apple container", rows: containerRows()),
                Section(title: "Apple container services", table: containerServices()),
            ])
    }

    private static func hostRows() -> [Row] {
        let rosetta: String
        switch VZLinuxRosettaDirectoryShare.availability {
        case .installed: rosetta = "installed"
        case .notInstalled: rosetta = "not installed"
        case .notSupported: rosetta = "not supported"
        @unknown default: rosetta = "unknown"
        }
        return [
            Row("Hypervisor", Machine.integer("kern.hv_support", as: Int32.self) == 1 ? "supported" : "not supported"),
            Row("Virtualization", VZVirtualMachine.isSupported ? "supported" : "not supported"),
            Row("Most CPUs a VM", "\(VZVirtualMachineConfiguration.maximumAllowedCPUCount)"),
            Row("Most memory a VM", Format.memory(VZVirtualMachineConfiguration.maximumAllowedMemorySize)),
            Row("Rosetta for Linux", rosetta),
        ]
    }

    /// Processes that run a virtual machine: Apple's Virtualization service,
    /// one per VM whatever app started it, and QEMU's launcher, which UTM
    /// uses for emulation. A VM in a .utm bundle is named by that bundle.
    private static func runningTable() -> Table {
        let rows = Processes.identifiers.compactMap { pid -> [String]? in
            guard let path = Processes.executablePath(of: pid) else { return nil }
            let engine: String
            if path.contains("com.apple.Virtualization.VirtualMachine") {
                engine = "Apple Virtualization"
            } else if path.hasSuffix("/QEMULauncher") {
                engine = "QEMU"
            } else {
                return nil
            }
            let bundle = Processes.openFiles(of: pid).lazy.compactMap { file -> String? in
                guard let end = file.range(of: ".utm/") else { return nil }
                return URL(fileURLWithPath: String(file[..<end.lowerBound])).lastPathComponent
            }.first
            return [bundle ?? "unnamed", engine, "\(pid)"]
        }
        return Table(["Virtual machine", "Engine", "PID"], rows)
    }

    private static func utmRows() -> [Row] {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.utmapp.UTM") else { return [Row("Installed", "no")] }
        let version = Bundle(url: app)?.infoDictionary?["CFBundleShortVersionString"] as? String
        return [Row("Version", version ?? "unknown"), Row("Location", app.path)]
    }

    /// Where the tool is, found on PATH; it is never run.
    private static func containerRows() -> [Row] {
        [Row("Installed", Executables.find("container") ?? "no")]
    }

    /// Apple's container tool runs as launchd jobs in this user's domain:
    /// one for its service and one per running container. The ServiceManagement call is deprecated without
    /// a successor and still answers.
    private static func containerServices() -> Table {
        let prefix = "com.apple.container."
        let rows = (SMCopyAllJobDictionaries(kSMDomainUserLaunchd)?.takeRetainedValue() as? [[String: Any]] ?? [])
            .compactMap { job -> [String]? in
                guard let label = job["Label"] as? String, label.hasPrefix(prefix) else { return nil }
                let pid = job["PID"] as? Int
                return [String(label.dropFirst(prefix.count)), pid == nil ? "loaded" : "running", pid.map(String.init) ?? ""]
            }.sorted { $0[0] < $1[0] }
        return Table(["Service", "State", "PID"], rows)
    }
}
