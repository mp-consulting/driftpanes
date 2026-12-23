import AppKit
import DriftCore
import MPMenuBarKit
import SwiftUI

struct AgentSettingsView: View {
    let server: AgentServer
    @Bindable var group: MenuBarGroup
    /// The README's picture has its own.
    var currentAccess: () -> Access = { .current }
    @State var access = Access.current
    @State private var port = ""
    @State private var removing: PairedClient?
    /// What a change that couldn't be saved comes to.
    @State private var unsaved: String?

    struct Access: Equatable {
        var capture, control, isControlLimited, folders: Bool

        static var current: Access {
            Access(capture: Permissions.canCapture, control: Permissions.canControl, isControlLimited: Permissions.isControlLimited, folders: Permissions.canReadFolders)
        }
    }

    var body: some View {
        Form {
            Section("General") {
                LoginToggle(help: "So this Mac can be reached again after a restart, once its user has logged in.")
                Toggle("Share one icon with MP Consulting apps", isOn: $group.isEnabled)
                if let version = AgentServer.appVersion { LabeledContent("Version", value: version) }
            }
            connection
            clients
            permissions
        }
        .formStyle(.grouped)
        .frame(width: 480, height: 640)
        .onAppear { port = String(server.port) }
        .task {
            // Permissions change in System Settings, and macOS doesn't tell.
            while !Task.isCancelled {
                access = currentAccess()
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .confirmationDialog("Remove \(removing?.name ?? "")?", isPresented: Binding { removing != nil } set: { if !$0 { removing = nil } }, presenting: removing) { client in
            Button("Remove", role: .destructive) {
                if !server.remove(client) { unsaved = "\(client.name) is locked out for now, but may get in again after the agent restarts." }
            }
        } message: { _ in
            Text("It can't connect to this Mac any more, unless you give it the pairing code again. Whoever is connected now is disconnected.")
        }
        .alert("This couldn't be saved", isPresented: Binding { unsaved != nil } set: { if !$0 { unsaved = nil } }, presenting: unsaved) { _ in
            Button("OK") {}
        } message: { effect in
            Text("\(effect) Check that the disk isn't full, then try again.")
        }
    }

    private var newPort: UInt16? { Service.listeningPort(from: port) }

    private var connection: some View {
        Section {
            LabeledContent("Status", value: server.state)
            LabeledContent("Pairing code") {
                Text(server.code.formatted).monospaced().textSelection(.enabled)
                Button("Copy") { server.copyCode() }
                Button("New") {
                    if !server.resetCode() { unsaved = "The new code works for now, but the old one is back after the agent restarts." }
                }
                .help("Makes a new code and disconnects whoever is connected. Paired Macs can come back")
            }
            LabeledContent("Port") {
                TextField("Port", text: $port, prompt: Text(verbatim: "\(Service.defaultPort)")).labelsHidden().frame(width: 80).onSubmit(changePort)
                Button("Change", action: changePort).disabled(newPort == nil || newPort == server.port)
            }
        } header: {
            Text("Connection")
        } footer: {
            if newPort == nil {
                Label("Use a port from 1024 to 65535.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
            } else {
                Text("Enter the code once on the other Mac. Connections by address or SSH need the same port there.").foregroundStyle(.secondary)
            }
        }
    }

    private func changePort() {
        guard let newPort else { return NSSound.beep() }
        server.setPort(newPort)
        port = String(newPort)
    }

    private var clients: some View {
        Section("Paired Macs") {
            if server.clients.isEmpty { Text("None yet").foregroundStyle(.secondary) }
            ForEach(server.clients) { client in
                LabeledContent(client.name) { Button("Remove…") { removing = client }.accessibilityLabel("Remove \(client.name)…") }
            }
        }
    }

    private var permissions: some View {
        Section {
            row("Screen Recording", "Shows this Mac's windows.", isAllowed: access.capture, ask: Permissions.requestCapture)
            row("Accessibility", access.isControlLimited ? "Limited to some apps. Clicks and keys need full access." : "Passes on clicks and keys.",
                isAllowed: access.control, ask: Permissions.requestControl)
            row("Desktop, Documents and Downloads", "Lets you drag files out of these folders.", isAllowed: access.folders) { Task { await Permissions.requestFolders() } }
        } header: {
            Text("Permissions")
        } footer: {
            if !access.capture { Text("Quit and reopen the agent after allowing Screen Recording.").foregroundStyle(.secondary) }
        }
    }

    private func row(_ name: String, _ purpose: String, isAllowed: Bool, ask: @escaping () -> Void) -> some View {
        LabeledContent {
            if isAllowed {
                Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.secondary)
            } else {
                Button("Allow…", action: ask).accessibilityLabel("Allow \(name)…")
            }
        } label: {
            Text(name)
            Text(purpose)
        }
    }
}
