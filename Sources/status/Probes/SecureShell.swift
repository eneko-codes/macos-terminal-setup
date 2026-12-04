import CryptoKit
import Darwin
import Foundation

/// SSH keys: the files in ~/.ssh and what the agent holds. The formats are
/// OpenSSH's own (PROTOCOL.key, the agent protocol), read directly. A private
/// key file is read only as far as its public part: the private section is
/// never read.
enum SecureShell {
    // MARK: Wire format

    /// Reads SSH's length-prefixed fields from a blob.
    struct Reader {
        private var data: Data
        init(_ data: Data) { self.data = data }

        mutating func integer() -> UInt32? {
            guard data.count >= 4 else { return nil }
            let value = data.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            data = data.dropFirst(4)
            return value
        }

        mutating func field() -> Data? {
            guard let length = integer(), data.count >= Int(length) else { return nil }
            defer { data = data.dropFirst(Int(length)) }
            return Data(data.prefix(Int(length)))
        }

        mutating func string() -> String? { field().map { String(decoding: $0, as: UTF8.self) } }
    }

    struct PublicKey: Equatable {
        /// ssh-ed25519, sk-ecdsa-sha2-nistp256@openssh.com …
        var type: String
        var blob: Data
        /// The free text after the key: usually who or what it is for.
        var comment: String = ""

        /// The form `ssh-keygen -l` and GitHub show.
        var fingerprint: String {
            let digest = Data(SHA256.hash(data: blob)).base64EncodedString()
            return "SHA256:" + digest.trimmingCharacters(in: CharacterSet(charactersIn: "="))
        }

        /// A security-key type: the file is a handle, the private key stays
        /// on the token.
        var isHandle: Bool { type.hasPrefix("sk-") }

        /// The curve point of an ECDSA key, to compare with a token's key.
        var curvePoint: Data? {
            guard type.contains("ecdsa") else { return nil }
            var reader = Reader(blob)
            _ = reader.field()
            _ = reader.field()
            return reader.field()
        }

        var shortType: String {
            type.replacingOccurrences(of: "@openssh.com", with: "").replacingOccurrences(of: "ssh-", with: "")
                .replacingOccurrences(of: "-sha2", with: "")
        }

        /// One line of a .pub file or of authorized_keys: "type base64 comment".
        init?(line: String) {
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard parts.count >= 2, let blob = Data(base64Encoded: String(parts[1])) else { return nil }
            var reader = Reader(blob)
            guard reader.string() == String(parts[0]) else { return nil }
            self.init(type: String(parts[0]), blob: blob, comment: parts.count == 3 ? String(parts[2]) : "")
        }

        init(type: String, blob: Data, comment: String = "") {
            self.type = type
            self.blob = blob
            self.comment = comment
        }
    }

    // MARK: Files

    struct PrivateKeyFile {
        var name: String
        var publicKey: PublicKey?
        var protection: Protection
        /// The comment of the matching .pub file: the private file keeps its
        /// own in the private section, which is not read.
        var comment: String?
        var modified: Date?
        /// Its permission bits in octal, as ssh checks them: "600".
        var permissions: String?
    }

    enum Protection: Equatable {
        case passphrase
        case noPassphrase
        /// The header does not parse, so nothing can be said.
        case notReadable
    }

    /// Reads a key file no further than asked: a line a byte at a time, so
    /// nothing past its end is read, and base64 a character count at a time.
    struct KeyFileReader {
        private var next: (Int) -> Data

        init?(file: URL) {
            guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
            next = { (try? handle.read(upToCount: $0)) ?? Data() }
        }

        init(text: String) {
            var rest = Data(text.utf8)
            next = { count in
                defer { rest.removeFirst(min(count, rest.count)) }
                return Data(rest.prefix(count))
            }
        }

        /// One line without its line ending; nil at the end of the file.
        mutating func line(limit: Int) -> String? {
            var bytes: [UInt8] = []
            var readAny = false
            while bytes.count < limit, let byte = next(1).first {
                readAny = true
                if byte == 0x0A { break }
                bytes.append(byte)
            }
            return readAny ? String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) : nil
        }

        /// Up to `count` bytes.
        mutating func bytes(_ count: Int) -> Data {
            var data = Data()
            while data.count < count {
                let chunk = next(count - data.count)
                guard !chunk.isEmpty else { break }
                data.append(chunk)
            }
            return data
        }

