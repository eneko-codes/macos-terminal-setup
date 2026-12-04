import Foundation
import TerminalKit

/// The login keychain's lock and file, and every password the login and
/// System keychains hold, by name and attributes. No password is read.
enum KeychainArea {
    @available(macOS, deprecated: 10.10)
    static func report() -> Report {
        Report(
            area: "keychain",
            sections: [
                Section(title: "Login keychain", rows: lockRows()),
                Section(title: "Passwords", table: passwordTable(Keychain.passwords)),
            ])
    }

    @available(macOS, deprecated: 10.10)
    private static func lockRows() -> [Row] {
        guard let lock = Keychain.loginLock else { return [Row("State", "not readable")] }
        var rows = [
            Row("State", lock.isUnlocked ? "unlocked" : "locked"),
            Row("File", Keychain.loginKeychainPath.map(KeysArea.shown) ?? "not readable"),
        ]
        if let settings = lock.settings {
            rows.append(Row("Locks after idle", settings.idleTimeout.map { Format.duration(TimeInterval($0)) } ?? "never"))
            rows.append(Row("Locks on sleep", settings.locksOnSleep ? "yes" : "no"))
        } else {
            rows.append(Row("Lock settings", "not readable"))
        }
        return rows
    }

    static func passwordTable(_ passwords: [Keychain.Password]?) -> Table {
        guard let passwords else { return Table(["Name"], [], empty: "not readable") }
        let rows = passwords.map { [$0.name, $0.kind, $0.account, $0.place, $0.keychain, day($0.created), day($0.modified)] }
        return Table(["Name", "Kind", "Account", "Where", "Keychain", "Created", "Modified"], rows, empty: "none")
    }

    private static func day(_ date: Date?) -> String { date.map { Format.day($0) } ?? "unknown" }
}
