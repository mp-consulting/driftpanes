import Collaboration
import Foundation

/// The people with an account on this Mac.
enum Users {
    struct Account { var id: uid_t, account: String, name: String }

    static var current: String { trimmed(NSFullUserName()) }

    /// Full names can end in a space, which nobody types.
    private static func trimmed(_ name: String) -> String { name.trimmingCharacters(in: .whitespaces) }

    /// Account name and full name.
    static var all: [Account] { known.all }

    /// Without the accounts that macOS hides on the lock screen, such as "nobody".
    static var visible: [Account] { known.visible }

    /// Read again now and then: accounts come and go while the agent runs, for weeks.
    private static var known: (all: [Account], visible: [Account]) {
        if let read, read.at.duration(to: .now) < .seconds(60) { return (read.all, read.visible) }
        let all = readAll()
        let visible = all.filter { CBIdentity(name: $0.account, authority: .local())?.isHidden != true }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        read = (all, visible, .now)
        return (all, visible)
    }
    private static var read: (all: [Account], visible: [Account], at: ContinuousClock.Instant)?

    private static func readAll() -> [Account] {
        var users: [Account] = []
        setpwent()
        defer { endpwent() }
        while let entry = getpwent() {
            let user = entry.pointee, account = String(cString: user.pw_name)
            // Below that are the system's own.
            guard user.pw_uid >= 500, !account.hasPrefix("_"), let gecos = user.pw_gecos else { continue }
            let name = trimmed(String(cString: gecos))
            if !name.isEmpty, !users.contains(where: { $0.account == account }) { users.append(Account(id: user.pw_uid, account: account, name: name)) }
        }
        return users
    }

    /// Who can log in on the lock screen, by full name. `nil` without fast user switching: only the current user can then.
    static var logins: [String]? {
        let isOn = CFPreferencesCopyValue("MultipleSessionEnabled" as CFString, kCFPreferencesAnyApplication, kCFPreferencesAnyUser, kCFPreferencesAnyHost) as? Bool
        return isOn == false ? nil : Set(visible.map(\.name)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Takes either name.
    static func fullName(of entered: String) -> String? {
        let entered = trimmed(entered)
        if entered.isEmpty { return current }
        return all.first { [$0.name, $0.account].contains { $0.localizedCaseInsensitiveCompare(entered) == .orderedSame } }?.name
    }
}
