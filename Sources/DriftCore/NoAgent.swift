import Foundation

/// What to say when a Mac is there but no agent answers. The agent opens with its user's session, so after a restart there is none until someone logs in.
public enum NoAgent {
    /// Who has that Mac's screen, as far as it could be asked.
    public enum Screen: Equatable, Sendable {
        /// The login window is up: nobody is logged in.
        case nobody
        /// Someone is, though maybe not the one whose agent it is.
        case someone
    }

    /// Prints the owner of the console, which is root while the login window has it.
    public static let question = "exec /usr/bin/stat -f %Su /dev/console"

    /// `nil` if the answer to `question` isn't one.
    public static func screen(answer: String) -> Screen? {
        let owner = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !owner.isEmpty, !owner.contains(where: \.isWhitespace) else { return nil }
        return owner == "root" ? .nobody : .someone
    }

    /// `screen` is `nil` when that Mac couldn't be asked, as without SSH: then it may also be off.
    public static func explanation(name: String, isPaired: Bool, screen: Screen?, reason: String?) -> String {
        switch screen {
        case .nobody:
            "Couldn't connect to \(name): nobody is logged in there. The agent opens once its user has logged in. You can do that in Screen Sharing, if it's turned on there."
        case .someone:
            "Couldn't connect to \(name). Someone is logged in there, but the agent isn't running or its user isn't logged in. "
                + "You can open it or log in with Screen Sharing, if it's turned on there. \(hint(isPaired: isPaired, reason: reason))"
        case nil:
            "Couldn't connect to \(name). Check that it's on and that the agent is running: the agent opens only once its user has logged in, so after a restart there may be none. "
                + "If nobody is logged in, you can do that in Screen Sharing, if it's turned on there. \(hint(isPaired: isPaired, reason: reason))"
        }
    }

    /// For an agent that is there but didn't let this Mac in.
    public static func refusal(name: String, isPaired: Bool, reason: String?) -> String {
        "Couldn't connect to \(name). Check that the agent is running. \(hint(isPaired: isPaired, reason: reason))"
    }

    /// An old pairing code ends a connection much like no agent does.
    private static func hint(isPaired: Bool, reason: String?) -> String {
        (isPaired ? "If this Mac was removed there, edit the connection and enter the new pairing code."
            : "Check the pairing code, too: it changes each time a Mac has paired.") + " (\(reason ?? "connection refused"))"
    }
}
