import AppKit
import DriftCore
import SwiftUI

/// What the form for a prompt of another Mac shows.
@Observable
final class RemotePrompt {
    let mac: String
    private(set) var prompt: SystemPrompt
    private(set) var isAnswering = false
    @ObservationIgnored private let send: (_ values: [String], _ button: Int) -> Void
    @ObservationIgnored private var timeout: Task<Void, Never>?

    init(mac: String, prompt: SystemPrompt, send: @escaping ([String], Int) -> Void) { (self.mac, self.prompt, self.send) = (mac, prompt, send) }

    func update(_ new: SystemPrompt) {
        if new.refusals != prompt.refusals || !new.asksTheSame(as: prompt) { stopWaiting() }
        prompt = new
    }

    /// Only the buttons that agree take what was entered.
    func answer(_ button: Int, values: [String]) {
        let values = prompt.agrees(button) ? values : []
        guard !isAnswering, prompt.takes(values, button: button) else { return }
        isAnswering = true
        send(values, button)
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            if !Task.isCancelled { self?.stopWaiting() }
        }
    }

    private func stopWaiting() {
        timeout?.cancel()
        isAnswering = false
    }
}

struct PromptForm: View {
    let model: RemotePrompt
    let close: () -> Void
    @State private var values: [String]
    @FocusState private var focused: Int?

    init(model: RemotePrompt, close: @escaping () -> Void) {
        (self.model, self.close) = (model, close)
        _values = State(initialValue: model.prompt.fields.map(\.value))
    }

    private var prompt: SystemPrompt { model.prompt }
    private var isComplete: Bool { zip(prompt.fields, values).allSatisfy { !$0.isSecret || !$1.isEmpty } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: "lock.fill").font(.system(size: 26, weight: .medium)).foregroundStyle(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(prompt.isReadable ? prompt.texts.first ?? "macOS asks for permission." : "macOS asks for something that can't be shown here.").font(.headline)
                if !prompt.isReadable { Text("Answer it on \(model.mac).").foregroundStyle(.secondary) }
                ForEach(Array(prompt.texts.dropFirst().enumerated()), id: \.offset) { Text($1).foregroundStyle(.secondary) }
            }
            .fixedSize(horizontal: false, vertical: true)
            if !prompt.fields.isEmpty, values.count == prompt.fields.count {
                VStack(spacing: 8) {
                    ForEach(Array(prompt.fields.enumerated()), id: \.offset) { index, field in
                        Group {
                            if field.isSecret { SecureField(field.name, text: $values[index], prompt: Text(field.name)) } else { TextField(field.name, text: $values[index], prompt: Text(field.name)) }
                        }
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .focused($focused, equals: index)
                    }
                }
                .disabled(model.isAnswering)
            }
            if prompt.refusals > 0, !model.isAnswering {
                // Red text this small is hard to read, so only the sign is red.
                (Text("\(Image(systemName: "exclamationmark.triangle.fill")) ").foregroundStyle(.red) + Text("\(model.mac) didn't accept that. Check the password."))
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 8) {
                ForEach(Array(prompt.buttons.enumerated()), id: \.offset) { index, title in
                    if index == prompt.defaultButton {
                        Button { answer(index) } label: {
                            HStack(spacing: 6) {
                                if model.isAnswering { ProgressView().controlSize(.small) }
                                Text(title)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!isComplete || model.isAnswering)
                    } else {
                        Button { answer(index) } label: { Text(title).frame(maxWidth: .infinity) }.disabled(model.isAnswering || prompt.agrees(index) && !isComplete)
                    }
                }
                if !prompt.isReadable { Button(action: close) { Text("Close").frame(maxWidth: .infinity) }.keyboardShortcut(.defaultAction) }
            }
            if !prompt.fields.isEmpty { Text("Entered on \(model.mac), never saved.").font(.caption).foregroundStyle(.secondary) }
        }
        .controlSize(.large)
        .padding(20)
        .frame(width: 300, alignment: .leading)
        .onAppear { focused = prompt.fields.firstIndex(where: \.isSecret) }
        .onChange(of: prompt.fields.map(\.name)) { values = prompt.fields.map(\.value) }
        .onChange(of: prompt.refusals) { focused = prompt.fields.firstIndex(where: \.isSecret) }
    }

    private func answer(_ index: Int) {
        model.answer(index, values: values)
        // Never longer here than it takes to send it.
        for (index, field) in prompt.fields.enumerated() where field.isSecret && values.indices.contains(index) { values[index] = "" }
    }
}

/// The window with that form. It's named after the other Mac, so nobody takes it for a prompt of this one.
final class PromptPanel {
    let model: RemotePrompt
    private let panel: NSPanel

    /// `takesKeyboard` only if the user is using that Mac: they may be typing somewhere else.
    init(_ model: RemotePrompt, over window: NSWindow?, takesKeyboard: Bool) {
        self.model = model
        let panel = NSPanel(contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        self.panel = panel
        panel.title = model.mac
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = .modalPanel
        let content = NSHostingController(rootView: PromptForm(model: model) { [weak panel] in panel?.close() })
        content.sizingOptions = .preferredContentSize
        panel.contentViewController = content
        panel.setContentSize(content.view.fittingSize)
        if let frame = window?.frame { panel.setFrameOrigin(CGPoint(x: frame.midX - panel.frame.width / 2, y: frame.midY - panel.frame.height / 2)) } else { panel.center() }
        if takesKeyboard { panel.makeKeyAndOrderFront(nil) } else { panel.orderFrontRegardless() }
    }

    var isVisible: Bool { panel.isVisible }
    func close() { panel.close() }
}