        /// `count` characters of a base64 body, skipping line breaks and
        /// reading nothing past the last; nil when the file ends first. Each
        /// read asks for no more bytes than characters still missing, so it
        /// cannot overshoot.
        mutating func base64(_ count: Int) -> String? {
            var text = ""
            while text.count < count {
                let chunk = next(count - text.count)
                guard !chunk.isEmpty else { return nil }
                text += String(decoding: chunk.filter { $0 != 0x20 && !(0x09...0x0D).contains($0) }, as: UTF8.self)
            }
            return text
        }
    }

    static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")

    /// Every private key file in ~/.ssh, found by content, not by name.
    static var privateKeyFiles: [PrivateKeyFile] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey])) ?? []
        return files.sorted { $0.lastPathComponent < $1.lastPathComponent }.compactMap { file in
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                var reader = KeyFileReader(file: file), let first = reader.line(limit: 64),
                var key = privateKey(named: file.lastPathComponent, header: first, reader: &reader)
            else { return nil }
            let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
            key.modified = attributes?[.modificationDate] as? Date
            key.permissions = (attributes?[.posixPermissions] as? Int).map { String($0, radix: 8) }
            let publicFile = file.appendingPathExtension("pub")
            key.comment = (try? String(contentsOf: publicFile, encoding: .utf8)).flatMap { PublicKey(line: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }?
                .comment
            return key
        }
    }

    static func privateKey(named name: String, text: String) -> PrivateKeyFile? {
        var reader = KeyFileReader(text: text)
        guard let first = reader.line(limit: 64) else { return nil }
        return privateKey(named: name, header: first, reader: &reader)
    }

    /// The public key of a key file, public or private: what git's
    /// user.signingkey may name.
    static func publicKey(atPath path: String) -> PublicKey? {
        // A public key line is a few kilobytes at most; a private key's first
        // line is its BEGIN marker.
        guard var reader = KeyFileReader(file: URL(fileURLWithPath: path)), let first = reader.line(limit: 1 << 14) else { return nil }
        return PublicKey(line: first) ?? privateKey(named: path, header: first, reader: &reader)?.publicKey
    }

    /// A private key file from its first line on; nil when it is not one.
    static func privateKey(named name: String, header first: String, reader: inout KeyFileReader) -> PrivateKeyFile? {
        guard first.hasPrefix("-----BEGIN "), first.contains("PRIVATE KEY-----") else { return nil }
        guard first == "-----BEGIN OPENSSH PRIVATE KEY-----" else {
            // PKCS#8 names its encryption in the BEGIN line. The older PEM form
            // has a "Proc-Type: 4,ENCRYPTED" line right after it, which ten
            // bytes tell apart from an unencrypted body: that body starts with
            // ASN.1 framing, not key material.
            if first.contains("ENCRYPTED") { return PrivateKeyFile(name: name, publicKey: nil, protection: .passphrase) }
            let isProcType = String(decoding: reader.bytes(10), as: UTF8.self) == "Proc-Type:"
            let encrypted = isProcType && reader.line(limit: 64)?.contains("ENCRYPTED") == true
            return PrivateKeyFile(name: name, publicKey: nil, protection: encrypted ? .passphrase : .noPassphrase)
        }
        let unreadable = PrivateKeyFile(name: name, publicKey: nil, protection: .notReadable)
        // PROTOCOL.key: a magic string, then the cipher, the KDF name, its
        // options, the number of keys and the first public key, all before
        // the private section. Their length fields say how far to read; a
        // base64 group may reach two bytes past, into the private section's
        // length, which is not secret.
        let magic = Data("openssh-key-v1\0".utf8)
        var body = ""
        func decoded(_ count: Int) -> Data? {
            let characters = (count + 2) / 3 * 4
            if body.count < characters {
                guard let more = reader.base64(characters - body.count) else { return nil }
                body += more
            }
            return Data(base64Encoded: String(body.prefix(characters)))
        }
        var end = magic.count
        for field in 0..<5 {
            // The number of keys is a bare integer; the other fields carry a length.
            if field == 3 {
                end += 4
                continue
            }
            guard let data = decoded(end + 4), data.count >= end + 4, data.starts(with: magic) else { return unreadable }
            let length = data[end..<end + 4].reduce(0) { $0 << 8 | Int($1) }
            // A public key takes a few hundred bytes; more is not a key file.
            guard length < 1 << 16 else { return unreadable }
            end += 4 + length
        }
        guard let header = decoded(end), header.count >= end else { return unreadable }
        var fields = Reader(header.dropFirst(magic.count))
        guard let cipher = fields.string(), fields.field() != nil, fields.field() != nil, fields.integer() != nil,
            let blob = fields.field()
        else { return unreadable }
        var typeReader = Reader(blob)
        let publicKey = typeReader.string().map { PublicKey(type: $0, blob: blob) }
        return PrivateKeyFile(name: name, publicKey: publicKey, protection: cipher == "none" ? .noPassphrase : .passphrase)
    }

    // MARK: Known hosts

    struct KnownHost: Equatable {
        /// "user" for ~/.ssh/known_hosts, "global" for /etc/ssh/ssh_known_hosts.
        var file: String
        /// "@cert-authority" or "@revoked", or "none".
        var marker: String
        /// The host patterns as written; "hashed" for a hashed name.
        var hosts: String
        var key: PublicKey?
    }

    /// The hosts ssh has keys for, in sshd(8)'s known_hosts format.
    static var knownHosts: [KnownHost] {
        [("user", folder.appendingPathComponent("known_hosts").path), ("global", "/etc/ssh/ssh_known_hosts")].flatMap { name, path in
            knownHosts(in: (try? String(contentsOfFile: path, encoding: .utf8)) ?? "", file: name)
        }
    }

    /// One entry per line: an optional marker, the host patterns, the key
    /// type, the key and a comment; "#" lines and empty ones are skipped.
    static func knownHosts(in text: String, file: String) -> [KnownHost] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            var fields = line.split(whereSeparator: \.isWhitespace).map(String.init)[...]
            guard let first = fields.first, !first.hasPrefix("#") else { return nil }
            let marker = first.hasPrefix("@") ? fields.popFirst()! : "none"
            guard let hosts = fields.popFirst() else { return nil }
            let key = fields.count >= 2 ? PublicKey(line: fields.joined(separator: " ")) : nil
            return KnownHost(file: file, marker: marker, hosts: hosts.hasPrefix("|") ? "hashed" : hosts, key: key)
        }
    }

    /// Keys that may log in to this account over SSH.
    static var authorizedKeys: [PublicKey] {
        authorizedKeys(in: (try? String(contentsOf: folder.appendingPathComponent("authorized_keys"), encoding: .utf8)) ?? "")
    }

    static func authorizedKeys(in text: String) -> [PublicKey] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { return nil }
            // Options may come before the key type, and may hold quoted
            // spaces; the key starts at the first field that parses as one.
            let fields = trimmed.split(separator: " ")
            return fields.indices.lazy.compactMap { PublicKey(line: fields[$0...].joined(separator: " ")) }.first
        }
    }

    // MARK: Agent

    /// The keys the agent would offer right now, or nil when no agent
    /// answers. One request of the agent protocol: message 11 asks for the
    /// identities, message 12 carries them.
    static var agentKeys: [PublicKey]? {
        guard let path = ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"], !path.isEmpty else { return nil }
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        // An agent that closes its end would otherwise end this process with
        // SIGPIPE on write; with this, write fails with EPIPE instead.
        var noSignal: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard path.utf8.count < capacity else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { return nil }

        let request: [UInt8] = [0, 0, 0, 1, 11]
        guard write(descriptor, request, request.count) == request.count else { return nil }
        func receive(_ count: Int) -> Data? {
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while data.count < count {
                let got = read(descriptor, &buffer, min(buffer.count, count - data.count))
                guard got > 0 else { return nil }
                data.append(contentsOf: buffer.prefix(got))
            }
            return data
        }
        guard let header = receive(4) else { return nil }
        let length = header.reduce(0) { $0 << 8 | Int($1) }
        // An agent holds a handful of keys; anything larger is not an answer.
        guard length > 0, length < 1 << 20, let body = receive(length), body.first == 12 else { return nil }
        var reader = Reader(body.dropFirst())
        guard let count = reader.integer() else { return nil }
        var keys: [PublicKey] = []
        for _ in 0..<count {
            guard let blob = reader.field(), let comment = reader.string() else { break }
            var typeReader = Reader(blob)
            keys.append(PublicKey(type: typeReader.string() ?? "unknown", blob: blob, comment: comment))
        }
        return keys
    }
}
