import Foundation
import TerminalKit

/// What runs on the Mac: macOS and how it updates, the applications and who
/// signed them, what launchd starts, and the toolchains and package
/// managers on PATH.
enum SoftwareArea {
    private static let toolchains: [(name: String, command: String)] = [
        ("Swift", "swift"), ("Clang", "clang"), ("Python", "python3"), ("Ruby", "ruby"), ("Node.js", "node"), ("Deno", "deno"),
        ("Bun", "bun"), ("Go", "go"), ("Rust", "rustc"), ("Java", "java"),
    ]
    private static let managers = [
        "brew", "port", "nix", "mas", "npm", "pnpm", "yarn", "pip3", "pipx", "uv", "conda", "gem", "cargo", "rustup", "go",
        "composer", "dotnet", "mise", "asdf",
    ]

    static func report() -> Report {
        let applications = applications
        var macOS = [
            Row("Version", Machine.systemVersion), Row("Build", Machine.systemBuild), Row("Kernel", "Darwin \(Machine.kernelRelease)"),
            Row("User", NSUserName()),
        ]
        if let boot = Machine.bootTime {
            macOS.append(Row("Uptime", Format.duration(Date().timeIntervalSince(boot))))
            macOS.append(Row("Booted", Format.moment(boot)))
        }
        let found = managers.compactMap { name in Executables.find(name).map { Row(name, $0) } }
        return Report(
            area: "software",
            sections: [
                Section(title: "macOS", rows: macOS),
                Section(title: "Updates", rows: updateRows()),
                Section(title: "Applications", rows: applicationSummary(applications)),
                Section(title: "Applications not from Apple", table: applicationTable(applications)),
                Section(title: "Startup items", table: startupTable()),
                Section(title: "Toolchains on PATH", rows: toolchains.compactMap { tool in Executables.find(tool.command).map { Row(tool.name, $0) } }),
                Section(title: "Package managers on PATH", rows: found.isEmpty ? [Row("Package managers", "none")] : found),
            ])
    }

    // MARK: Updates

    /// The two places XProtect's bundle is kept: the copy macOS installs,
    /// and the one its updates write since they started arriving through
    /// iCloud. No document names them, so both are read and the newer wins.
    static let xprotectBundles = [
        "/Library/Apple/System/Library/CoreServices/XProtect.bundle", "/private/var/protected/xprotect/XProtect.bundle",
    ]

