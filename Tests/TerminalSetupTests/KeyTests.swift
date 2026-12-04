import Foundation
import Testing

@testable import status

/// OpenSSH's key formats, against invented keys.
struct KeyTests {
    /// SSH's length-prefixed fields.
    private func blob(_ fields: [Data]) -> Data {
        fields.reduce(into: Data()) { data, field in
            data.append(contentsOf: withUnsafeBytes(of: UInt32(field.count).bigEndian, Array.init))
            data.append(field)
        }
    }

    private var ed25519: Data { blob([Data("ssh-ed25519".utf8), Data(repeating: 7, count: 32)]) }

    private func privateKeyFile(cipher: String, lineEnding: String = "\n") -> String {
        var body = Data("openssh-key-v1\0".utf8)
        body.append(blob([Data(cipher.utf8), Data("none".utf8), Data()]))
        body.append(contentsOf: [0, 0, 0, 1])
        body.append(blob([ed25519, Data(repeating: 0, count: 64)]))
        // Wrapped across lines, as ssh-keygen writes it.
        let wrapped = body.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
            .split(separator: "\n").joined(separator: lineEnding)
        return ["-----BEGIN OPENSSH PRIVATE KEY-----", wrapped, "-----END OPENSSH PRIVATE KEY-----", ""].joined(separator: lineEnding)
    }

    @Test func publicKeyLineGivesTypeFingerprintAndComment() throws {
        let parsed = try #require(SecureShell.PublicKey(line: "ssh-ed25519 \(ed25519.base64EncodedString()) user@example.com"))
        #expect(parsed.type == "ssh-ed25519")
        #expect(parsed.fingerprint.hasPrefix("SHA256:"))
        #expect(!parsed.fingerprint.hasSuffix("="))
        #expect(parsed.shortType == "ed25519")
        #expect(!parsed.isHandle)
        #expect(parsed.curvePoint == nil)
    }

    @Test(arguments: ["ssh-ed25519", "ssh-ed25519 !!!notbase64", "ssh-rsa AAAA", ""])
    func malformedPublicKeyLinesAreRefused(line: String) {
        #expect(SecureShell.PublicKey(line: line) == nil)
    }

    @Test func publicKeyLineWhoseBlobNamesAnotherTypeIsRefused() {
        let key = blob([Data("ssh-rsa".utf8), Data(repeating: 1, count: 8)])
        #expect(SecureShell.PublicKey(line: "ssh-ed25519 \(key.base64EncodedString())") == nil)
    }

    @Test func aBlobCutShortReadsAsNothing() {
        var reader = SecureShell.Reader(Data([0, 0, 0, 9, 1, 2]))
        #expect(reader.field() == nil)
        var empty = SecureShell.Reader(Data())
        #expect(empty.integer() == nil)
    }

    @Test func securityKeyBlobYieldsItsCurvePoint() throws {
        let point = Data([4] + [UInt8](repeating: 9, count: 64))
        let type = "sk-ecdsa-sha2-nistp256@openssh.com"
        let key = blob([Data(type.utf8), Data("nistp256".utf8), point, Data("ssh:".utf8)])
        let parsed = try #require(SecureShell.PublicKey(line: "\(type) \(key.base64EncodedString())"))
        #expect(parsed.isHandle)
        #expect(parsed.shortType == "sk-ecdsa-nistp256")
        #expect(parsed.curvePoint == point)
    }

    @Test(arguments: [("none", SecureShell.Protection.noPassphrase), ("aes256-ctr", .passphrase)])
    func privateKeyFileSaysWhetherItIsEncrypted(cipher: String, protection: SecureShell.Protection) throws {
        let file = try #require(SecureShell.privateKey(named: "id_example", text: privateKeyFile(cipher: cipher)))
        #expect(file.protection == protection)
        #expect(file.publicKey?.type == "ssh-ed25519")
    }

    /// A key saved on Windows has CRLF line endings.
    @Test func privateKeyWithWindowsLineEndingsIsStillRead() throws {
        let file = try #require(SecureShell.privateKey(named: "id_example", text: privateKeyFile(cipher: "none", lineEnding: "\r\n")))
        #expect(file.publicKey?.type == "ssh-ed25519")
        #expect(file.protection == .noPassphrase)
    }

