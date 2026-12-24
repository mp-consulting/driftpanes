import Collaboration
import Foundation

/// The people with an account on this Mac.
enum Users {
    static var current: String { trimmed(NSFullUserName()) }

    /// Full names can end in a space, which nobody types.
    private static func trimmed(_ name: String) -> String { name.trimmingCharacters(in: .whitespaces) }

    /// Account name and full name.
    static let all: [(account: String, name: String)] = {
        var users: [(account: String, name: String)] = []
        setpwent()
        defer { endpwent() }
        while let entry = getpwent() {
            let user = entry.pointee, account = String(cString: user.pw_name)
            // Below that are the system's own.
            guard user.pw_uid >= 500, !account.hasPrefix("_"), let gecos = user.pw_gecos else { continue }
            let name = trimmed(String(cString: gecos))
            if !name.isEmpty, !users.contains(where: { $0.account == account }) { users.append((account, name)) }
        }
        return users
    }()

    /// Who can log in on the lock screen, by full name. `nil` without fast user switching: only the current user can then.
    static var logins: [String]? {
        let isOn = CFPreferencesCopyValue("MultipleSessionEnabled" as CFString, kCFPreferencesAnyApplication, kCFPreferencesAnyUser, kCFPreferencesAnyHost) as? Bool
        return isOn == false ? nil : visible
    }

    /// Without the accounts that macOS hides there, such as "nobody".
    private static let visible: [String] = {
        let names = all.filter { CBIdentity(name: $0.account, authority: .local())?.isHidden != true }.map(\.name)
        return Set(names).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }()

    /// Takes either name.
    static func fullName(of entered: String) -> String? {
        let entered = trimmed(entered)
        if entered.isEmpty { return current }
        return all.first { [$0.name, $0.account].contains { $0.localizedCaseInsensitiveCompare(entered) == .orderedSame } }?.name
    }
}
