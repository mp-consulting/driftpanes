import DriftCore
import SwiftUI

struct MainView: View {
    @Bindable var model: ClientModel

    var body: some View {
        Group {
            switch model.phase {
            case .disconnected: ConnectionListView(model: model)
            case .connecting(let name): 
                VStack(spacing: 16) {
                    ProgressView("Connecting to \(name)…")
                    Button("Cancel") { model.disconnect() }.keyboardShortcut(.cancelAction)
                }
            case .connected(let name): WindowListView(model: model, name: name)
            }
        }
        .frame(minWidth: 380, maxWidth: .infinity, minHeight: 420, maxHeight: .infinity)
        .alert("Driftpane", isPresented: Binding { model.errorMessage != nil } set: { if !$0 { model.errorMessage = nil } }) {
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}

private struct WindowListView: View {
    let model: ClientModel
    let name: String

    private var groups: [(app: String, windows: [RemoteWindow])] {
        Dictionary(grouping: model.windows, by: \.app).map { ($0.key, $0.value) }.sorted { $0.app < $1.app }
    }

    var body: some View {
        List {
            if let status = model.status {
                if !status.canCapture {
                    Label("Allow Screen Recording in the agent's menu on \(name), then reopen the agent.", systemImage: "exclamationmark.triangle")
                }
                if !status.canControl {
                    Label("Allow Accessibility in the agent's menu on \(name) to use mouse and keyboard.", systemImage: "exclamationmark.triangle")
                }
            }
            ForEach(groups, id: \.app) { group in
                Section {
                    ForEach(group.windows) { window in
                        Toggle(window.title.isEmpty ? "Untitled" : window.title, isOn: Binding {
                            model.floating.contains(window.id)
                        } set: { _ in
                            model.toggle(window)
                        })
                        .listRowSeparator(.hidden)
                    }
                } header: {
                    Text(group.app).listRowSeparator(.hidden)
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            HStack {
                Text("Connected to \(name)").foregroundStyle(.secondary)
                Spacer()
                Button("Disconnect") { model.disconnect() }
            }
            .padding()
            .background(.bar)
        }
    }
}
