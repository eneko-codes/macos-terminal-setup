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
        // A policy names its use; a policy string limits it further.
        let ssl = SecPolicyCreateSSL(true, nil)
        let host = kSecTrustSettingsPolicyString as String
        #expect(Keychain.describe(trustSettings: [[result: UInt32(1), policy: ssl, host: "example.com"]]) == "trusted for TLS example.com")
        #expect(Keychain.describe(trustSettings: [[result: UInt32(2), policy: ssl], [result: UInt32(3)]]) == "trusted for TLS; distrusted")
        #expect(Keychain.describe(trustSettings: [[policy: SecPolicyCreateBasicX509()], [policy: ssl]]) == "trusted for X.509, TLS")
        #expect(Keychain.describe(trustSettings: [[kSecTrustSettingsApplication as String: "app"]]) == "trusted for one app")
        #expect(Keychain.describe(trustSettings: [[result: UInt32(4)]]) == "neither trusted nor distrusted")
    }

    @Test func passwordsAreNamedByLabelThenServiceOrServer() {
        let modified = Date(timeIntervalSince1970: 1_800_000_000)
        let app = Keychain.password(
            from: [kSecAttrLabel as String: "Example App", kSecAttrAccount as String: "user@example.com",
                   kSecAttrService as String: "com.example.app", kSecAttrModificationDate as String: modified,
                   kSecAttrCreationDate as String: modified],
            keychain: "login", isInternet: false)
        #expect(app == Keychain.Password(
            keychain: "login", kind: "app", name: "Example App", account: "user@example.com", place: "com.example.app", created: modified,
            modified: modified))
        // An internet password is where its server, port and path say; its
        // own description, when it has one, says what kind it is.
        let web = Keychain.password(
            from: [kSecAttrServer as String: "example.com", kSecAttrProtocol as String: kSecAttrProtocolHTTPS, kSecAttrAccount as String: "",
                   kSecAttrPort as String: 8443, kSecAttrPath as String: "/login", kSecAttrDescription as String: "Web form password"],
            keychain: "login", isInternet: true)
        #expect(web == Keychain.Password(
            keychain: "login", kind: "Web form password", name: "example.com:8443/login", account: "none", place: "example.com:8443/login",
            created: nil, modified: nil))
        #expect(Keychain.password(from: [kSecAttrServer as String: "example.com"], keychain: "login", isInternet: true).kind == "internet")
        #expect(Keychain.password(from: [:], keychain: "System", isInternet: false).name == "unnamed")
        #expect(Keychain.protocolName("nope") == "internet")
    }

    /// The key class and type come back as numbers or as strings; both read.
    @Test func keysReadTheirClassAndTypeInEitherForm() {
        let number = Keychain.key(
            from: [kSecAttrLabel as String: "Example", kSecAttrKeyClass as String: NSNumber(value: 1), kSecAttrKeyType as String: NSNumber(value: 73),
                   kSecAttrKeySizeInBits as String: 256],
            keychain: "login")
        #expect(number == Keychain.Key(keychain: "login", name: "Example", keyClass: "private", type: "P-256", uses: "none"))
        let string = Keychain.key(
            from: [kSecAttrKeyClass as String: "0", kSecAttrKeyType as String: "42", kSecAttrKeySizeInBits as String: 2048], keychain: "System")
        #expect(string == Keychain.Key(keychain: "System", name: "unnamed", keyClass: "public", type: "RSA 2048", uses: "none"))
        let uses = [kSecAttrCanSign as String: true, kSecAttrCanDecrypt as String: NSNumber(value: true), kSecAttrCanWrap as String: false]
        #expect(Keychain.uses(uses) == "sign, decrypt")
    }

    @Test func keychainTablesSayWhatTheyCouldNotRead() {
        #expect(CertificatesArea.authorityTable(nil).empty == "not readable")
        #expect(CertificatesArea.authorityTable([]).empty == "none set")
        #expect(KeychainArea.passwordTable(nil).empty == "not readable")
        let details = Keychain.CertificateDetails(
            name: "Example Root CA", issuer: "Example Root CA", validFrom: nil, expires: nil, key: "RSA 4096", uses: "any", emails: [])
        let authority = Keychain.Authority(details: details, setBy: "administrator", setOn: nil, trust: "trusted")
        // The certificate titles its record; the rest are its facts.
        #expect(CertificatesArea.authorityTable([authority]).rows == [["Example Root CA", "trusted", "administrator", "unknown", "Example Root CA", "unknown"]])
    }

    /// X.690: the first byte holds two arcs, later arcs are base 128.
    @Test func objectIdentifiersDecodeAsX690WritesThem() {
        #expect(Keychain.objectIdentifier(Data([0x2B, 0x06, 0x01, 0x05, 0x05, 0x07, 0x03, 0x03])) == "1.3.6.1.5.5.7.3.3")
        #expect(Keychain.objectIdentifier(Data([0x2A, 0x86, 0x48, 0x86, 0xF7, 0x63])) == "1.2.840.113635")
        #expect(Keychain.objectIdentifier(Data()) == nil)
        // A last byte with its high bit set leaves an arc unfinished.
        #expect(Keychain.objectIdentifier(Data([0x2B, 0x86])) == nil)
        #expect(Keychain.usageName("1.3.6.1.5.5.7.3.3") == "code signing")
        #expect(Keychain.usageName("1.2.3.4") == "1.2.3.4")
    }

    @Test func aDistinguishedNameIsShownByItsMostSpecificPart() {
        func part(_ oid: String, _ value: String) -> [String: Any] {
            [kSecPropertyKeyLabel as String: oid, kSecPropertyKeyValue as String: value]
        }
        #expect(Keychain.name(in: [part("2.5.4.6", "US"), part("2.5.4.10", "ACME Ltd"), part("2.5.4.3", "ACME Root CA")]) == "ACME Root CA")
        #expect(Keychain.name(in: [part("2.5.4.6", "US"), part("2.5.4.10", "ACME Ltd")]) == "ACME Ltd")
        #expect(Keychain.name(in: [part("2.5.4.6", "US")]) == nil)
    }

    /// macOS's own certificates read through the same path as the keychain's.
    @Test func certificateDetailsComeFromItsFields() throws {
        var code: SecStaticCode?
        SecStaticCodeCreateWithPath(URL(fileURLWithPath: "/bin/ls") as CFURL, [], &code)
        var information: CFDictionary?
        SecCodeCopySigningInformation(try #require(code), SecCSFlags(rawValue: kSecCSSigningInformation), &information)
        let chain = try #require((information as? [String: Any])?[kSecCodeInfoCertificates as String] as? [SecCertificate])
        let leaf = Keychain.details(of: try #require(chain.first))
        #expect(leaf.uses == "code signing")
        #expect(leaf.issuer == Keychain.details(of: chain[1]).name)
        #expect(leaf.key.hasPrefix("RSA") || leaf.key.hasPrefix("P-"))
        #expect(try #require(leaf.validFrom) < (try #require(leaf.expires)))
    }

    // MARK: SSH, Git and sudo files

    /// sshd(8): an optional marker, host patterns, key type, key, comment.
    @Test func knownHostsReadAsSshdDescribesThem() {
        let key = "ssh-ed25519 " + Data([0, 0, 0, 11] + Array("ssh-ed25519".utf8) + [0, 0, 0, 32] + Array(repeating: UInt8(7), count: 32)).base64EncodedString()
        let text = """
            # a comment

            example.com,192.0.2.1 \(key) a comment
            @cert-authority *.example.com \(key)
            |1|aGFzaA==|c2FsdA== \(key)
            broken.example.com
            """
        let hosts = SecureShell.knownHosts(in: text, file: "user")
        // A line with no key is still in the file: it shows, with no key.
        #expect(hosts.map(\.hosts) == ["example.com,192.0.2.1", "*.example.com", "hashed", "broken.example.com"])
        #expect(hosts.map(\.marker) == ["none", "@cert-authority", "none", "none"])
        #expect(hosts.map { $0.key?.type } == ["ssh-ed25519", "ssh-ed25519", "ssh-ed25519", nil])
    }

    @Test func allowedSignersAndPamModulesAreCountedFromTheirFiles() {
        #expect(KeysArea.allowedSigners(in: "# comment\n\nuser@example.com ssh-ed25519 AAAA\n  \n") == 1)
        let pam = "# sudo: auth account password session\nauth       include        sudo_local\nauth       sufficient     pam_smartcard.so\naccount    required       pam_permit.so\n"
        #expect(KeysArea.authModules(in: pam) == ["include sudo_local", "pam_smartcard.so"])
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
