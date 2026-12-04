import Foundation
import TerminalKit

/// Whom this Mac trusts and who it can be: the roots macOS ships, the
/// certificate authorities a user or an administrator set trust for, the
/// certificates in the login and System keychains, and the identities, the
/// certificates whose private key this account holds.
enum CertificatesArea {
    @available(macOS, deprecated: 10.10)
    static func report() -> Report {
        Report(
            area: "certificates",
            sections: [
                Section(title: "Trust", rows: [
                    Row("System roots", Keychain.systemRootCount.map { "\($0) trusted by macOS" } ?? "not readable")
                ]),
                Section(title: "Certificate authorities", table: authorityTable(Keychain.authorities)),
                Section(title: "Certificates", table: certificateTable(Keychain.certificates)),
                Section(title: "Identities", table: identityTable(Keychain.identities)),
            ])
    }

    /// Certificates trusted or distrusted by a user or an administrator, on
    /// top of the roots macOS ships.
    static func authorityTable(_ authorities: [Keychain.Authority]?) -> Table {
        guard let authorities else { return Table(["Certificate"], [], empty: "not readable") }
        let rows = authorities.map {
            [$0.details.name, $0.trust, $0.setBy, day($0.setOn), $0.details.issuer, day($0.details.expires)]
        }
        return Table(["Certificate", "Trust", "Set by", "Set on", "Issuer", "Expires"], rows, empty: "none set")
    }

    static func certificateTable(_ certificates: [Keychain.Certificate]?) -> Table {
        guard let certificates else { return Table(["Name"], [], empty: "not readable") }
        let rows = certificates.map {
            [$0.details.name, $0.details.issuer, $0.details.uses, $0.details.key, $0.keychain, day($0.details.validFrom), day($0.details.expires)]
        }
        return Table(["Name", "Issuer", "Uses", "Key", "Keychain", "Valid from", "Expires"], rows, empty: "none")
    }

    /// Certificates whose private key this account holds, in a keychain or
    /// a token.
    static func identityTable(_ identities: [Keychain.Identity]) -> Table {
        let rows = identities.map {
            [
                $0.details.name, $0.details.emails.joined(separator: ", ").nonEmpty ?? "none", $0.details.issuer, $0.details.uses,
                $0.details.key, $0.heldIn, day($0.details.expires),
            ]
        }
        return Table(["Name", "Email", "Issuer", "Uses", "Key", "Held in", "Expires"], rows, empty: "none")
    }

    private static func day(_ date: Date?) -> String { date.map { Format.day($0) } ?? "unknown" }
}
