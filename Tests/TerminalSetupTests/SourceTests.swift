import Foundation
import Security
import Testing

@testable import TerminalKit
@testable import status

/// Files in documented formats and values from libproc, read the way each
/// category reads them.
struct SourceTests {
    // MARK: sudo

    @Test func sudoUsesTouchIDOnlyWhenAnAuthLineLoadsPamTid() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pam-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func file(_ name: String, _ text: String) throws -> String {
            let path = folder.appendingPathComponent(name).path
            try Data(text.utf8).write(to: URL(fileURLWithPath: path))
            return path
        }
        let template = try file("template", "# sudo_local: local config file which survives system update\n#auth       sufficient     pam_tid.so\n")
        let enabled = try file("enabled", "auth       sufficient     pam_tid.so\n")
        let other = try file("other", "auth       sufficient     pam_smartcard.so\n")
        #expect(KeysArea.sudoUsesTouchID(files: [template, other, folder.appendingPathComponent("missing").path]) == false)
        #expect(KeysArea.sudoUsesTouchID(files: [template, enabled]) == true)
        // A file that exists but cannot be read leaves the answer unknown,
        // unless another file already says yes.
        let unreadable = try file("unreadable", "auth       sufficient     pam_tid.so\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadable)
        #expect(KeysArea.sudoUsesTouchID(files: [unreadable, other]) == nil)
        #expect(KeysArea.sudoUsesTouchID(files: [unreadable, enabled]) == true)
    }

    @Test(arguments: [
        (kSecAttrKeyTypeECSECPrimeRandom as String, 256, "P-256"), (kSecAttrKeyTypeRSA as String, 2048, "RSA 2048"),
        ("unknown", 128, "128 bits"),
    ] as [(String, Int, String)])
    func tokenKeysNameTheirAlgorithm(type: String, bits: Int, expected: String) {
        #expect(Keychain.keyType(type, bits: bits) == expected)
    }

    // MARK: Keychain

    /// SecTrustSettings.h: an empty array trusts always; a usage constraint
    /// without a result trusts as a root; a policy, app, policy string or key
    /// usage limits it to some uses.
    @Test func trustSettingsReadAsTheHeaderDefinesThem() {
        let result = kSecTrustSettingsResult as String, policy = kSecTrustSettingsPolicy as String
        #expect(Keychain.describe(trustSettings: []) == "trusted")
        #expect(Keychain.describe(trustSettings: [[:]]) == "trusted")
        #expect(Keychain.describe(trustSettings: [[result: UInt32(3)]]) == "distrusted")
        #expect(Keychain.describe(trustSettings: [[result: UInt32(1), policy: "ssl"]]) == "trusted for some uses")
        #expect(Keychain.describe(trustSettings: [[result: UInt32(2), policy: "ssl"], [result: UInt32(3)]]) == "trusted for some uses, distrusted")
        #expect(Keychain.describe(trustSettings: [[result: UInt32(4)]]) == "neither trusted nor distrusted")
    }

    @Test func passwordsAreNamedByLabelThenServiceOrServer() {
        let modified = Date(timeIntervalSince1970: 1_800_000_000)
        let app = Keychain.password(
            from: [kSecAttrLabel as String: "Example App", kSecAttrAccount as String: "user@example.com",
                   kSecAttrService as String: "com.example.app", kSecAttrModificationDate as String: modified],
            keychain: "login", isInternet: false)
        #expect(app == Keychain.Password(keychain: "login", kind: "app", name: "Example App", account: "user@example.com", modified: modified))
        let web = Keychain.password(
            from: [kSecAttrServer as String: "example.com", kSecAttrProtocol as String: kSecAttrProtocolHTTPS, kSecAttrAccount as String: ""],
            keychain: "login", isInternet: true)
        #expect(web == Keychain.Password(keychain: "login", kind: "https", name: "example.com", account: "none", modified: nil))
        #expect(Keychain.password(from: [:], keychain: "System", isInternet: false).name == "unnamed")
        #expect(Keychain.protocolName("nope") == "internet")
    }

    /// The key class and type come back as numbers or as strings; both read.
    @Test func keysReadTheirClassAndTypeInEitherForm() {
        let number = Keychain.key(
            from: [kSecAttrLabel as String: "Example", kSecAttrKeyClass as String: NSNumber(value: 1), kSecAttrKeyType as String: NSNumber(value: 73),
                   kSecAttrKeySizeInBits as String: 256],
            keychain: "login")
        #expect(number == Keychain.Key(keychain: "login", name: "Example", keyClass: "private", type: "P-256"))
        let string = Keychain.key(
            from: [kSecAttrKeyClass as String: "0", kSecAttrKeyType as String: "42", kSecAttrKeySizeInBits as String: 2048], keychain: "System")
        #expect(string == Keychain.Key(keychain: "System", name: "unnamed", keyClass: "public", type: "RSA 2048"))
    }

    @Test func keychainTablesSayWhatTheyCouldNotRead() {
        #expect(KeysArea.authorityTable(nil).empty == "not readable")
        #expect(KeysArea.authorityTable([]).empty == "none set")
        #expect(KeysArea.passwordTable(nil).empty == "not readable")
        let authority = Keychain.Authority(name: "Example Root CA", setBy: "administrator", trust: "trusted", expires: nil)
        #expect(KeysArea.authorityTable([authority]).rows == [["administrator", "trusted", "unknown", "Example Root CA"]])
    }

