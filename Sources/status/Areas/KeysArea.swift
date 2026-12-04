import Foundation
import TerminalKit

/// The keys and credentials this account has and where each is held: tokens
/// (the Secure Enclave, smart cards), the certificate authorities trusted on
/// top of macOS's own, files in ~/.ssh, the SSH agent, the key git signs
/// with, and the keychains' passwords, certificates, keys and identities, by
/// name; and whether sudo takes Touch ID. No secret is read.
enum KeysArea {
    static func report() -> Report {
        let tokenKeys = Keychain.tokenKeys
        let keyFiles = SecureShell.privateKeyFiles

        /// The token key behind a public key, matched by its curve point,
        /// never by name.
        func tokenKey(behind publicKey: SecureShell.PublicKey?) -> Keychain.TokenKey? {
            guard let point = publicKey?.curvePoint else { return nil }
            return tokenKeys?.first { $0.publicKey == point }
        }

        return Report(
            area: "keys",
            sections: [
                Section(title: "Token keys", table: tokenTable(tokenKeys, keyFiles: keyFiles)),
                Section(title: "Certificate authorities", table: authorityTable(Keychain.authorities)),
                Section(title: "SSH", rows: secureShellRows()),
                Section(title: "SSH key files", table: keyFileTable(keyFiles, tokenKey: tokenKey)),
                Section(title: "Git", rows: gitRows(tokenKey: tokenKey)),
                Section(title: "Keychain", rows: keychainRows()),
                Section(title: "Passwords", table: passwordTable(Keychain.passwords)),
                Section(title: "Certificates", table: certificateTable(Keychain.certificates)),
                Section(title: "Keys", table: keyTable(Keychain.keys)),
                Section(title: "Identities", table: identityTable(Keychain.identities)),
                Section(title: "sudo", rows: [Row("Touch ID", sudoUsesTouchID().map { $0 ? "on" : "off" } ?? "not readable")]),
            ])
    }

    // MARK: Tokens

    /// Keys a CryptoTokenKit token holds, with the SSH key file that is a
    /// handle to each, matched by curve point.
    private static func tokenTable(_ keys: [Keychain.TokenKey]?, keyFiles: [SecureShell.PrivateKeyFile]) -> Table {
        guard let keys else { return Table(["Label"], [], empty: "not readable") }
        let rows = keys.map { key -> [String] in
            let handle = keyFiles.first { key.publicKey != nil && $0.publicKey?.curvePoint == key.publicKey }
            return [key.label, key.type, key.canSign ? "yes" : "no", key.token, handle.map { "~/.ssh/\($0.name)" } ?? "none"]
        }
        return Table(["Label", "Type", "Signs", "Token", "SSH handle"], rows)
    }

    // MARK: SSH

    private static func secureShellRows() -> [Row] {
        var rows: [Row] = []
        switch SecureShell.agentKeys {
        case nil: rows.append(Row("Agent", "not answering"))
        case let keys?:
            rows.append(Row("Agent keys", "\(keys.count)"))
            rows += keys.map { Row("Agent key", "\($0.shortType) \($0.fingerprint)") }
        }
        let authorized = SecureShell.authorizedKeys
        rows.append(Row("Authorized keys", "\(authorized.count)"))
        rows += authorized.map { Row("Authorized key", "\($0.shortType) \($0.fingerprint)") }
        return rows
    }

    private static func keyFileTable(
        _ keyFiles: [SecureShell.PrivateKeyFile], tokenKey: (SecureShell.PublicKey?) -> Keychain.TokenKey?
    ) -> Table {
        let rows = keyFiles.map { file -> [String] in
            let protection: String
            if file.publicKey?.isHandle == true {
                protection = tokenKey(file.publicKey).map { "token key \($0.label)" } ?? "security key"
            } else {
                switch file.protection {
                case .passphrase: protection = "passphrase"
                case .noPassphrase: protection = "no passphrase"
                case .notReadable: protection = "not readable"
                }
            }
            return [file.name, file.publicKey?.shortType ?? "PEM", protection, file.publicKey?.fingerprint ?? "unknown"]
        }
        return Table(["File", "Type", "Private key", "Fingerprint"], rows)
    }

    // MARK: Git

    /// Who commits are made as and the key they are signed with, from git's
    /// global configuration files.
    private static func gitRows(tokenKey: (SecureShell.PublicKey?) -> Keychain.TokenKey?) -> [Row] {
        let config = GitConfig.global
        var rows = [
            Row("Name", config.value("user.name") ?? "not set"),
            Row("Email", config.value("user.email") ?? "not set"),
        ]
        guard let key = config.value("user.signingkey"), !key.isEmpty else { return rows + [Row("Signing key", "none set")] }
        let format = config.value("gpg.format") ?? "openpgp"
        rows.append(Row("Commits", isTrue(config.value("commit.gpgsign")) ? "signed" : "signed on request"))
        rows.append(Row("Tags", isTrue(config.value("tag.gpgsign")) ? "signed" : "signed on request"))
        rows.append(Row("Signing format", format))
        if format == "ssh", let publicKey = publicKey(fromSetting: key) {
            rows.append(Row("Signing key", publicKey.shortType))
            rows.append(Row("Fingerprint", publicKey.fingerprint))
            if let held = tokenKey(publicKey) { rows.append(Row("Held by", "token key \(held.label)")) }
        } else {
            rows.append(Row("Signing key", key))
        }
        return rows
    }