    @Test(arguments: [
        ("-----BEGIN EC PRIVATE KEY-----\nProc-Type: 4,ENCRYPTED\nDEK-Info: AES-128-CBC,00\n\nAAAA\n-----END EC PRIVATE KEY-----\n", SecureShell.Protection.passphrase),
        ("-----BEGIN ENCRYPTED PRIVATE KEY-----\nAAAA\n-----END ENCRYPTED PRIVATE KEY-----\n", .passphrase),
        ("-----BEGIN RSA PRIVATE KEY-----\nAAAA\n-----END RSA PRIVATE KEY-----\n", .noPassphrase),
    ])
    func pemKeysSayWhetherTheyAreEncrypted(text: String, protection: SecureShell.Protection) throws {
        let file = try #require(SecureShell.privateKey(named: "id_example", text: text))
        #expect(file.protection == protection)
        #expect(file.publicKey == nil)
    }

    @Test(arguments: [
        "ssh-ed25519 AAAA user@example.com\n", "Host example.com\n  User user\n", "",
        "-----BEGIN CERTIFICATE-----\nAAAA\n-----END CERTIFICATE-----\n",
    ])
    func filesThatAreNotPrivateKeysAreSkipped(text: String) {
        #expect(SecureShell.privateKey(named: "example", text: text) == nil)
    }

    /// A body that does not parse says nothing about a passphrase.
    @Test func garbledOpenSSHBodyIsNotReadable() throws {
        let file = try #require(SecureShell.privateKey(named: "id_example", text: "-----BEGIN OPENSSH PRIVATE KEY-----\n@@@@\n-----END OPENSSH PRIVATE KEY-----\n"))
        #expect(file.publicKey == nil)
        #expect(file.protection == .notReadable)
    }

    /// The reader stops at the end of the public key: what follows, the
    /// private section, is never read. Here it is replaced by bytes that are
    /// not base64 at all, and the key still reads.
    @Test func theReaderStopsBeforeThePrivateSection() throws {
        var body = Data("openssh-key-v1\0".utf8)
        body.append(blob([Data("none".utf8), Data("none".utf8), Data()]))
        body.append(contentsOf: [0, 0, 0, 1])
        body.append(blob([ed25519]))
        // Padded to whole base64 groups so the cut falls on a group boundary.
        while body.count % 3 != 0 { body.append(0) }
        let text = "-----BEGIN OPENSSH PRIVATE KEY-----\n" + body.base64EncodedString() + "\u{1}\u{2}not base64\n"
        let file = try #require(SecureShell.privateKey(named: "id_example", text: text))
        #expect(file.publicKey?.type == "ssh-ed25519")
        #expect(file.protection == .noPassphrase)
    }

    @Test func authorizedKeysSkipCommentsAndReadPastOptions() {
        let key = ed25519.base64EncodedString()
        let text = """
            # a comment
            command="echo hello there",no-pty ssh-ed25519 \(key) user@example.com

            from="192.0.2.0/24" ssh-ed25519 \(key)
            not a key at all
            """
        #expect(SecureShell.authorizedKeys(in: text).count == 2)
    }

    @Test func gitSigningKeyCanBeWrittenOutInFull() throws {
        let line = "ssh-ed25519 \(ed25519.base64EncodedString())"
        #expect(KeysArea.publicKey(fromSetting: "key::\(line)")?.type == "ssh-ed25519")
        #expect(KeysArea.publicKey(fromSetting: line)?.type == "ssh-ed25519")
        #expect(KeysArea.publicKey(fromSetting: "/nonexistent/key.pub") == nil)
    }

    @Test(arguments: [("true", true), ("YES", true), ("on", true), ("1", true), ("false", false), ("0", false), (nil, false)] as [(String?, Bool)])
    func gitBooleansReadAsGitReadsThem(value: String?, isTrue: Bool) {
        #expect(KeysArea.isTrue(value) == isTrue)
    }
}
