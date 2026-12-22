import DriftCore
import SwiftUI

struct ConnectionListView: View {
    let model: ClientModel
    @State private var selection: UUID?
    @State private var draft: ConnectionDraft?

    private var selected: SavedConnection? { model.connections.first { $0.id == selection } }

    var body: some View {
        List(selection: $selection) {
            Section {
                if model.connections.isEmpty {
                    Text("Add the Mac you want to see windows from.").foregroundStyle(.secondary)
                }
                ForEach(model.connections) { connection in
                    Label {
                        VStack(alignment: .leading) {
                            Text(connection.name)
                            Text(connection.summary).font(.caption).foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: connection.symbol)
                    }
                    .listRowSeparator(.hidden)
                }
            } header: {
                Text("Connections").listRowSeparator(.hidden)
            }
            if !model.newAgents.isEmpty {
                Section {
                    ForEach(model.newAgents, id: \.self) { name in
                        LabeledContent {
                            Button("Add…") { draft = ConnectionDraft(discovered: name) }
                        } label: {
                            Label(name, systemImage: "desktopcomputer")
                        }
                        .listRowSeparator(.hidden)
                    }
                } header: {
                    Text("Found on this network").listRowSeparator(.hidden)
                }
            }
        }
        // So Return connects to the usual Mac straight away.
        .onAppear { selection = selection ?? model.connections.first?.id }
        .contextMenu(forSelectionType: UUID.self) { ids in
            if let connection = model.connections.first(where: { ids.contains($0.id) }) {
                Button("Connect") { model.connect(to: connection) }
                Button("Edit…") { draft = ConnectionDraft(connection) }
                Divider()
                Button("Delete", role: .destructive) { model.delete(connection) }
            }
        } primaryAction: { ids in
            // Double-click or Return.
            if let connection = model.connections.first(where: { ids.contains($0.id) }) { model.connect(to: connection) }
        }
        .safeAreaInset(edge: .bottom) {
            HStack {
                Button("Add…", systemImage: "plus") { draft = ConnectionDraft() }
                Button("Edit…") { draft = selected.map(ConnectionDraft.init) }.disabled(selected == nil)
                Spacer()
                Button("Connect") { selected.map(model.connect) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(selected == nil)
            }
            .padding()
            .background(.bar)
        }
        .sheet(item: $draft) { draft in
            ConnectionEditor(draft: draft) { connection in
                model.save(connection)
                selection = connection.id
            }
        }
    }
}

/// The editor's fields, as text, and what they add up to.
struct ConnectionDraft: Identifiable {
    enum Kind: String, CaseIterable { case network = "Local Network", address = "Address", ssh = "SSH" }

    var id = UUID()
    var name = ""
    var kind = Kind.address
    var host = ""
    var port = ""
    /// Only for SSH, where `port` is the SSH server's.
    var agentPort = ""
    var code = ""
    var quality = StreamQuality.standard

    init() {}

    init(discovered service: String) {
        name = service
        kind = .network
        host = service
    }

    init(_ connection: SavedConnection) {
        id = connection.id
        name = connection.name
        code = PairingCode(connection.code)?.formatted ?? connection.code
        quality = connection.quality ?? .standard
        switch connection.route {
        case .network(let service):
            kind = .network
            host = service
        case .address(let address, let number):
            kind = .address
            host = address
            port = number == Service.defaultPort ? "" : String(number)
        case .ssh(let destination, let number, let agentNumber):
            kind = .ssh
            host = destination
            port = number.map { String($0) } ?? ""
            agentPort = agentNumber.map { String($0) } ?? ""
        }
    }

    /// `nil` while something is missing or wrong.
    var connection: SavedConnection? {
        let host = host.trimmingCharacters(in: .whitespaces)
        let port = port.trimmingCharacters(in: .whitespaces)
        let name = name.trimmingCharacters(in: .whitespaces)
        let number = UInt16(port)
        guard !host.isEmpty, port.isEmpty || (number ?? 0) > 0,
              kind != .ssh || Service.listeningPort(from: agentPort) != nil, let code = PairingCode(code) else { return nil }
        let route: SavedConnection.Route = switch kind {
        case .network: .network(serviceName: host)
        case .address: .address(host: host, port: number ?? Service.defaultPort)
        case .ssh: .ssh(destination: host, port: number,
                          agentPort: Service.listeningPort(from: agentPort).flatMap { $0 == Service.defaultPort ? nil : $0 })
        }
        return SavedConnection(id: id, name: name.isEmpty ? host : name, route: route, code: code.value, quality: quality)
    }
}

struct ConnectionEditor: View {
    @State var draft: ConnectionDraft
    let onSave: (SavedConnection) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $draft.name, prompt: Text("Optional"))
                Picker("Connect by", selection: $draft.kind) {
                    ForEach(ConnectionDraft.Kind.allCases, id: \.self) { Text($0.rawValue) }
                }
                switch draft.kind {
                case .network:
                    TextField("Mac's name", text: $draft.host, prompt: Text("As shown in Sharing settings"))
                case .address:
                    TextField("IP address or host name", text: $draft.host, prompt: Text(verbatim: "192.168.1.20"))
                    TextField("Port", text: $draft.port, prompt: Text(verbatim: "\(Service.defaultPort)"))
                case .ssh:
                    TextField("SSH destination", text: $draft.host, prompt: Text(verbatim: "user@host"))
                    TextField("SSH port", text: $draft.port, prompt: Text("From your SSH config, or 22"))
                    TextField("Agent port", text: $draft.agentPort, prompt: Text(verbatim: "\(Service.defaultPort)"))
                }
            } footer: {
                if draft.kind == .ssh {
                    Text("Uses your SSH keys and ~/.ssh/config. The other Mac needs Remote Login turned on.")
                        .foregroundStyle(.secondary)
                }
            }
            Section {
                LabeledContent("Pairing code") {
                    TextField("Pairing code", text: $draft.code).labelsHidden().monospaced()
                }
            } footer: {
                Text("From the agent's menu bar icon on the other Mac.").foregroundStyle(.secondary)
            }
            Section {
                Picker("Performance", selection: $draft.quality) {
                    ForEach(StreamQuality.allCases, id: \.self) { quality in
                        VStack(alignment: .leading) {
                            Text(quality.title)
                            Text(quality.explanation).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .pickerStyle(.radioGroup)
            }
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    if let connection = draft.connection { onSave(connection) }
                    dismiss()
                }
                .disabled(draft.connection == nil)
            }
        }
    }
}
