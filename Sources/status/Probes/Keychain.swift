import Foundation
import TerminalKit
import Security

/// Keys, certificates, passwords and trust settings, through the Security
/// framework. Only attributes are read, never a secret, so macOS shows no
/// prompt.
enum Keychain {
    private static func items(_ query: [CFString: Any], in keychain: SecKeychain? = nil) -> [[String: Any]]? {
        var base = query
        base[kSecMatchLimit] = kSecMatchLimitAll
        base[kSecReturnAttributes] = true
        if let keychain { base[kSecMatchSearchList] = [keychain] as CFArray }
        var result: CFTypeRef?
        switch SecItemCopyMatching(base as CFDictionary, &result) {
        case errSecSuccess: return (result as? [[String: Any]]) ?? []
        case errSecItemNotFound: return []
        default: return nil
        }
    }

    // MARK: Token keys

    struct TokenKey {
        var label: String
        /// The CryptoTokenKit token that holds it: com.apple.setoken is the
        /// Secure Enclave, com.apple.ctkcard the identities sc_auth makes.
        var token: String
        /// "P-256", "RSA 2048": the algorithm from kSecAttrKeyType, the size
        /// from kSecAttrKeySizeInBits.
        var type: String
        var canSign: Bool
        /// The uncompressed curve point, as SSH and X9.63 write it.
        var publicKey: Data?
    }

    /// Private keys held by a CryptoTokenKit token: the identities made with
    /// `sc_auth create-ctk-identity`, and any smart card that is plugged in.
    /// Every process may read this access group; it needs no entitlement.
    static var tokenKeys: [TokenKey]? {
        guard
            let found = items([
                kSecClass: kSecClassKey, kSecAttrAccessGroup: kSecAttrAccessGroupToken,
                kSecAttrKeyClass: kSecAttrKeyClassPrivate, kSecReturnRef: true,
            ])
        else { return nil }
        return found.map { item in
            // Swift cannot check a cast to a CoreFoundation type; the query
            // asked for a reference to a key, so that is what the entry is.
            let publicKey = (item[kSecValueRef as String]).flatMap { reference -> Data? in
                guard CFGetTypeID(reference as CFTypeRef) == SecKeyGetTypeID(),
                    let key = SecKeyCopyPublicKey(reference as! SecKey)
                else { return nil }
                return SecKeyCopyExternalRepresentation(key, nil) as Data?
            }
            return TokenKey(
                label: item[kSecAttrLabel as String] as? String ?? "unnamed",
                token: item[kSecAttrTokenID as String] as? String ?? "unknown token",
                type: keyType(item[kSecAttrKeyType as String].map { "\($0)" }, bits: item[kSecAttrKeySizeInBits as String] as? Int),
                canSign: item[kSecAttrCanSign as String] as? Bool ?? false, publicKey: publicKey)
        }
    }

    /// Elliptic-curve keys by their NIST curve, RSA keys by their size. The
    /// type attribute comes back as a number or as a string, so it is
    /// compared as text: "73", "42".
    static func keyType(_ type: String?, bits: Int?) -> String {
        let size = bits.map(String.init) ?? "unknown size"
        if type == kSecAttrKeyTypeECSECPrimeRandom as String { return "P-\(size)" }
        if type == kSecAttrKeyTypeRSA as String { return "RSA \(size)" }
        return "\(size) bits"
    }

    // MARK: Keychain files

    /// The keychains the items are read from: the login keychain and the
    /// System keychain. The items iCloud Keychain syncs live in the data
    /// protection keychain, which answers only to an app with an entitlement
    /// a command-line tool cannot have. The SecKeychain calls that find the
    /// two files are deprecated with no successor, like the lock settings.
    @available(macOS, deprecated: 10.10)
    static var keychains: [(name: String, keychain: SecKeychain)] {
        [("login", SecPreferencesDomain.user), ("System", .system)].compactMap { name, domain in
            var keychain: SecKeychain?
            guard SecKeychainCopyDomainDefault(domain, &keychain) == errSecSuccess, let keychain else { return nil }
            return (name, keychain)
        }
    }

