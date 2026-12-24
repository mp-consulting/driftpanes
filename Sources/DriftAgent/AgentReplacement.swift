import AppKit
import DriftCore
import Security

/// Everyone's agent may run from the same app. When one of them is updated, the others go on with what is no longer there, so they start again.
enum AgentReplacement {
    /// Starts again once another version is in the place of this one, signed by the same developer: whoever may write there could put anything.
    static func watch() async {
        let app = Bundle.main.bundleURL
        guard let version = AgentServer.appVersion else { return }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(10), tolerance: .seconds(5))
            guard let found = AppOnDisk.version(of: app), found != version else { continue }
            // It may still be on its way.
            try? await Task.sleep(for: .seconds(1))
            if await isOurs(app) {
                do { try AppOnDisk.openAfterThisEnds(app) } catch { continue }
                return NSApp.terminate(nil)
            }
            // Not ours, or not all there yet. Checking reads the whole app, so not again at once.
            try? await Task.sleep(for: .seconds(60), tolerance: .seconds(20))
        }
    }

    /// Whether it's signed the way this one asks of its own updates.
    @concurrent private nonisolated static func isOurs(_ app: URL) async -> Bool {
        var me: SecCode?, myself: SecStaticCode?, requirement: SecRequirement?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me, SecCodeCopyStaticCode(me, [], &myself) == errSecSuccess, let myself,
              SecCodeCopyDesignatedRequirement(myself, [], &requirement) == errSecSuccess, let requirement else { return false }
        return AppOnDisk.satisfies(app, requirement, flags: SecCSFlags(rawValue: kSecCSCheckNestedCode))
    }
}
