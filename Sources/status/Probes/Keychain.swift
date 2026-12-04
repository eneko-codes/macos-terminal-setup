import Foundation
import TerminalKit
import Security

/// Keys, certificates and passwords, through the Security framework. Only
/// attributes are read, never a secret, so macOS shows no prompt.
enum Keychain {
    private static func items(_ query: [CFString: Any]) -> [[String: Any]]? {
        var base = query
        base[kSecMatchLimit] = kSecMatchLimitAll
        base[kSecReturnAttributes] = true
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
                type: keyType(item[kSecAttrKeyType as String] as? String, bits: item[kSecAttrKeySizeInBits as String] as? Int),
                canSign: item[kSecAttrCanSign as String] as? Bool ?? false, publicKey: publicKey)
        }
    }

    /// Elliptic-curve keys by their NIST curve, RSA keys by their size.
    static func keyType(_ type: String?, bits: Int?) -> String {
        let size = bits.map(String.init) ?? "unknown size"
        if type == kSecAttrKeyTypeECSECPrimeRandom as String { return "P-\(size)" }
        if type == kSecAttrKeyTypeRSA as String { return "RSA \(size)" }
        return "\(size) bits"
    }

    // MARK: Keychain files

    struct Counts {
        var passwords = 0
        var certificates = 0
        var keys = 0
    }

    /// What the keychains on the search list hold: the login keychain and
    /// the System keychain. The items iCloud Keychain syncs live in the data
    /// protection keychain, which answers only to an app with an entitlement
    /// a command-line tool cannot have, so they are not counted.
    static var counts: Counts {
        func count(_ itemClass: CFString) -> Int { items([kSecClass: itemClass])?.count ?? 0 }
        return Counts(
            passwords: count(kSecClassGenericPassword) + count(kSecClassInternetPassword),
            certificates: count(kSecClassCertificate), keys: count(kSecClassKey))
    }

    /// Only the expiry is read: a certificate's subject carries a person's name.
    struct Identity {
        var expires: Date?
    }

    /// Certificates that come with their private key: what can sign code,
    /// mail or a TLS handshake as you.
    static var identities: [Identity] {
        var result: CFTypeRef?
        let query: [CFString: Any] = [kSecClass: kSecClassIdentity, kSecMatchLimit: kSecMatchLimitAll, kSecReturnRef: true]
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let references = result as? [AnyObject]
        else { return [] }
        return references.compactMap { reference in
            guard CFGetTypeID(reference) == SecIdentityGetTypeID() else { return nil }
            var certificate: SecCertificate?
            guard SecIdentityCopyCertificate(reference as! SecIdentity, &certificate) == errSecSuccess, let certificate
            else { return nil }
            let keys = [kSecOIDX509V1ValidityNotAfter] as CFArray
            let values = SecCertificateCopyValues(certificate, keys, nil) as? [CFString: [CFString: Any]]
            // The value is seconds since 2001, the reference date of CFAbsoluteTime.
            let notAfter = values?[kSecOIDX509V1ValidityNotAfter]?[kSecPropertyKeyValue] as? Double
            return Identity(expires: notAfter.map(Date.init(timeIntervalSinceReferenceDate:)))
        }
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
