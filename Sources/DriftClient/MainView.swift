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
                    Label("Give the agent full Accessibility access from its menu on \(name) to use mouse and keyboard.", systemImage: "exclamationmark.triangle")
                }
            }
            ForEach(groups, id: \.app) { group in
                Section {
                    ForEach(group.windows) { window in
                        Toggle(isOn: Binding {
                            model.floating.contains(window.id)
                        } set: { _ in
                            model.toggle(window)
                        }) {
                            HStack(spacing: 12) {
                                WindowThumbnail(picture: model.thumbnails[window.id])
                                Text(window.title.isEmpty ? "Untitled" : window.title).lineLimit(2)
                                Spacer(minLength: 0)
                            }
                            .contentShape(.rect)
                        }
                        .listRowSeparator(.hidden)
                    }
                } header: {
                    HStack(spacing: 6) {
                        if let icon = model.icons[group.app] {
                            Image(nsImage: icon).resizable().frame(width: 20, height: 20).accessibilityHidden(true)
                        }
                        Text(group.app)
                    }
                    .listRowSeparator(.hidden)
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

/// The window as it looks right now. Decorative: the title next to it names the window.
private struct WindowThumbnail: View {
    let picture: NSImage?

    var body: some View {
        ZStack {
            if let picture {
                Image(nsImage: picture)
                    .resizable()
                    .scaledToFit()
                    .clipShape(.rect(cornerRadius: 5))
                    .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(.primary.opacity(0.15)) }
                    .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
            } else {
                RoundedRectangle(cornerRadius: 5).fill(.quaternary)
            }
        }
        // One size for all, so titles line up and nothing moves when pictures arrive.
        .frame(width: 112, height: 70)
        .accessibilityHidden(true)
    }
}
