import AppKit
import DriftCore

/// Passes macOS's own password prompts on to the client, while it shows a window of this Mac. Never logs what is in them.
final class PromptWatcher {
    private let peer: PeerConnection
    private let system: AgentSystem
    private let windows: FloatedWindows
    private let note: (ActivityEvent.Kind, String) -> Void
    private var loop: Task<Void, Never>?
    private var sent: SystemPrompt?
    private var firstSeen: (id: UInt32, at: ContinuousClock.Instant)?
    private var answeredAt: ContinuousClock.Instant?

    init(peer: PeerConnection, system: AgentSystem, windows: FloatedWindows, note: @escaping (ActivityEvent.Kind, String) -> Void) {
        (self.peer, self.system, self.windows, self.note) = (peer, system, windows, note)
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.look()
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
    }

    func end() { loop?.cancel() }

    /// The prompt's process and window. Not on the lock screen, and only for someone who uses this Mac right now.
    private var current: (pid: pid_t, id: UInt32)? {
        guard !windows.isEmpty, let pid = system.promptAgent() else { return nil }
        let state = system.state()
        guard state.canControl, !state.isLocked else { return nil }
        return system.onScreen().first { $0.pid == pid && $0.alpha > 0 && WindowRules.isListable($0.frame.size) }.map { (pid, $0.id) }
    }

    private func look() async {
        guard let (pid, id) = current else { return show(nil) }
        if firstSeen?.id != id { (firstSeen, answeredAt) = ((id, .now), nil) }
        var prompt = SystemPrompt(id: id, elements: await system.readPrompt(pid))
        guard !Task.isCancelled else { return }
        // Its contents come a little later than its window. In a session that isn't on the screen they never do.
        guard prompt.isReadable || firstSeen.map({ $0.at.duration(to: .now) > .seconds(2) }) == true else { return }
        prompt.refusals = sent?.id == id ? sent?.refusals ?? 0 : 0
        if let answeredAt, answeredAt.duration(to: .now) > system.promptPatience {
            self.answeredAt = nil
            prompt.refusals += 1
        }
        show(prompt)
    }

    private func show(_ prompt: SystemPrompt?) {
        if prompt == nil { (firstSeen, answeredAt) = (nil, nil) }
        guard prompt != sent else { return }
        sent = prompt
        peer.send(.systemPrompt(prompt))
    }

    func answer(_ id: UInt32, values: [String], button: Int) async {
        guard let sent, sent.id == id, sent.takes(values, button: button), let current, current.id == id else { return }
        note(.screen, sent.agrees(button) ? "Answered a prompt of macOS" : "Declined a prompt of macOS")
        _ = await system.answerPrompt(current.pid, sent, values, button)
        // If it's still there after a while, it wasn't accepted.
        answeredAt = .now
    }
}

/// macOS's password prompts, read and filled in through Accessibility.
nonisolated enum SystemPrompts {
    /// Any app can call itself that, but none can be in this folder.
    static var pid: pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.SecurityAgent")
            .first { !$0.isTerminated && $0.bundleURL?.resolvingSymlinksInPath().path.hasPrefix("/System/Library/") == true }?.processIdentifier
    }

    @concurrent static func read(pid: pid_t) async -> [SystemPrompt.Element] { elements(of: pid).map(\.0) }

    /// False if it isn't the same prompt any more. Then nothing is filled in.
    @concurrent static func answer(pid: pid_t, prompt: SystemPrompt, values: [String], button: Int) async -> Bool {
        let all = elements(of: pid)
        guard SystemPrompt(id: prompt.id, elements: all.map(\.0)).asksTheSame(as: prompt), prompt.takes(values, button: button) else { return false }
        let fields = all.compactMap { element -> (SystemPrompt.Field, AXUIElement)? in if case .field(let field) = element.0 { (field, element.1) } else { nil } }
        let buttons = all.filter { if case .button = $0.0 { true } else { false } }
        for ((field, element), value) in zip(fields, values) where field.isSecret || field.value != value {
            guard AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, value as CFString) == .success else { return false }
        }
        return AXUIElementPerformAction(buttons[button].1, kAXPressAction as CFString) == .success
    }

    private static func elements(of pid: pid_t) -> [(SystemPrompt.Element, AXUIElement)] {
        let windows = Accessibility.elements(kAXWindowsAttribute, of: Accessibility.app(pid))
        guard let window = windows.first(where: { string(kAXRoleAttribute, of: $0) == kAXWindowRole }) else { return [] }
        let marked = (Accessibility.value(kAXDefaultButtonAttribute, of: window), Accessibility.value(kAXCancelButtonAttribute, of: window))
        var left = 200
        let all = elements(in: window, marked: marked, depth: 0, left: &left)
        // The round one for help has only a description. In other prompts all of them do.
        let titled = all.filter { if case .button = $0.0 { hasTitle($0.1) } else { true } }
        return titled.contains { if case .button = $0.0 { true } else { false } } ? titled : all
    }

    private static func elements(in parent: AXUIElement, marked: (default: CFTypeRef?, cancel: CFTypeRef?), depth: Int, left: inout Int) -> [(SystemPrompt.Element, AXUIElement)] {
        guard depth < 12 else { return [] }
        var found: [(SystemPrompt.Element, AXUIElement)] = []
        for element in Accessibility.elements(kAXChildrenAttribute, of: parent) {
            guard left > 0 else { break }
            left -= 1
            switch string(kAXRoleAttribute, of: element) {
            case kAXStaticTextRole: found.append((.text(string(kAXValueAttribute, of: element) ?? ""), element))
            case kAXTextFieldRole:
                let isSecret = string(kAXSubroleAttribute, of: element) == kAXSecureTextFieldSubrole
                let name = [kAXPlaceholderValueAttribute, kAXDescriptionAttribute, kAXTitleAttribute].lazy.compactMap { string($0, of: element) }.first { !$0.isEmpty }
                // What is in a secret one is never even read.
                found.append((.field(.init(name: name ?? (isSecret ? "Password" : ""), value: isSecret ? "" : string(kAXValueAttribute, of: element) ?? "", isSecret: isSecret)), element))
            case kAXButtonRole:
                // Those of the window have no name.
                guard let name = [kAXTitleAttribute, kAXDescriptionAttribute].lazy.compactMap({ string($0, of: element) }).first(where: { !$0.isEmpty }) else { continue }
                found.append((.button(name, isDefault: marked.default.map { CFEqual($0, element) } ?? false, isCancel: marked.cancel.map { CFEqual($0, element) } ?? false), element))
            default: found += elements(in: element, marked: marked, depth: depth + 1, left: &left)
            }
        }
        return found
    }

    private static func hasTitle(_ element: AXUIElement) -> Bool { string(kAXTitleAttribute, of: element)?.isEmpty == false }
    private static func string(_ name: String, of element: AXUIElement) -> String? { Accessibility.value(name, of: element) as? String }
}
