import Foundation
import Security

/// An app in its folder, which may be replaced while it runs.
public enum AppOnDisk {
    /// `CFBundleShortVersionString`, as it is on the disk now.
    public static func version(of app: URL) -> String? {
        NSDictionary(contentsOf: app.appending(path: "Contents/Info.plist"))?["CFBundleShortVersionString"] as? String
    }

    /// Whether everything in it is still as signed, by someone who meets the requirement.
    public static func satisfies(_ url: URL, _ requirement: String, flags: SecCSFlags = []) -> Bool {
        var code: SecStaticCode?, compiled: SecRequirement?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirement as CFString, [], &compiled) == errSecSuccess, let compiled else { return false }
        let checks = flags.union(SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate))
        return SecStaticCodeCheckValidity(code, checks, compiled) == errSecSuccess
    }

    /// What the running app asks of its own updates. Only as long as it's still where it was started from.
    public static var ownRequirement: String? {
        var me: SecCode?, myself: SecStaticCode?, requirement: SecRequirement?, text: CFString?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me, SecCodeCopyStaticCode(me, [], &myself) == errSecSuccess, let myself,
              SecCodeCopyDesignatedRequirement(myself, [], &requirement) == errSecSuccess, let requirement,
              SecRequirementCopyString(requirement, [], &text) == errSecSuccess else { return nil }
        return text as String?
    }

    /// Opens the app once this process has ended, so quit after it. It tries for a while: after a failure nobody may be near to do it by hand.
    public static func openAfterThisEnds(_ app: URL) throws {
        let shell = Process()
        shell.executableURL = URL(filePath: "/bin/sh")
        shell.arguments = ["-c", openScript, "sh", String(ProcessInfo.processInfo.processIdentifier), app.path, "/usr/bin/open", "2"]
        try shell.run()
    }

    /// Takes the process to wait for, the app, what opens it, and the seconds between two tries.
    static let openScript = #"""
    while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
    for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30; do
      "$3" "$2" && exit 0
      sleep "$4"
    done
    exit 1
    """#
}