    // MARK: Signatures

    /// Each kind is a requirement the signature satisfies, so these use code
    /// whose signer is certain: macOS's own tools, this test's ad-hoc signed
    /// executable, and a file that is not code at all.
    @Test func signersAreReadFromVerifiedSignatures() throws {
        #expect(Signing.signer(of: "/bin/ls") == .apple)
        #expect(Signing.signer(of: CommandLine.arguments[0]) == .adHoc)
        let text = FileManager.default.temporaryDirectory.appendingPathComponent("unsigned-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: text) }
        try Data("not code".utf8).write(to: text)
        #expect([.unsigned, .unreadable].contains(Signing.signer(of: text.path)))
    }

    // MARK: Startup items

    /// launchd.plist(5): Program must be absolute; a bare first argument is
    /// found in _PATH_STDPATH; BundleProgram lies inside an app.
    @Test func startupProgramsAreResolvedAsLaunchdDoes() {
        #expect(SoftwareArea.program(of: ["ProgramArguments": ["sh", "-c", "true"]]) == ("/bin/sh", "Apple"))
        #expect(SoftwareArea.program(of: ["ProgramArguments": ["/bin/sh"]]) == ("/bin/sh", "Apple"))
        #expect(SoftwareArea.program(of: ["Program": "sh"]) == ("sh", "not an absolute path"))
        #expect(SoftwareArea.program(of: ["ProgramArguments": ["no-such-program-example"]]) == ("no-such-program-example", "program missing"))
        #expect(SoftwareArea.program(of: ["Program": "/nonexistent/example"]) == ("/nonexistent/example", "program missing"))
        #expect(SoftwareArea.program(of: ["BundleProgram": "Contents/MacOS/Example"]) == ("Contents/MacOS/Example", "inside its app"))
        #expect(SoftwareArea.program(of: [:]) == ("none", "no program"))
    }

    // MARK: Updates

    @Test func theNewestXProtectWins() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("xprotect-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        func bundle(_ name: String, version: String, modified: Date) throws -> String {
            let contents = folder.appendingPathComponent("\(name)/XProtect.bundle/Contents")
            try FileManager.default.createDirectory(at: contents.appendingPathComponent("Resources"), withIntermediateDirectories: true)
            let info = try PropertyListSerialization.data(fromPropertyList: ["CFBundleShortVersionString": version], format: .xml, options: 0)
            try info.write(to: contents.appendingPathComponent("Info.plist"))
            let signatures = contents.appendingPathComponent("Resources/XProtect.plist")
            try Data().write(to: signatures)
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: signatures.path)
            return contents.deletingLastPathComponent().path
        }
        let early = Date(timeIntervalSince1970: 1_800_000_000), late = early.addingTimeInterval(86_400)
        let installed = try bundle("installed", version: "99", modified: early)
        let updated = try bundle("updated", version: "99", modified: late)
        let newer = try bundle("newer", version: "100", modified: early)
        #expect(SoftwareArea.xprotect(bundles: [installed, updated])?.updated == late)
        #expect(SoftwareArea.xprotect(bundles: [updated, newer])?.version == "100")
        #expect(SoftwareArea.xprotect(bundles: ["/nonexistent/example"]) == nil)
    }

    // MARK: Applications

    @Test func applicationsAreCountedBySignerAndListedWithIt() {
        let applications = [
            SoftwareArea.Application(name: "Example", version: "1.0", signer: .developer("ACME Ltd (ABCDE12345)")),
            SoftwareArea.Application(name: "Calculator", version: nil, signer: .apple),
            SoftwareArea.Application(name: "Tool", version: "2", signer: .adHoc),
        ]
        let summary = SoftwareArea.applicationSummary(applications)
        #expect(summary.map { "\($0.label) \($0.value)" } == ["Total 3", "Apple 1", "Developer ID 1", "Ad-hoc signature 1"])
        // Apple's own are only counted; the rest are listed with their signer.
        let table = SoftwareArea.applicationTable(applications)
        #expect(table.rows == [["Example", "1.0", "ACME Ltd (ABCDE12345)"], ["Tool", "2", "Ad-hoc signature"]])
        #expect(SoftwareArea.applicationSummary([]).map(\.value) == ["none"])
    }

    // MARK: Sockets

    @Test func socketAddressesReadAsInetNtopWritesThem() {
        #expect(Processes.text(family: AF_INET, bytes: [0, 0, 0, 0]) == "*")
        #expect(Processes.text(family: AF_INET, bytes: [192, 0, 2, 10]) == "192.0.2.10")
        #expect(Processes.text(family: AF_INET6, bytes: [UInt8](repeating: 0, count: 15) + [1]) == "::1")
        #expect(Processes.text(family: AF_INET6, bytes: [UInt8](repeating: 0, count: 16)) == "*")
    }

    @Test(arguments: [
        ("127.0.0.1", true), ("127.1.2.3", true), ("::1", true), ("::ffff:127.0.0.1", true), ("*", false), ("192.0.2.10", false),
        ("::2", false),
    ])
    func loopbackIsEveryAddressThatNeverLeavesTheMac(address: String, isLoopback: Bool) {
        #expect(Processes.isLoopback(address) == isLoopback)
    }
}
