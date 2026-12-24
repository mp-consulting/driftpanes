import DriftCore
import Observation
import SwiftUI

/// The other Mac's lock screen, as all its windows show it. There while that Mac is locked.
@Observable
final class RemoteLock {
    let name: String
    var since: Date?
    /// Who to unlock it as. The user of the windows unless changed, and kept between the cards of all windows.
    var user: String {
        // What went wrong was about the other one.
        didSet { if user != oldValue { problem = nil } }
    }
    let defaultUser: String
    /// Everyone who can log in there. Empty if that Mac doesn't say.
    var logins: [String]
    /// The password is on its way.
    private(set) var isUnlocking = false
    /// Those whose own agent runs there, so their windows can be used without unlocking anything.
    var usersWithAgent: Set<String> = []
    private(set) var problem: String?
    /// The agent gives up before that: it may first wait for the screen, then look for the password field for 75 s.
    private static let patience = Duration.seconds(120)
    @ObservationIgnored private let send: (String, String) -> Void
    /// Shows the lock screen in a window here. `false` if that Mac lists no screen.
    @ObservationIgnored private let openScreen: () -> Bool
    @ObservationIgnored private let openWindows: (String) -> Void
    @ObservationIgnored private var timeout: Task<Void, Never>?

    init(name: String, since: Date? = nil, user: String = "", logins: [String] = [], send: @escaping (String, String) -> Void, openScreen: @escaping () -> Bool,
         openWindows: @escaping (String) -> Void = { _ in }) {
        (self.name, self.since, self.send, self.openScreen, self.openWindows) = (name, since, send, openScreen, openWindows)
        self.logins = logins
        (self.user, defaultUser) = (user, user)
    }

    /// For the menu of users, always with the chosen one. `nil` if there is nothing to choose from: then the name is typed.
    var choices: [String]? {
        let missing = [defaultUser, user].filter { !$0.isEmpty && !logins.contains($0) }
        let all = logins + Set(missing).sorted()
        return logins.isEmpty || all.count < 2 ? nil : all
    }

    /// Tries once. A wrong password too often makes macOS wait longer each time.
    var isOtherUser: Bool { !defaultUser.isEmpty && !user.isEmpty && user.localizedCaseInsensitiveCompare(defaultUser) != .orderedSame }

    func unlock(with password: String) {
        guard !password.isEmpty, !isUnlocking else { return }
        isUnlocking = true
        problem = nil
        send(user, password)
        timeout = Task { [weak self] in
            try? await Task.sleep(for: Self.patience)
            guard !Task.isCancelled else { return }
            self?.fail("\(self?.name ?? "") didn't answer.")
        }
    }

    func failed(_ problem: UnlockProblem) {
        switch problem {
        case .stillLocked: fail("Still locked. Check the password.")
        case .notAllowed: fail("The agent needs Screen Recording and full Accessibility access to do that.")
        case .noSuchUser: fail("\(name) has no user \u{201C}\(user)\u{201D}.")
        case .notFound: fail("Couldn't find \(user.isEmpty ? "the user" : user) on the lock screen. Nothing was typed.")
        case .unclear: fail("Someone else on \(name) has nearly the same name, so it wasn't clear whose password field it was. Nothing was typed.")
        case .switchRefused: fail("macOS on \(name) didn't switch to \(user). Nothing was typed.")
        case .otherSession: fail("\(name) shows \(user)'s session now. These windows stay locked.")
        }
    }

    private func fail(_ text: String) {
        timeout?.cancel()
        isUnlocking = false
        problem = text
    }

    func showScreen() {
        problem = openScreen() ? nil : "\(name) lists no screen now. It may be asleep: Unlock wakes it."
    }

    /// Someone else's windows are in their own session, so this one may stay locked.
    var canOpenWindows: Bool { isOtherUser && usersWithAgent.contains(user) }

    func showWindows() { openWindows(user) }

    var sinceText: String? {
        since.map { "Since " + $0.formatted(Calendar.current.isDateInToday($0) ? .dateTime.hour().minute() : .dateTime.weekday(.wide).hour().minute()) }
    }
}