    /// The newest XProtect: the highest version, then the latest signatures.
    static func xprotect(bundles: [String] = xprotectBundles) -> (version: String, updated: Date?)? {
        let found = bundles.compactMap { path -> (version: String, updated: Date?)? in
            let bundle = URL(fileURLWithPath: path)
            guard let version = Bundle(url: bundle)?.infoDictionary?["CFBundleShortVersionString"] as? String else { return nil }
            let signatures = bundle.appendingPathComponent("Contents/Resources/XProtect.plist")
            return (version, (try? signatures.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate)
        }
        return found.max { a, b in
            let order = a.version.compare(b.version, options: .numeric)
            return order == .orderedSame ? (a.updated ?? .distantPast) < (b.updated ?? .distantPast) : order == .orderedAscending
        }
    }

    /// XProtect's version, from its bundle, and the switches of System
    /// Settings › General › Software Update › Automatic Updates, whose keys
    /// Apple documents for device management. An absent key is a switch
    /// never changed here.
    private static func updateRows() -> [Row] {
        var rows: [Row] = []
        if let xprotect = xprotect() {
            rows.append(Row("XProtect", xprotect.version))
            if let updated = xprotect.updated { rows.append(Row("XProtect updated", Format.day(updated))) }
        }
        let settings = [
            ("Check for updates", "AutomaticCheckEnabled"), ("Download updates", "AutomaticDownload"),
            ("Install macOS", "AutomaticallyInstallMacOSUpdates"), ("Security responses", "CriticalUpdateInstall"),
            ("System data files", "ConfigDataInstall"),
        ]
        for (label, key) in settings {
            let value = Preferences.value(key, in: "com.apple.SoftwareUpdate", anyUser: true) as? Bool
            rows.append(Row(label, value.map { $0 ? "automatic" : "off" } ?? "not set"))
        }
        return rows
    }

    // MARK: Applications

    struct Application {
        var name: String
        var version: String?
        var signer: Signing.Signer
    }

    /// The apps Finder's Applications folder shows: the system's, the
    /// Mac's and this user's, with their Utilities folders.
    static var applications: [Application] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let folders = [
            "/System/Applications", "/System/Applications/Utilities", "/Applications", "/Applications/Utilities", "\(home)/Applications",
        ]
        return folders.flatMap { folder in
            ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix(".app") }.map { name in
                let path = "\(folder)/\(name)"
                let version = Bundle(path: path)?.infoDictionary?["CFBundleShortVersionString"] as? String
                return Application(name: String(name.dropLast(4)), version: version, signer: Signing.signer(of: path))
            }
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// How many applications each kind of signer signed.
    static func applicationSummary(_ applications: [Application]) -> [Row] {
        guard !applications.isEmpty else { return [Row("Applications", "none")] }
        let counts = Dictionary(grouping: applications, by: \.signer.kind).mapValues(\.count)
        return [Row("Total", "\(applications.count)")] + Signing.Signer.kinds.compactMap { kind in counts[kind].map { Row(kind, "\($0)") } }
    }

    /// Every application Apple did not write, with who signed it. Apple's
    /// own are only counted: they come with macOS.
    static func applicationTable(_ applications: [Application]) -> Table {
        let rows = applications.filter { $0.signer != .apple }.map { [$0.name, $0.version ?? "none", $0.signer.signedBy] }
        return Table(["Application", "Version", "Signed by"], rows)
    }

    // MARK: Startup items

    /// The jobs launchd starts from the three folders apps install into, in
    /// launchd.plist(5)'s format, with who signed the program each runs.
    private static func startupTable() -> Table {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var rows: [[String]] = []
        for folder in ["\(home)/Library/LaunchAgents", "/Library/LaunchAgents", "/Library/LaunchDaemons"] {
            let shownFolder = folder.replacingOccurrences(of: home, with: "~")
            for name in ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted() where name.hasSuffix(".plist") {
                let job = NSDictionary(contentsOfFile: "\(folder)/\(name)") as? [String: Any] ?? [:]
                let program = program(of: job)
                rows.append([job["Label"] as? String ?? String(name.dropLast(6)), program.signature, shownFolder, program.shown])
            }
        }
        return Table(["Label", "Signature", "Folder", "Program"], rows)
    }

    /// The executable a job runs, as launchd.plist(5) resolves it, and who
    /// signed it. Program must be an absolute path; without it, the first
    /// of ProgramArguments is absolute or found in _PATH_STDPATH.
    /// BundleProgram, for jobs SMAppService installs, is relative to an app
    /// the file does not name.
    static func program(of job: [String: Any]) -> (shown: String, signature: String) {
        func signed(_ path: String) -> String {
            FileManager.default.fileExists(atPath: path) ? Signing.signer(of: path).signedBy : "program missing"
        }
        if let program = job["Program"] as? String {
            return (program, program.hasPrefix("/") ? signed(program) : "not an absolute path")
        }
        if let first = (job["ProgramArguments"] as? [String])?.first {
            if first.hasPrefix("/") { return (first, signed(first)) }
            let standardPath = "/usr/bin:/bin:/usr/sbin:/sbin"
            let found = standardPath.split(separator: ":").map { "\($0)/\(first)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
            return found.map { ($0, signed($0)) } ?? (first, "program missing")
        }
        if let bundled = job["BundleProgram"] as? String { return (bundled, "inside its app") }
        return ("none", "no program")
    }
}
