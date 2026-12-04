import Foundation
import TerminalKit

/// The private keys this account has and how it authenticates: the tokens
/// present and the keys they hold (the Secure Enclave, smart cards), the
/// keychains' keys, SSH's agent, key files and known hosts, how git signs, and
/// how sudo authenticates. No secret is read. Passwords are in KeychainArea,
/// certificates in CertificatesArea.
enum KeysArea {
    @available(macOS, deprecated: 10.10)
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
                Section(title: "Tokens", rows: [Row("Present", Keychain.tokens.joined(separator: ", ").nonEmpty ?? "none")]),
                Section(title: "Token keys", table: tokenTable(tokenKeys, keyFiles: keyFiles)),
                Section(title: "Keychain keys", table: keyTable(Keychain.keys)),
                Section(title: "SSH", rows: secureShellRows()),
                Section(title: "SSH key files", table: keyFileTable(keyFiles, tokenKey: tokenKey)),
                Section(title: "SSH known hosts", table: knownHostTable(SecureShell.knownHosts)),
                Section(title: "Git signing", rows: gitRows(tokenKey: tokenKey)),
                Section(title: "sudo", rows: sudoRows()),
            ])
    }

    // MARK: Tokens

    /// Keys a CryptoTokenKit token holds, with the SSH key file that is a
    /// handle to each, matched by curve point.
    private static func tokenTable(_ keys: [Keychain.TokenKey]?, keyFiles: [SecureShell.PrivateKeyFile]) -> Table {
        guard let keys else { return Table(["Label"], [], empty: "not readable") }
        let rows = keys.map { key -> [String] in
            let handle = keyFiles.first { key.publicKey != nil && $0.publicKey?.curvePoint == key.publicKey }
            return [key.label, key.type, key.uses, key.token, handle.map { "~/.ssh/\($0.name)" } ?? "none"]
        }
        return Table(["Label", "Type", "Uses", "Token", "SSH handle"], rows)
    }

    // MARK: SSH

    private static func secureShellRows() -> [Row] {
        var rows: [Row] = []
        // SSH_AUTH_SOCK names the agent: launchd's, or an app's own socket.
        let socket = ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"].flatMap { $0.isEmpty ? nil : shown($0) }
        rows.append(Row("Agent socket", socket ?? "not set"))
        switch SecureShell.agentKeys {
        case nil: rows.append(Row("Agent", "not answering"))
        case let keys?:
            rows.append(Row("Agent keys", "\(keys.count)"))
            rows += keys.map { Row("Agent key", describe($0)) }
        }
        let authorized = SecureShell.authorizedKeys
        rows.append(Row("Authorized keys", "\(authorized.count)"))
        rows += authorized.map { Row("Authorized key", describe($0)) }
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
            return [
                file.name, file.publicKey?.shortType ?? "PEM", protection, file.permissions ?? "unknown",
                file.modified.map { Format.day($0) } ?? "unknown", file.publicKey?.fingerprint ?? "unknown", file.comment ?? "none",
            ]
        }
        return Table(["File", "Type", "Private key", "Mode", "Modified", "Fingerprint", "Comment"], rows, empty: "none")
    }

    /// "ed25519 SHA256:… comment": a key as one value.
    static func describe(_ key: SecureShell.PublicKey) -> String {
        ([key.shortType, key.fingerprint] + (key.comment.isEmpty ? [] : [key.comment])).joined(separator: " ")
    }

    static func knownHostTable(_ hosts: [SecureShell.KnownHost]) -> Table {
        let rows = hosts.map { host in
            [host.hosts, host.file, host.marker, host.key?.shortType ?? "unreadable", host.key?.fingerprint ?? "unknown"]
        }
        return Table(["Hosts", "File", "Marker", "Type", "Fingerprint"], rows, empty: "none")
    }

    /// The home folder as ~.
    static func shown(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path == home ? "~" : path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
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
            if !key.hasPrefix("key::") { rows.append(Row("Signing key file", shown((key as NSString).expandingTildeInPath))) }
            if let held = tokenKey(publicKey) { rows.append(Row("Held by", "token key \(held.label)")) }
        } else {
            rows.append(Row("Signing key", key))
        }
        // The program git signs with, when not the default (git-config(1)).
        let program = format == "ssh" ? config.value("gpg.ssh.program") : config.value("gpg.\(format).program") ?? config.value("gpg.program")
        rows.append(Row("Signing program", program.map(shown) ?? "default"))
        if format == "ssh" {
            let file = config.value("gpg.ssh.allowedSignersFile").map { ($0 as NSString).expandingTildeInPath }
            rows.append(Row("Allowed signers file", file.map(shown) ?? "not set"))
            if let file {
                let text = try? String(contentsOfFile: file, encoding: .utf8)
                rows.append(Row("Allowed signers", text.map { "\(allowedSigners(in: $0))" } ?? "not readable"))
            }
        }
        rows.append(Row("Credential helper", config.values("credential.helper").filter { !$0.isEmpty }.map(shown).joined(separator: ", ")
            .nonEmpty ?? "none"))
        return rows
    }

    /// ssh-keygen(1)'s ALLOWED SIGNERS format: one principal and key a line,
    /// "#" lines and empty ones skipped.
    static func allowedSigners(in text: String) -> Int {
        text.split(whereSeparator: \.isNewline).filter {
            let line = $0.trimmingCharacters(in: .whitespaces)
            return !line.isEmpty && !line.hasPrefix("#")
        }.count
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

    private static func sudoRows() -> [Row] {
        var rows = [Row("Touch ID", sudoUsesTouchID().map { $0 ? "on" : "off" } ?? "not readable")]
        for path in ["/etc/pam.d/sudo_local", "/etc/pam.d/sudo"] {
            let label = "Auth in \((path as NSString).lastPathComponent)"
            guard FileManager.default.fileExists(atPath: path) else {
                rows.append(Row(label, "no file"))
                continue
            }
            let text = try? String(contentsOfFile: path, encoding: .utf8)
            rows.append(Row(label, text.map { authModules(in: $0).joined(separator: ", ").nonEmpty ?? "none" } ?? "not readable"))
        }
        return rows
    }

    /// The modules of a PAM file's auth lines, in order (pam.conf(5)):
    /// "auth <control> <module> [arguments]", "#" lines skipped. An include
    /// line names another file, not a module.
    static func authModules(in text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 3, fields[0] == "auth" else { return nil }
            return fields[1] == "include" ? "include \(fields[2])" : String(fields[2])
        }
    }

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

    // MARK: Keychain keys

    static func keyTable(_ keys: [Keychain.Key]?) -> Table {
        guard let keys else { return Table(["Name"], [], empty: "not readable") }
        return Table(["Name", "Class", "Type", "Uses", "Keychain"], keys.map { [$0.name, $0.keyClass, $0.type, $0.uses, $0.keychain] }, empty: "none")
    }

}

extension String {
    /// Nil for an empty string, so `?? "none"` can name it.
    var nonEmpty: String? { isEmpty ? nil : self }
}
