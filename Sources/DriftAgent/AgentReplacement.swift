import AppKit
import Security

/// Everyone's agent may run from the same app. When one of them is updated, the others go on with what is no longer there, so they start again.
enum AgentReplacement {
    /// Whether another version is in the place of this one, signed by the same developer: whoever may write there could put anything.
    static func isThere(at app: URL = Bundle.main.bundleURL, running version: String? = AgentServer.appVersion) -> Bool {
        guard let version, let info = NSDictionary(contentsOf: app.appending(path: "Contents/Info.plist")),
              let found = info["CFBundleShortVersionString"] as? String, found != version else { return false }
        return isOurs(app)
    }

    private static func isOurs(_ app: URL) -> Bool {
        var me: SecCode?, myself: SecStaticCode?, requirement: SecRequirement?, other: SecStaticCode?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me, SecCodeCopyStaticCode(me, [], &myself) == errSecSuccess, let myself,
              SecCodeCopyDesignatedRequirement(myself, [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCreateWithPath(app as CFURL, [], &other) == errSecSuccess, let other else { return false }
        return SecStaticCodeCheckValidity(other, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode), requirement) == errSecSuccess
    }

    /// Opens the app again once this one has ended.
    static func start() {
        let shell = Process()
        shell.executableURL = URL(filePath: "/bin/sh")
        shell.arguments = ["-c", #"while kill -0 "$0" 2>/dev/null; do sleep 0.2; done; open "$1""#, String(getpid()), Bundle.main.bundleURL.path]
        do { try shell.run() } catch { return }
        NSApp.terminate(nil)
    }
}
