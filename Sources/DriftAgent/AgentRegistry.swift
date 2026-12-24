import Darwin
import DriftCore
import Foundation

/// How the agents of the people logged in on this Mac find each other. Each runs in its own login session, because macOS lets no app see or
/// control another one's, and listens on a port of its own. Each writes that port into a file that everyone can read, and the client goes to them
/// directly: no agent gets to see what is meant for another.
struct AgentRegistry {
    private struct Entry: Codable {
        var port: UInt16
        /// 0 once it has ended. The port stays its own.
        var pid: Int32
        /// Process IDs start anew with every start of the Mac.
        var boot: String
        /// Tells the agents apart on the local network, and stays its own like the port. `nil` from the first trial versions.
        var number: Int?
        var shownNumber: Int { number ?? AgentPorts.number(for: port) }
    }

    var directory = URL(filePath: "/Users/Shared")
    var me = getuid()
    /// Who has an account here.
    var accounts: () -> [Users.Account] = { Users.visible }
    /// Of this Mac.
    var name = Host.current().localizedName ?? "Mac"

    private func url(of user: uid_t) -> URL { directory.appending(path: ".driftpanes-agent-\(user).json") }

    /// Only from a file that belongs to that user: anyone can put one there.
    private func entry(of user: uid_t) -> Entry? {
        let file = open(url(of: user).path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { return nil }
        defer { close(file) }
        var info = stat()
        guard fstat(file, &info) == 0, info.st_uid == user, info.st_mode & S_IFMT == S_IFREG, (1...1024).contains(info.st_size) else { return nil }
        var bytes = [UInt8](repeating: 0, count: Int(info.st_size))
        let count = read(file, &bytes, bytes.count)
        guard count > 0, let entry = try? JSONDecoder().decode(Entry.self, from: Data(bytes.prefix(count))), entry.port >= 1024 else { return nil }
        return entry
    }

    private func isRunning(_ entry: Entry) -> Bool {
        // Another user's process can't be signalled, which also says that it's there.
        entry.pid > 0 && entry.boot == Self.boot && (kill(entry.pid, 0) == 0 || errno == EPERM)
    }

    private static let boot: String = {
        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 0 else { return "" }
        var text = [UInt8](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &text, &size, nil, 0) == 0 else { return "" }
        return String(decoding: text.prefix { $0 != 0 }, as: UTF8.self)
    }()

    /// Everyone with an account, for the client.
    var users: [MacUser] {
        accounts().map { account in
            let entry = entry(of: account.id).flatMap { isRunning($0) ? $0 : nil }
            return MacUser(id: account.id, name: account.name, port: entry?.port, service: entry.map { service($0.shownNumber) }, isCurrent: account.id == me)
        }
    }

    private var others: [Entry] { accounts().filter { $0.id != me }.compactMap { entry(of: $0.id) } }

    /// The others' ports, also of those who aren't logged in now: they'll want them back.
    var takenPorts: Set<UInt16> { Set(others.map(\.port)) }

    /// From `first` on, one that nobody else has.
    func freeNumber(from first: Int) -> Int {
        let taken = Set(others.map(\.shownNumber))
        return (first...).first { !taken.contains($0) } ?? first
    }

    /// What an agent is called on the local network.
    func service(_ number: Int) -> String { number == 1 ? name : "\(name) (\(number))" }

    /// When it starts to listen, and when it ends.
    func announce(_ port: UInt16, number: Int, isRunning: Bool = true) throws {
        let entry = Entry(port: port, pid: isRunning ? getpid() : 0, boot: Self.boot, number: number), url = url(of: me)
        try JSONEncoder().encode(entry).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
    }
}
