import DriftCore
import Testing

struct NoAgentTests {
    @Test func theLoginWindowOwnsTheConsoleAsRoot() {
        #expect(NoAgent.screen(answer: "root\n") == .nobody)
        #expect(NoAgent.screen(answer: "mickael\n") == .someone)
        // A banner of the host's, or nothing at all, says nothing.
        #expect(NoAgent.screen(answer: "") == nil && NoAgent.screen(answer: "Welcome to the office\nroot\n") == nil)
    }

    @Test func saysWhatIsKnown() {
        let nobody = NoAgent.explanation(name: "Mini", isPaired: true, screen: .nobody, reason: nil)
        #expect(nobody.contains("nobody is logged in there") && nobody.contains("Screen Sharing") && !nobody.contains("pairing code"))
        // An old code ends a connection the same way, so it's still mentioned.
        let someone = NoAgent.explanation(name: "Mini", isPaired: true, screen: .someone, reason: "closed")
        #expect(someone.contains("Someone is logged in there") && someone.contains("pairing code") && someone.hasSuffix("(closed)"))
        // Without SSH that Mac may as well be off.
        let unknown = NoAgent.explanation(name: "Mini", isPaired: false, screen: nil, reason: nil)
        #expect(unknown.hasPrefix("Couldn't connect to Mini. Check that it's on and that the agent is running") && unknown.contains("after a restart")
            && unknown.contains("pairing code") && unknown.hasSuffix("(connection refused)"))
        // An agent that answered is running, so nobody has to log in.
        let refusal = NoAgent.refusal(name: "Mini", isPaired: true, reason: nil)
        #expect(!refusal.contains("logged in") && refusal.hasSuffix("enter the new pairing code. (connection refused)"))
    }
}