    /// git's booleans: true, yes, on and 1, in any case.
    static func isTrue(_ value: String?) -> Bool {
        ["true", "yes", "on", "1"].contains(value?.lowercased() ?? "")
    }

    /// user.signingkey for SSH is a key written out ("key::ssh-…" or the bare
    /// line) or a path to a public or private key file.
    static func publicKey(fromSetting setting: String) -> SecureShell.PublicKey? {
        let literal = setting.hasPrefix("key::") ? String(setting.dropFirst(5)) : setting
        if let key = SecureShell.PublicKey(line: literal) { return key }
        return SecureShell.publicKey(atPath: (setting as NSString).expandingTildeInPath)
    }

    // MARK: sudo

    /// A pam_tid line in sudo's PAM file (pam.conf(5)). Since macOS 14 it
    /// belongs in sudo_local, which updates keep; /etc/pam.d/sudo is
    /// replaced by them. A missing file has no such line; nil when a file
    /// that exists cannot be read and none of the others has one.
    static func sudoUsesTouchID(files: [String] = ["/etc/pam.d/sudo_local", "/etc/pam.d/sudo"]) -> Bool? {
        var unreadable = false
        for path in files where FileManager.default.fileExists(atPath: path) {
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
                unreadable = true
                continue
            }
            let loadsTouchID = text.split(whereSeparator: \.isNewline).contains { line in
                let fields = line.split(whereSeparator: \.isWhitespace)
                return fields.count >= 3 && fields[0] == "auth" && fields[2] == "pam_tid.so"
            }
            if loadsTouchID { return true }
        }
        return unreadable ? nil : false
    }

    // MARK: Keychain

    @available(macOS, deprecated: 10.10)
    private static func keychainRows() -> [Row] {
        var rows: [Row] = []
        if let lock = Keychain.loginLock {
            rows.append(Row("Login keychain", lock.isUnlocked ? "unlocked" : "locked"))
            if let settings = lock.settings {
                rows.append(Row("Locks after idle", settings.idleTimeout.map { Format.duration(TimeInterval($0)) } ?? "never"))
                rows.append(Row("Locks on sleep", settings.locksOnSleep ? "yes" : "no"))
            } else {
                rows.append(Row("Lock settings", "not readable"))
            }
        }
        rows.append(Row("System roots", Keychain.systemRootCount.map { "\($0) trusted by macOS" } ?? "not readable"))
        return rows
    }

    private static func expiry(_ date: Date?) -> String { date.map { Format.day($0) } ?? "unknown" }

    /// Certificates trusted or distrusted by a user or an administrator, on
    /// top of the roots macOS ships.
    static func authorityTable(_ authorities: [Keychain.Authority]?) -> Table {
        guard let authorities else { return Table(["Certificate"], [], empty: "not readable") }
        let rows = authorities.map { [$0.setBy, $0.trust, expiry($0.expires), $0.name] }
        return Table(["Set by", "Trust", "Expires", "Certificate"], rows, empty: "none set")
    }

    static func passwordTable(_ passwords: [Keychain.Password]?) -> Table {
        guard let passwords else { return Table(["Name"], [], empty: "not readable") }
        let rows = passwords.map { [$0.keychain, $0.kind, $0.modified.map { Format.day($0) } ?? "unknown", $0.account, $0.name] }
        return Table(["Keychain", "Kind", "Modified", "Account", "Name"], rows, empty: "none")
    }

    static func certificateTable(_ certificates: [Keychain.Certificate]?) -> Table {
        guard let certificates else { return Table(["Name"], [], empty: "not readable") }
        return Table(["Keychain", "Expires", "Name"], certificates.map { [$0.keychain, expiry($0.expires), $0.name] }, empty: "none")
    }

    static func keyTable(_ keys: [Keychain.Key]?) -> Table {
        guard let keys else { return Table(["Name"], [], empty: "not readable") }
        return Table(["Keychain", "Class", "Type", "Name"], keys.map { [$0.keychain, $0.keyClass, $0.type, $0.name] }, empty: "none")
    }

    /// Certificates whose private key this account holds, in a keychain or
    /// a token.
    static func identityTable(_ identities: [Keychain.Identity]) -> Table {
        Table(["Expires", "Name"], identities.map { [expiry($0.expires), $0.name] }, empty: "none")
    }
}
