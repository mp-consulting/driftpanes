/// A prompt of macOS itself that asks for permission or a password, such as when an app wants to update. It belongs to a process of the
/// system and is left out of captures, so the client shows it as a form of its own.
public struct SystemPrompt: Codable, Sendable, Equatable {
    public struct Field: Codable, Sendable, Equatable {
        /// What is in the field while it's empty, such as "Password".
        public var name: String
        /// Never set for a secret one.
        public var value: String
        public var isSecret: Bool

        public init(name: String, value: String = "", isSecret: Bool = false) { (self.name, self.value, self.isSecret) = (name, isSecret ? "" : value, isSecret) }
    }

    /// One thing in the prompt, as Accessibility tells it.
    public enum Element: Sendable, Equatable {
        case text(String)
        case field(Field)
        case button(String, isDefault: Bool)
    }

    /// Of its window.
    public var id: UInt32
    /// The first one says what it's about. Empty, like the buttons, if the prompt can't be read.
    public var texts: [String]
    public var fields: [Field]
    public var buttons: [String]
    /// The one that agrees, and takes what is in the fields.
    public var defaultButton: Int
    /// How often it was answered from the client and stayed.
    public var refusals = 0

    /// Limited, since the client makes room for all of it.
    public init(id: UInt32, elements: [Element]) {
        self.id = id
        texts = elements.compactMap { if case .text(let text) = $0, !text.isEmpty { String(text.prefix(600)) } else { nil } }.prefix(8).map(\.self)
        fields = elements.compactMap { if case .field(let field) = $0 { field } else { nil } }.prefix(4).map(\.self)
        let all = elements.compactMap { if case .button(let name, let isDefault) = $0 { (name, isDefault) } else { nil } }.prefix(4)
        buttons = all.map(\.0)
        // macOS puts the one that agrees first.
        defaultButton = all.firstIndex { $0.1 } ?? 0
    }

    public var isReadable: Bool { !buttons.isEmpty }

    /// Whether it still asks the same. A password must never end up in another prompt.
    public func asksTheSame(as other: SystemPrompt) -> Bool {
        id == other.id && texts == other.texts && buttons == other.buttons && defaultButton == other.defaultButton
            && fields.map(\.name) == other.fields.map(\.name) && fields.map(\.isSecret) == other.fields.map(\.isSecret)
    }

    /// Whether an answer fits: only the button that agrees takes values, one for each field.
    public func takes(_ values: [String], button: Int) -> Bool {
        buttons.indices.contains(button) && (button == defaultButton ? values.count == fields.count : values.isEmpty)
    }
}
