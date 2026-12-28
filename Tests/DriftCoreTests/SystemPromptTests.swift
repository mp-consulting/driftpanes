import DriftCore
import Foundation
import Testing

struct SystemPromptTests {
    private let elements: [SystemPrompt.Element] = [
        .text("ChatGPT wants permission to update."), .text(""), .field(.init(name: "Username", value: "ana")), .field(.init(name: "Password", value: "made up", isSecret: true)),
        .button("Cancel", isDefault: false), .button("OK", isDefault: true)]

    @Test func tellsWhatItAsks() {
        let prompt = SystemPrompt(id: 1, elements: elements)
        #expect(prompt.texts == ["ChatGPT wants permission to update."] && prompt.buttons == ["Cancel", "OK"] && prompt.defaultButton == 1 && prompt.isReadable)
        // Never what is in a secret field.
        #expect(prompt.fields.map(\.value) == ["ana", ""])
        #expect(SystemPrompt(id: 1, elements: [.button("Allow", isDefault: false), .button("Deny", isDefault: false)]).defaultButton == 0)
        #expect(!SystemPrompt(id: 1, elements: []).isReadable)
    }

    @Test func onlyTheButtonThatAgreesTakesValues() {
        let prompt = SystemPrompt(id: 1, elements: elements)
        #expect(prompt.takes(["ana", "x"], button: 1) && prompt.takes([], button: 0))
        #expect(!prompt.takes(["x"], button: 1) && !prompt.takes(["ana", "x"], button: 0) && !prompt.takes([], button: 2) && !prompt.takes([], button: -1))
    }

    /// The keychain's prompt has no default button, only one that declines.
    @Test func everyButtonThatAllowsTakesThePassword() throws {
        let prompt = SystemPrompt(id: 1, elements: [.text("App wants to use your keychain."), .field(.init(name: "Password", isSecret: true)),
                                                    .button("Always Allow", isDefault: false), .button("Deny", isDefault: false, isCancel: true), .button("Allow", isDefault: false)])
        #expect(prompt.defaultButton == 2 && prompt.takes(["x"], button: 0) && prompt.takes(["x"], button: 2) && prompt.takes([], button: 1))
        #expect(!prompt.takes([], button: 0) && !prompt.takes([], button: 2) && !prompt.takes(["x"], button: 1))
        // The one that declines is never the default.
        #expect(SystemPrompt(id: 1, elements: [.button("Don’t Allow", isDefault: false, isCancel: true), .button("Allow", isDefault: false)]).defaultButton == 1)
    }

    /// Agents before version 21 don't send which ones agree.
    @Test func readsAPromptOfAnOlderAgent() throws {
        let old = #"{"id":1,"texts":["Hello"],"fields":[{"name":"Password","value":"","isSecret":true}],"buttons":["OK","Cancel"],"defaultButton":0,"refusals":0}"#
        let prompt = try JSONDecoder().decode(SystemPrompt.self, from: Data(old.utf8))
        #expect(prompt.takes(["x"], button: 0) && prompt.takes([], button: 1) && !prompt.takes(["x"], button: 1))
    }

    @Test func anotherPromptIsNotTheSame() {
        let prompt = SystemPrompt(id: 1, elements: elements)
        var typed = elements
        typed[2] = .field(.init(name: "Username", value: "ben"))
        #expect(prompt.asksTheSame(as: SystemPrompt(id: 1, elements: typed)))
        #expect(!prompt.asksTheSame(as: SystemPrompt(id: 2, elements: elements)))
        #expect(!prompt.asksTheSame(as: SystemPrompt(id: 1, elements: [.text("Another app wants to make changes.")] + elements.dropFirst())))
    }
}
