import AppKit
import DriftCore
import Testing

/// Never registers anything: that would change this Mac's login items.
@Test func loginItemShowsWhenOnlyTheUserCanAllowIt() {
    #expect(LoginItem.state(for: .enabled) == .on)
    #expect(LoginItem.state(for: .requiresApproval) == .mixed)
    #expect(LoginItem.state(for: .notRegistered) == .off)
    #expect(LoginItem.state(for: .notFound) == .off)
}