    struct Password: Equatable {
        var keychain: String
        /// "app" for a generic password; an internet password's protocol.
        var kind: String
        var name: String
        var account: String
        var modified: Date?
    }

    /// Every password item by its attributes: label, account, service or
    /// server. The password itself is never asked for.
    @available(macOS, deprecated: 10.10)
    static var passwords: [Password]? {
        var found: [Password] = []
        for (name, keychain) in keychains {
            guard let generic = items([kSecClass: kSecClassGenericPassword], in: keychain),
                let internet = items([kSecClass: kSecClassInternetPassword], in: keychain)
            else { return nil }
            found += generic.map { password(from: $0, keychain: name, isInternet: false) }
            found += internet.map { password(from: $0, keychain: name, isInternet: true) }
        }
        return found.sorted { ($0.keychain, $0.name.lowercased()) < ($1.keychain, $1.name.lowercased()) }
    }

    static func password(from attributes: [String: Any], keychain: String, isInternet: Bool) -> Password {
        let place = (attributes[(isInternet ? kSecAttrServer : kSecAttrService) as String] as? String) ?? ""
        let label = (attributes[kSecAttrLabel as String] as? String) ?? ""
        // An internet password's protocol is a four-character code, such as
        // "htps"; kSecAttrProtocol's documented values name it.
        let kind = isInternet ? protocolName((attributes[kSecAttrProtocol as String]).map { "\($0)" }) : "app"
        return Password(
            keychain: keychain, kind: kind, name: label.isEmpty ? (place.isEmpty ? "unnamed" : place) : label,
            account: (attributes[kSecAttrAccount as String] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "none",
            modified: attributes[kSecAttrModificationDate as String] as? Date)
    }

    /// The protocols SecItem.h documents for kSecAttrProtocol, by their code.
    static func protocolName(_ code: String?) -> String {
        let names: [CFString: String] = [
            kSecAttrProtocolHTTPS: "https", kSecAttrProtocolHTTP: "http", kSecAttrProtocolSMB: "smb", kSecAttrProtocolAFP: "afp",
            kSecAttrProtocolSSH: "ssh", kSecAttrProtocolFTP: "ftp", kSecAttrProtocolFTPS: "ftps", kSecAttrProtocolIMAP: "imap",
            kSecAttrProtocolIMAPS: "imaps", kSecAttrProtocolPOP3: "pop3", kSecAttrProtocolPOP3S: "pop3s", kSecAttrProtocolSMTP: "smtp",
            kSecAttrProtocolLDAP: "ldap", kSecAttrProtocolLDAPS: "ldaps", kSecAttrProtocolIPP: "ipp", kSecAttrProtocolSOCKS: "socks",
            kSecAttrProtocolHTTPProxy: "http proxy", kSecAttrProtocolHTTPSProxy: "https proxy",
        ]
        guard let code else { return "internet" }
        return names.first { ($0.key as String) == code }?.value ?? "internet"
    }

    struct Certificate: Equatable {
        var keychain: String
        var name: String
        var expires: Date?
    }

    /// Every certificate in the two keychains, by its subject's summary.
    @available(macOS, deprecated: 10.10)
    static var certificates: [Certificate]? {
        var found: [Certificate] = []
        for (name, keychain) in keychains {
            guard let entries = items([kSecClass: kSecClassCertificate, kSecReturnRef: true], in: keychain) else { return nil }
            found += entries.compactMap { entry in
                certificate(entry[kSecValueRef as String]).map { Certificate(keychain: name, name: subject(of: $0), expires: expiry(of: $0)) }
            }
        }
        return found.sorted { ($0.keychain, $0.name.lowercased()) < ($1.keychain, $1.name.lowercased()) }
    }

    struct Key: Equatable {
        var keychain: String
        var name: String
        /// private, public or symmetric.
        var keyClass: String
        var type: String
    }

    /// Every key in the two keychains by its attributes; the key itself is
    /// never asked for.
    @available(macOS, deprecated: 10.10)
    static var keys: [Key]? {
        var found: [Key] = []
        for (name, keychain) in keychains {
            guard let entries = items([kSecClass: kSecClassKey], in: keychain) else { return nil }
            found += entries.map { key(from: $0, keychain: name) }
        }
        return found.sorted { ($0.keychain, $0.name.lowercased()) < ($1.keychain, $1.name.lowercased()) }
    }

    static func key(from attributes: [String: Any], keychain: String) -> Key {
        // Like the type, the class comes back as a number or a string.
        let keyClass = attributes[kSecAttrKeyClass as String].map { "\($0)" }
        let className = [
            kSecAttrKeyClassPrivate as String: "private", kSecAttrKeyClassPublic as String: "public",
            kSecAttrKeyClassSymmetric as String: "symmetric",
        ][keyClass ?? ""] ?? "unknown"
        let label = (attributes[kSecAttrLabel as String] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "unnamed"
        return Key(
            keychain: keychain, name: label, keyClass: className,
            type: keyType(attributes[kSecAttrKeyType as String].map { "\($0)" }, bits: attributes[kSecAttrKeySizeInBits as String] as? Int))
    }

    struct Identity: Equatable {
        var name: String
        var expires: Date?
    }

    /// Certificates that come with their private key: what can sign code,
    /// mail or a TLS handshake as you.
    static var identities: [Identity] {
        var result: CFTypeRef?
        let query: [CFString: Any] = [kSecClass: kSecClassIdentity, kSecMatchLimit: kSecMatchLimitAll, kSecReturnRef: true]
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let references = result as? [AnyObject]
        else { return [] }
        return references.compactMap { reference -> Identity? in
            guard CFGetTypeID(reference) == SecIdentityGetTypeID() else { return nil }
            var certificate: SecCertificate?
            guard SecIdentityCopyCertificate(reference as! SecIdentity, &certificate) == errSecSuccess, let certificate
            else { return nil }
            return Identity(name: subject(of: certificate), expires: expiry(of: certificate))
        }.sorted { $0.name.lowercased() < $1.name.lowercased() }
    }

    /// Swift cannot check a cast to a CoreFoundation type; the type ID can.
    private static func certificate(_ reference: Any?) -> SecCertificate? {
        guard let reference, CFGetTypeID(reference as CFTypeRef) == SecCertificateGetTypeID() else { return nil }
        return (reference as! SecCertificate)
    }

    static func subject(of certificate: SecCertificate) -> String {
        SecCertificateCopySubjectSummary(certificate) as String? ?? "unnamed"
    }

    static func expiry(of certificate: SecCertificate) -> Date? {
        let keys = [kSecOIDX509V1ValidityNotAfter] as CFArray
        let values = SecCertificateCopyValues(certificate, keys, nil) as? [CFString: [CFString: Any]]
        // The value is seconds since 2001, the reference date of CFAbsoluteTime.
        let notAfter = values?[kSecOIDX509V1ValidityNotAfter]?[kSecPropertyKeyValue] as? Double
        return notAfter.map(Date.init(timeIntervalSinceReferenceDate:))
    }

    // MARK: Trust settings

    struct Authority: Equatable {
        var name: String
        /// "user" or "administrator": who set the trust.
        var setBy: String
        var trust: String
        var expires: Date?
    }

    /// Certificates with trust settings of their own (SecTrustSettings.h):
    /// what a user or an administrator decided to trust or distrust, on top
    /// of the roots macOS ships. Nil when the settings cannot be read.
    static var authorities: [Authority]? {
        var found: [Authority] = []
        for (domain, setBy) in [(SecTrustSettingsDomain.user, "user"), (.admin, "administrator")] {
            var array: CFArray?
            switch SecTrustSettingsCopyCertificates(domain, &array) {
            case errSecSuccess: break
            case errSecNoTrustSettings: continue
            default: return nil
            }
            for case let reference in (array as [AnyObject]? ?? []) {
                guard let certificate = certificate(reference) else { continue }
                var settings: CFArray?
                let status = SecTrustSettingsCopyTrustSettings(certificate, domain, &settings)
                let trust = status == errSecSuccess ? describe(trustSettings: settings as? [[String: Any]] ?? []) : "not readable"
                found.append(Authority(name: subject(of: certificate), setBy: setBy, trust: trust, expires: expiry(of: certificate)))
            }
        }
        return found.sorted { $0.name.lowercased() < $1.name.lowercased() }
    }

    /// How many root certificates macOS ships trusted; nil when not readable.
    static var systemRootCount: Int? {
        var array: CFArray?
        return SecTrustSettingsCopyCertificates(.system, &array) == errSecSuccess ? (array as? [AnyObject])?.count : nil
    }

    /// What a certificate's trust settings say, as SecTrustSettings.h
    /// defines them: an empty array is "always trust"; otherwise each usage
    /// constraint has a result (trust as a root, trust a non-root as one,
    /// deny, or neither), trust as a root when it has none, and applies only
    /// to a policy, an app, a policy string or a key usage when it names one.
    static func describe(trustSettings: [[String: Any]]) -> String {
        guard !trustSettings.isEmpty else { return "trusted" }
        let constraints = [kSecTrustSettingsPolicy, kSecTrustSettingsApplication, kSecTrustSettingsPolicyString, kSecTrustSettingsKeyUsage]
        var phrases: [String] = []
        for (word, results) in [("trusted", [SecTrustSettingsResult.trustRoot, .trustAsRoot]), ("distrusted", [.deny])] {
            let matching = trustSettings.filter { entry in
                let result = (entry[kSecTrustSettingsResult as String] as? UInt32).flatMap(SecTrustSettingsResult.init) ?? .trustRoot
                return results.contains(result)
            }
            guard !matching.isEmpty else { continue }
            let everywhere = matching.contains { entry in constraints.allSatisfy { entry[$0 as String] == nil } }
            phrases.append(everywhere ? word : "\(word) for some uses")
        }
        return phrases.isEmpty ? "neither trusted nor distrusted" : phrases.joined(separator: ", ")
    }

    struct Lock {
        var isUnlocked: Bool
        /// Nil when the settings could not be read.
        var settings: Settings?
    }

    struct Settings {
        var locksOnSleep: Bool
        /// Seconds of idle time before it locks; nil when it never does.
        var idleTimeout: Int?
    }

    /// The login keychain's lock. The SecKeychain calls are deprecated with
    /// no successor: file keychains are legacy, and still where macOS keeps
    /// the login keychain.
    @available(macOS, deprecated: 10.10)
    static var loginLock: Lock? {
        var keychain: SecKeychain?
        guard SecKeychainCopyDefault(&keychain) == errSecSuccess, let keychain else { return nil }
        var status: SecKeychainStatus = 0
        guard SecKeychainGetStatus(keychain, &status) == errSecSuccess else { return nil }
        var settings = SecKeychainSettings(
            version: UInt32(SEC_KEYCHAIN_SETTINGS_VERS1), lockOnSleep: false, useLockInterval: false, lockInterval: 0)
        let hasSettings = SecKeychainCopySettings(keychain, &settings) == errSecSuccess
        // "Never" is stored as the largest signed 32-bit interval, not as
        // the absence of one.
        let timeout = settings.lockInterval < UInt32(Int32.max) ? Int(settings.lockInterval) : nil
        return Lock(
            isUnlocked: status & kSecUnlockStateStatus != 0,
            settings: hasSettings ? Settings(locksOnSleep: settings.lockOnSleep.boolValue, idleTimeout: timeout) : nil)
    }
}
