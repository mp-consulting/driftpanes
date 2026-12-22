import AppKit
import DriftCore
import SwiftUI

@main
enum Main {
    static func main() {
        if let report = UserDefaults.standard.string(forKey: "inputTest") {
            InputTest.run(report: URL(filePath: report))
        } else {
            AgentApp.main()
        }
    }
}

struct AgentApp: App {
    @State private var server = AgentServer()

    var body: some Scene {
        MenuBarExtra("Driftpane Agent", systemImage: server.isConnected ? "macwindow.on.rectangle" : "macwindow") {
            AgentMenu(server: server)
        }
    }
}

private struct AgentMenu: View {
    let server: AgentServer

    var body: some View {
        Text(server.state)
        Divider()
        Text("Pairing code: \(server.code.formatted)")
        Button("Copy Pairing Code") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(server.code.formatted, forType: .string)
        }
        Button("New Pairing Code") { server.resetCode() }
        Button("Port: \(String(server.port))…", action: askForPort)
        Divider()
        if Permissions.canCapture {
            Text("Screen Recording: allowed")
        } else {
            Button("Allow Screen Recording…") { Permissions.requestCapture() }
        }
        if Permissions.canControl {
            Text("Accessibility: full access")
        } else {
            Button(Permissions.isControlLimited ? "Accessibility Is Limited: Allow Full Access…" : "Allow Accessibility…") { Permissions.requestControl() }
        }
        Divider()
        Button("Quit Driftpane Agent") { NSApp.terminate(nil) }
    }

    /// An alert, because a menu can't hold a text field and one number doesn't need a settings window.
    private func askForPort() {
        let field = NSTextField(string: String(server.port))
        field.placeholderString = String(Service.defaultPort)
        field.frame = NSRect(x: 0, y: 0, width: 120, height: 24)
        let alert = NSAlert()
        alert.messageText = "Port to listen on"
        alert.informativeText = "From 1024 to 65535. Connections by address or SSH need the same port on the other Mac. Macs on the local network find it themselves."
        alert.accessoryView = field
        alert.addButton(withTitle: "Change")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        NSApp.activate()
        while alert.runModal() == .alertFirstButtonReturn {
            if let port = Service.listeningPort(from: field.stringValue) { return server.setPort(port) }
            NSSound.beep()
        }
    }
}
