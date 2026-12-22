import AppKit
import SwiftUI

@main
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
        Divider()
        if Permissions.canCapture {
            Text("Screen Recording: allowed")
        } else {
            Button("Allow Screen Recording…") { Permissions.requestCapture() }
        }
        if Permissions.canControl {
            Text("Accessibility: allowed")
        } else {
            Button("Allow Accessibility…") { Permissions.requestControl() }
        }
        Divider()
        Button("Quit Driftpane Agent") { NSApp.terminate(nil) }
    }
}
