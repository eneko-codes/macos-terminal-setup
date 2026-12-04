import CryptoTokenKit
import Foundation
import Security
import TerminalKit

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
        /// What the key may do, from its kSecAttrCan… attributes.
        var uses: String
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
                uses: uses(item), publicKey: publicKey)
        }
    }

    /// The operations SecItem.h's kSecAttrCan… attributes allow, in its order.
    static func uses(_ attributes: [String: Any]) -> String {
        let flags: [(CFString, String)] = [
            (kSecAttrCanSign, "sign"), (kSecAttrCanVerify, "verify"), (kSecAttrCanEncrypt, "encrypt"), (kSecAttrCanDecrypt, "decrypt"),
            (kSecAttrCanDerive, "derive"), (kSecAttrCanWrap, "wrap"), (kSecAttrCanUnwrap, "unwrap"),
        ]
        let allowed = flags.filter { (attributes[$0.0 as String] as? Bool) == true }.map(\.1)
        return allowed.isEmpty ? "none" : allowed.joined(separator: ", ")
    }

    /// The tokens CryptoTokenKit sees now: the Secure Enclave, smart cards
    /// and the identities `sc_auth` makes, by their token identifier.
    static var tokens: [String] { TKTokenWatcher().tokenIDs.sorted() }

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
        /// The item's own description ("Web form password"); else "app" for
        /// a generic password, or an internet password's protocol.
        var kind: String
        var name: String
        var account: String
        /// The service a generic password is for; the server, port and path
        /// of an internet password.
        var place: String
        var created: Date?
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
        func text(_ key: CFString) -> String? { (attributes[key as String] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        var place = text(isInternet ? kSecAttrServer : kSecAttrService) ?? ""
        if isInternet {
            if let port = attributes[kSecAttrPort as String] as? Int, port != 0 { place += ":\(port)" }
            place += text(kSecAttrPath) ?? ""
        }
        // An internet password's protocol is a four-character code, such as
        // "htps"; kSecAttrProtocol's documented values name it.
        let kind = text(kSecAttrDescription) ?? (isInternet ? protocolName((attributes[kSecAttrProtocol as String]).map { "\($0)" }) : "app")
        return Password(
            keychain: keychain, kind: kind, name: text(kSecAttrLabel) ?? (place.isEmpty ? "unnamed" : place),
            account: text(kSecAttrAccount) ?? "none", place: place.isEmpty ? "none" : place,
            created: attributes[kSecAttrCreationDate as String] as? Date, modified: attributes[kSecAttrModificationDate as String] as? Date)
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
        var details: CertificateDetails
    }

    /// What a certificate says about itself, from its X.509 fields (RFC 5280)
    /// as SecCertificateCopyValues gives them.
    struct CertificateDetails: Equatable {
        var name: String
        var issuer: String
        var validFrom: Date?
        var expires: Date?
        /// Its public key: "RSA 2048", "P-256".
        var key: String
        /// Its extended key usages, or "any" when it names none.
        var uses: String
        var emails: [String]
    }

    /// Every certificate in the two keychains, by its subject's summary.
    @available(macOS, deprecated: 10.10)
    static var certificates: [Certificate]? {
        var found: [Certificate] = []
        for (name, keychain) in keychains {
            guard let entries = items([kSecClass: kSecClassCertificate, kSecReturnRef: true], in: keychain) else { return nil }
            found += entries.compactMap { entry in
                certificate(entry[kSecValueRef as String]).map { Certificate(keychain: name, details: details(of: $0)) }
            }
        }
        return found.sorted { ($0.keychain, $0.details.name.lowercased()) < ($1.keychain, $1.details.name.lowercased()) }
    }

    struct Key: Equatable {
        var keychain: String
        var name: String
        /// private, public or symmetric.
        var keyClass: String
        var type: String
        var uses: String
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
            type: keyType(attributes[kSecAttrKeyType as String].map { "\($0)" }, bits: attributes[kSecAttrKeySizeInBits as String] as? Int),
            uses: uses(attributes))
    }

    struct Identity: Equatable {
        var details: CertificateDetails
        /// The token that holds the private key, or "keychain" for a key
        /// kept in a keychain file.
        var heldIn: String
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
            // The private key's attributes say where it lives; the key itself
            // is not used.
            var privateKey: SecKey?
            let token = SecIdentityCopyPrivateKey(reference as! SecIdentity, &privateKey) == errSecSuccess
                ? privateKey.flatMap { SecKeyCopyAttributes($0) as? [String: Any] }?[kSecAttrTokenID as String] as? String : nil
            return Identity(details: details(of: certificate), heldIn: token ?? "keychain")
        }.sorted { $0.details.name.lowercased() < $1.details.name.lowercased() }
    }

    /// Swift cannot check a cast to a CoreFoundation type; the type ID can.
    private static func certificate(_ reference: Any?) -> SecCertificate? {
        guard let reference, CFGetTypeID(reference as CFTypeRef) == SecCertificateGetTypeID() else { return nil }
        return (reference as! SecCertificate)
    }

    static func subject(of certificate: SecCertificate) -> String {
        SecCertificateCopySubjectSummary(certificate) as String? ?? "unnamed"
    }

    static func details(of certificate: SecCertificate) -> CertificateDetails {
        let oids = [kSecOIDX509V1IssuerName, kSecOIDX509V1ValidityNotBefore, kSecOIDX509V1ValidityNotAfter, kSecOIDExtendedKeyUsage]
        let values = SecCertificateCopyValues(certificate, oids as CFArray, nil) as? [String: [String: Any]] ?? [:]
        func value(_ oid: CFString) -> Any? { values[oid as String]?[kSecPropertyKeyValue as String] }
        // Dates are seconds since 2001, the reference date of CFAbsoluteTime.
        func date(_ oid: CFString) -> Date? { (value(oid) as? Double).map(Date.init(timeIntervalSinceReferenceDate:)) }
        let key = SecCertificateCopyKey(certificate).flatMap { SecKeyCopyAttributes($0) as? [String: Any] }
        var emails: CFArray?
        SecCertificateCopyEmailAddresses(certificate, &emails)
        let usages = (value(kSecOIDExtendedKeyUsage) as? [Data])?.map { objectIdentifier($0).map(usageName) ?? "unknown" }
        return CertificateDetails(
            name: subject(of: certificate), issuer: (value(kSecOIDX509V1IssuerName) as? [[String: Any]]).flatMap(name(in:)) ?? "unknown",
            validFrom: date(kSecOIDX509V1ValidityNotBefore), expires: date(kSecOIDX509V1ValidityNotAfter),
            key: key.map { keyType($0[kSecAttrKeyType as String].map { "\($0)" }, bits: $0[kSecAttrKeySizeInBits as String] as? Int) } ?? "unknown",
            // RFC 5280: a certificate without the extension may be used for anything.
            uses: usages.map { $0.joined(separator: ", ") } ?? "any", emails: (emails as? [String]) ?? [])
    }

    /// A distinguished name's most specific part: its common name (2.5.4.3),
    /// else its organisation (2.5.4.10), else its organisational unit.
    static func name(in parts: [[String: Any]]) -> String? {
        for oid in ["2.5.4.3", "2.5.4.10", "2.5.4.11"] {
            if let value = parts.first(where: { $0[kSecPropertyKeyLabel as String] as? String == oid })?[kSecPropertyKeyValue as String] as? String {
                return value
            }
        }
        return nil
    }

    /// An object identifier's content octets as X.690 encodes them: the first
    /// byte holds the first two arcs, each later arc is base 128 with the
    /// high bit set on all but its last byte.
    static func objectIdentifier(_ bytes: Data) -> String? {
        guard let first = bytes.first else { return nil }
        var arcs = [Int(first) / 40, Int(first) % 40]
        var arc = 0
        for byte in bytes.dropFirst() {
            guard arc < Int.max >> 7 else { return nil }
            arc = arc << 7 | Int(byte & 0x7F)
            if byte & 0x80 == 0 {
                arcs.append(arc)
                arc = 0
            }
        }
        // A last byte with the high bit set leaves an arc unfinished.
        guard arc == 0, bytes.last.map({ $0 & 0x80 == 0 }) == true else { return nil }
        return arcs.map(String.init).joined(separator: ".")
    }

    /// The extended key usages RFC 5280 (4.2.1.12) and RFC 4556 (PKINIT)
    /// define, by name; any other by its object identifier.
    static func usageName(_ oid: String) -> String {
        [
            "2.5.29.37.0": "any", "1.3.6.1.5.5.7.3.1": "TLS server", "1.3.6.1.5.5.7.3.2": "TLS client",
            "1.3.6.1.5.5.7.3.3": "code signing", "1.3.6.1.5.5.7.3.4": "email", "1.3.6.1.5.5.7.3.8": "time stamping",
            "1.3.6.1.5.5.7.3.9": "OCSP signing", "1.3.6.1.5.2.3.4": "Kerberos client", "1.3.6.1.5.2.3.5": "Kerberos KDC",
        ][oid] ?? oid
    }

    // MARK: Trust settings

    struct Authority: Equatable {
        var details: CertificateDetails
        /// "user" or "administrator": who set the trust.
        var setBy: String
        /// When the trust setting was last changed.
        var setOn: Date?
        var trust: String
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
                var modified: CFDate?
                let setOn = SecTrustSettingsCopyModificationDate(certificate, domain, &modified) == errSecSuccess ? modified as Date? : nil
                found.append(Authority(details: details(of: certificate), setBy: setBy, setOn: setOn, trust: trust))
            }
        }
        return found.sorted { $0.details.name.lowercased() < $1.details.name.lowercased() }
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
    /// to the policy, policy string (a host name for TLS, an address for
    /// email), app or key usage it names: "trusted for TLS example.com".
    static func describe(trustSettings: [[String: Any]]) -> String {
        guard !trustSettings.isEmpty else { return "trusted" }
        var phrases: [String] = []
        for (word, results) in [("trusted", [SecTrustSettingsResult.trustRoot, .trustAsRoot]), ("distrusted", [.deny])] {
            let scopes = trustSettings.filter { entry in
                let result = (entry[kSecTrustSettingsResult as String] as? UInt32).flatMap(SecTrustSettingsResult.init) ?? .trustRoot
                return results.contains(result)
            }.map(scope)
            guard !scopes.isEmpty else { continue }
            // One constraint with no limit makes the result hold for every use.
            phrases.append(scopes.contains(nil) ? word : "\(word) for \(scopes.compactMap { $0 }.joined(separator: ", "))")
        }
        return phrases.isEmpty ? "neither trusted nor distrusted" : phrases.joined(separator: "; ")
    }

    /// What one usage constraint limits its result to; nil when nothing.
    private static func scope(_ entry: [String: Any]) -> String? {
        var parts: [String] = []
        if let policy = entry[kSecTrustSettingsPolicy as String] { parts.append(policyName(policy)) }
        if let string = entry[kSecTrustSettingsPolicyString as String] as? String { parts.append(string) }
        if entry[kSecTrustSettingsApplication as String] != nil { parts.append("one app") }
        if entry[kSecTrustSettingsKeyUsage as String] != nil { parts.append("some key uses") }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// A trust policy by the name of SecPolicy.h's constant for its OID.
    static func policyName(_ policy: Any) -> String {
        guard CFGetTypeID(policy as CFTypeRef) == SecPolicyGetTypeID(),
            let properties = SecPolicyCopyProperties(policy as! SecPolicy) as? [String: Any],
            let oid = properties[kSecPolicyOid as String] as? String
        else { return "a policy" }
        let names: [CFString: String] = [
            kSecPolicyAppleSSL: "TLS", kSecPolicyAppleSMIME: "email", kSecPolicyAppleEAP: "EAP", kSecPolicyAppleIPsec: "IPsec",
            kSecPolicyAppleCodeSigning: "code signing", kSecPolicyAppleTimeStamping: "time stamping",
            kSecPolicyAppleX509Basic: "X.509", kSecPolicyAppleRevocation: "revocation", kSecPolicyApplePKINITClient: "Kerberos client",
            kSecPolicyApplePKINITServer: "Kerberos KDC", kSecPolicyAppleIDValidation: "Apple ID",
        ]
        return names.first { ($0.key as String) == oid }?.value ?? oid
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

    /// The login keychain's file. Deprecated with no successor, like the lock.
    @available(macOS, deprecated: 10.10)
    static var loginKeychainPath: String? {
        var keychain: SecKeychain?
        guard SecKeychainCopyDefault(&keychain) == errSecSuccess, let keychain else { return nil }
        var length = UInt32(MAXPATHLEN)
        var path = [CChar](repeating: 0, count: Int(length))
        guard SecKeychainGetPath(keychain, &length, &path) == errSecSuccess else { return nil }
        return String(decoding: path.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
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
