import Foundation
import TerminalKit

/// status: read-only views of this Mac, one category at a time.
///
/// Every value comes from a documented macOS interface or a file in a
/// documented format, grouped and printed. Nothing is cached, written, run or
/// sent over the network.
@main
enum Status {
    /// Each line of the usage fits 80 columns.
    static let areas: [(name: String, about: String)] = [
        ("hardware", "Mac, CPU, GPU, memory, storage, displays, power"),
        ("software", "macOS, updates, apps, startup items, developer tools"),
        ("network", "connection, Wi-Fi, VPN, sharing, listening sockets, interfaces"),
        ("keys", "tokens, token and keychain keys, SSH, Git signing, sudo"),
        ("keychain", "the login keychain's lock and every password"),
        ("certificates", "trusted CAs, certificates, identities"),
        ("git", "every repository in your home folder and its branches"),
        ("virtualization", "VM support, running VMs, UTM, Apple container"),
    ]

    static var usage: String {
        (["usage: status <category>", ""] + areas.map { "  \($0.name.padding(toLength: 16, withPad: " ", startingAt: 0))\($0.about)" })
            .joined(separator: "\n")
    }

    static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        // Help is asked for, so it goes to standard output and succeeds.
        guard let area = arguments.first, !["-h", "--help"].contains(area) else {
            print(usage)
            return
        }
        guard arguments.count == 1 else { fail("one category at a time") }
        let report: Report
        switch area {
        case "hardware": report = await HardwareArea.report()
        case "software": report = SoftwareArea.report()
        case "network": report = await NetworkArea.report()
        case "keys": report = KeysArea.report()
        case "keychain": report = KeychainArea.report()
        case "certificates": report = CertificatesArea.report()
        case "git": report = GitArea.report()
        case "virtualization": report = VirtualizationArea.report()
        default: fail("no category “\(area)”")
        }
        let heading = [Network.computerName ?? Machine.modelIdentifier, Format.moment(Date())]
        let terminal = Terminal.current
        print(Renderer.render(report, palette: terminal.palette, width: terminal.columns, heading: heading))
    }

    static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("status: \(message)\n\n\(usage)\n".utf8))
        exit(2)
    }
}