/// Asks for the password of the other Mac.
struct UnlockForm: View {
    @Bindable var lock: RemoteLock
    let openScreen: () -> Void
    @State private var password = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(spacing: 10) {
            Group {
                if let choices = lock.choices {
                    Picker("User on \(lock.name)", selection: $lock.user) {
                        // An agent that doesn't know its own user.
                        if lock.user.isEmpty { Text("Choose a User").tag("") }
                        ForEach(choices, id: \.self) { Text($0).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .fillsWidth()
                    .onChange(of: lock.user) { isFocused = true }
                } else {
                    TextField("User on \(lock.name)", text: $lock.user, prompt: Text("User"))
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { isFocused = true }
                }
            }
            .labelsHidden()
            .disabled(lock.isUnlocking)
            SecureField("Password for \(lock.name)", text: $password, prompt: Text("Password"))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .focused($isFocused)
                .onSubmit(unlock)
                .disabled(lock.isUnlocking)
            Button(action: unlock) {
                HStack(spacing: 6) {
                    if lock.isUnlocking { ProgressView().controlSize(.small) }
                    Text(lock.isUnlocking ? "Unlocking…" : "Unlock")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(password.isEmpty || lock.isUnlocking)
            // Red text this small is hard to read here, so only the sign is red.
            (lock.problem == nil ? Text(detail) : Text("\(Image(systemName: "exclamationmark.triangle.fill")) ").foregroundStyle(.red) + Text(detail))
                .font(.caption)
                .foregroundStyle(lock.problem == nil ? .secondary : .primary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 6) {
                if lock.canOpenWindows {
                    Button("Open \(lock.user)'s Windows", action: lock.showWindows).help("Uses \(lock.user)'s own session, without unlocking \(lock.name)'s screen")
                }
                Button("Show Lock Screen", action: openScreen).help("Opens \(lock.name)'s screen in a window, to unlock it there yourself")
            }
            .buttonStyle(.link)
            .font(.caption)
            .disabled(lock.isUnlocking)
        }
        .controlSize(.large)
        .onChange(of: lock.problem) { if lock.problem != nil { isFocused = true } }
    }

    private var detail: String {
        if let problem = lock.problem { return problem }
        if lock.isUnlocking { return "Looking for the password field on \(lock.name)'s lock screen. This can take a minute." }
        if lock.isOtherUser { return "Opens \(lock.user)'s session on that Mac. These windows belong to \(lock.defaultUser) and may stay locked." }
        return "Typed on \(lock.name)'s lock screen, never saved."
    }

    private func unlock() {
        lock.unlock(with: password)
        password = ""
    }
}

private extension View {
    /// As wide as the fields below it. Before macOS 26 a menu does that by itself.
    @ViewBuilder func fillsWidth() -> some View {
        if #available(macOS 26, *) { buttonSizing(.flexible) } else { frame(maxWidth: .infinity) }
    }
}

/// Lies over a window of a locked Mac.
struct LockCard: View {
    let lock: RemoteLock
    /// For windows too small for more than a button.
    let isCompact: Bool
    let openScreen: () -> Void
    let minimize: () -> Void
    let close: () -> Void
    @State private var isAsking = false

    var body: some View {
        Group {
            if isCompact {
                Button("Unlock…", systemImage: "lock.fill") { isAsking = true }
                    .labelStyle(.titleAndIcon)
                    .fixedSize()
                    .help("\(lock.name) is locked")
                    .popover(isPresented: $isAsking) { UnlockForm(lock: lock, openScreen: openScreen).frame(width: 220).padding(16) }
                    .padding(8)
            } else {
                VStack(spacing: 14) {
                    VStack(spacing: 4) {
                        Image(systemName: "lock.fill").font(.system(size: 24, weight: .medium)).foregroundStyle(.secondary).padding(.bottom, 6).accessibilityHidden(true)
                        Text("\(lock.name) is locked").font(.headline).lineLimit(2)
                        if let since = lock.sinceText { Text(since).font(.callout).foregroundStyle(.secondary) }
                    }
                    .multilineTextAlignment(.center)
                    UnlockForm(lock: lock, openScreen: openScreen)
                    // The remote window's own buttons don't work now.
                    HStack(spacing: 16) {
                        Button("Minimize", action: minimize)
                        Button("Close", action: close).help("Stops showing this window here. It stays open on \(lock.name).")
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
                .padding(20)
                .frame(width: 260)
            }
        }
        .background(.regularMaterial, in: .rect(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(.primary.opacity(0.12)) }
    }
}

/// On the pictures of a locked Mac's windows.
struct LockBadge: View {
    var body: some View {
        Image(systemName: "lock.fill")
            .font(.callout.weight(.semibold))
            .foregroundStyle(.white)
            .padding(7)
            .background(.black.opacity(0.65), in: .circle)
            .padding(8)
            .accessibilityHidden(true)
    }
}
