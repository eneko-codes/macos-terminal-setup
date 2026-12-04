import Foundation
import Security

/// Who signed a program, from its code signature, through the Security
/// framework rather than the text `codesign -dv` prints. Each kind is a code
/// signing requirement the signature must satisfy, never a certificate's
/// name, which anyone can give a certificate of their own.
enum Signing {
    enum Signer: Equatable {
        case apple
        case appStore
        /// Developer ID: the name and team of whoever Apple vouched for.
        case developer(String)
        case adHoc
        case unsigned
        /// Signed, but by a certificate outside the three Apple chains.
        case other(String)
        /// A signature that does not verify: changed after signing, or broken.
        case invalid
        case unreadable

        /// The group a signer falls in, for listing many programs at once.
        var kind: String {
            switch self {
            case .apple: "Apple"
            case .appStore: "App Store"
            case .developer: "Developer ID"
            case .adHoc: "Ad-hoc signature"
            case .unsigned: "Unsigned"
            case .other: "Other certificate"
            case .invalid: "Signature not valid"
            case .unreadable: "Signature not readable"
            }
        }

        /// Who vouches for it, in a table's few words: the certificate's
        /// name for a Developer ID or another certificate, else the kind.
        var signedBy: String {
            switch self {
            case .developer(let name), .other(let name): name
            default: kind
            }
        }

        static let kinds = [
            "Apple", "App Store", "Developer ID", "Other certificate", "Ad-hoc signature", "Unsigned", "Signature not valid",
            "Signature not readable",
        ]
    }

    /// The requirements TN3127 ("Inside Code Signing: Requirements") gives:
    /// Apple's own code; the App Store's signing certificates, the Mac one
    /// (OID 1.2.840.113635.100.6.1.9) and the iPhone one (…6.1.3) that signs
    /// the iPhone and iPad apps the App Store installs on a Mac, as Apple's
    /// own designated requirement for those apps checks; and a Developer ID
    /// Application certificate issued by the Developer ID CA. The OIDs mean
    /// something only under `anchor apple generic`, which each one checks.
    private static let requirements: [(kind: String, text: String)] = [
        ("apple", "anchor apple"),
        ("appStore", "anchor apple generic and (certificate leaf[field.1.2.840.113635.100.6.1.9] or certificate leaf[field.1.2.840.113635.100.6.1.3])"),
        ("developer", "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.1.13]"),
    ]

    private static func requirement(_ text: String) -> SecRequirement? {
        var requirement: SecRequirement?
        return SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess ? requirement : nil
    }

    static func signer(of path: String) -> Signer {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess, let code
        else { return .unreadable }
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
            let values = information as? [String: Any]
        else { return .unreadable }
        guard values[kSecCodeInfoIdentifier as String] != nil else { return .unsigned }
        // The signature and its certificate chain; not every page and
        // resource, which is Gatekeeper's slow check and says nothing more
        // about who signed it.
        let flags = SecCSFlags(rawValue: kSecCSBasicValidateOnly)
        guard SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess else { return .invalid }
        // The flags word of an ad-hoc signature has bit 0x2 (kSecCodeSignatureAdhoc).
        if let flags = values[kSecCodeInfoFlags as String] as? UInt32, flags & 0x2 != 0 { return .adHoc }
        func satisfies(_ text: String) -> Bool {
            requirement(text).map { SecStaticCodeCheckValidity(code, flags, $0) == errSecSuccess } ?? false
        }
        let leafName = (values[kSecCodeInfoCertificates as String] as? [SecCertificate])?.first
            .flatMap { SecCertificateCopySubjectSummary($0) as String? } ?? "unknown certificate"
        if satisfies(requirements[0].text) { return .apple }
        if satisfies(requirements[1].text) { return .appStore }
        if satisfies(requirements[2].text) {
            let prefix = "Developer ID Application: "
            return .developer(leafName.hasPrefix(prefix) ? String(leafName.dropFirst(prefix.count)) : leafName)
        }
        return .other(leafName)
    }
}

/// Settings stored with CFPreferences, read through it: it answers from
/// cfprefsd, which the plist files on disk can lag behind.
enum Preferences {
    static func value(_ key: String, in domain: String, anyUser: Bool = false, currentHost: Bool = false) -> Any? {
        CFPreferencesCopyValue(
            key as CFString, domain as CFString, anyUser ? kCFPreferencesAnyUser : kCFPreferencesCurrentUser,
            currentHost ? kCFPreferencesCurrentHost : kCFPreferencesAnyHost)
    }
}
