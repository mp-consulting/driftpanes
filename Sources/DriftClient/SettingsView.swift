import DriftCore
import MPMenuBarKit
import SwiftUI

/// What isn't about one connection. That is in the connection's own settings.
struct SettingsView: View {
    @Bindable var updater: Updater
    @Bindable var group: MenuBarGroup
    let checkNow: () -> Void
    let showConnections: () -> Void
    @AppStorage(Macs.reconnectsKey) private var reconnects = true
    @AppStorage(WindowGridView.groupsKey) private var groupsByApp = true

    var body: some View {
        Form {
            Section("General") {
                LoginToggle(help: "Starts Driftpanes when you log in to this Mac.")
                Toggle("Reconnect to the last Macs at launch", isOn: $reconnects)
                Toggle("Group windows by app in the window list", isOn: $groupsByApp)
                VStack(alignment: .leading, spacing: 2) {
                    Toggle("Show in the MP menu bar icon", isOn: $group.isEnabled)
                    Text("Brings up the window list from the icon MP Consulting apps share.").font(.caption).foregroundStyle(.secondary)
                }
            }
            Section {
                Toggle("Check every day", isOn: $updater.checksDaily).disabled(!updater.isEnabled)
                LabeledContent("Version \(updater.currentVersion?.description ?? "unknown")") {
                    if updater.state == .checking { ProgressView().controlSize(.small) }
                    Button("Check Now", action: checkNow).disabled(!updater.isEnabled || updater.state == .checking)
                }
            } header: {
                Text("Updates")
            } footer: {
                if !updater.isEnabled { Text("This build can't update itself.").foregroundStyle(.secondary) }
            }
            Section {
                LabeledContent("Color, halo, performance, black screen") { Button("Connections…", action: showConnections) }
            } header: {
                Text("Connections")
            } footer: {
                Text("Each connection has its own. Select one and click Edit.").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }
}
