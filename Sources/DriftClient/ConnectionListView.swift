import DriftCore
import SwiftUI

struct ConnectionListView: View {
    let macs: Macs
    @State private var selection: UUID?
    @State private var draft: ConnectionDraft?

    private var store: ConnectionStore { macs.store }
    private var selected: SavedConnection? { store.connections.first { $0.id == selection } }

    var body: some View {
        List(selection: $selection) {
            Section {
                if store.connections.isEmpty {
                    Text("Add the Mac you want to see windows from.").foregroundStyle(.secondary)
                }
                ForEach(store.listed) { connection in
                    HStack(spacing: 10) {
                        ConnectionBadge(color: connection.color ?? .blue, symbol: connection.mac == nil ? connection.symbol : "person.fill")
                        VStack(alignment: .leading) {
                            Text(store.listedName(of: connection))
                            Text(connection.summary).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        if let session = macs.session(for: connection) {
                            Text(session.isConnected ? "Connected" : "Connecting…").font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    // Someone else on the Mac above.
                    .padding(.leading, connection.mac == nil ? 0 : 24)
                    .accessibilityElement(children: .combine)
                    .listRowSeparator(.hidden)
                }
            } header: {
                Text("Connections").listRowSeparator(.hidden)
            }
            if !store.newAgents.isEmpty {
                Section {
                    ForEach(store.newAgents, id: \.self) { name in
                        LabeledContent {
                            Button("Add…") { draft = ConnectionDraft(discovered: name, color: store.unusedColor) }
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
        .onAppear { selection = selection ?? store.listed.first?.id }
        .contextMenu(forSelectionType: UUID.self) { ids in
            if let connection = store.connections.first(where: { ids.contains($0.id) }) {
                if let session = macs.session(for: connection) {
                    Button("Show Windows") { macs.show(session) }
                    Button("Disconnect") { session.disconnect() }
                } else {
                    Button("Connect") { macs.connect(to: connection) }
                }
                Button("Edit…") { draft = ConnectionDraft(connection) }
                Divider()
                Button("Delete", role: .destructive) { store.delete(connection) }.disabled(macs.session(for: connection) != nil)
            }
        } primaryAction: { ids in
            // Double-click or Return.
            if let connection = store.connections.first(where: { ids.contains($0.id) }) { macs.connect(to: connection) }
        }
        .safeAreaInset(edge: .bottom) {
            HStack {
                Button("Add…", systemImage: "plus") { draft = ConnectionDraft(color: store.unusedColor) }
                Button("Edit…") { draft = selected.map(ConnectionDraft.init) }.disabled(selected == nil)
                Spacer()
                if !macs.active.isEmpty { Button("Back") { macs.isChoosing = false }.keyboardShortcut(.cancelAction) }
                Button(selected.flatMap(macs.session) == nil ? "Connect" : "Show Windows") { selected.map(macs.connect) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(selected == nil)
            }
            .padding()
            .background(.bar)
        }
        .sheet(item: $draft) { draft in
            ConnectionEditor(draft: draft, macs: macs) { selection = $0.id }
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
    var hidesScreen = true
    var showsMenuBar = false
    var showsDock = false
    var showsNotifications = false
    var fillsSpaces = true
    var givesRoom = false
    /// What the editor doesn't show stays as it is.
    private var original: SavedConnection?
    var color = ConnectionColor.blue
    var haloSize = HaloSize.medium
    var halo: HaloStyle? { haloSize == .off ? nil : HaloStyle(color: color, size: haloSize) }

    init(color: ConnectionColor = .blue) { self.color = color }

    init(discovered service: String, color: ConnectionColor = .blue) {
        self.color = color
        name = service
        kind = .network
        host = service
    }

    init(_ connection: SavedConnection) {
        id = connection.id
        name = connection.name
        // The code is used up by then.
        code = connection.key == nil ? PairingCode(connection.code)?.formatted ?? connection.code : ""
        quality = connection.quality ?? .standard
        hidesScreen = connection.hidesScreen ?? true
        showsMenuBar = connection.showsMenuBar ?? false
        showsDock = connection.showsDock ?? false
        showsNotifications = connection.showsNotifications ?? false
        fillsSpaces = connection.fillsSpaces ?? true
        givesRoom = connection.givesRoom ?? false
        original = connection
        color = connection.color ?? .blue
        haloSize = connection.haloSize ?? .medium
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

    /// It has a key of its own, and needs no code.
    var isPaired: Bool { original?.key != nil }

    /// Whether a code from this user's agent is for this connection.
    func isFor(_ user: UInt32) -> Bool { original?.isFor(user) ?? true }

    /// `nil` while something is missing or wrong.
    var connection: SavedConnection? {
        let host = host.trimmingCharacters(in: .whitespaces)
        let port = port.trimmingCharacters(in: .whitespaces)
        let name = name.trimmingCharacters(in: .whitespaces)
        let number = UInt16(port)
        guard !host.isEmpty, port.isEmpty || (number ?? 0) > 0,
              kind != .ssh || Service.listeningPort(from: agentPort) != nil, let code = enteredCode else { return nil }
        let route: SavedConnection.Route = switch kind {
        case .network: .network(serviceName: host)
        case .address: .address(host: host, port: number ?? Service.defaultPort)
        case .ssh: .ssh(destination: host, port: number,
                          agentPort: Service.listeningPort(from: agentPort).flatMap { $0 == Service.defaultPort ? nil : $0 })
        }
        let shownName = name.isEmpty ? host : name
        var connection = original ?? SavedConnection(id: id, name: shownName, route: route, code: code)
        (connection.name, connection.route, connection.code) = (shownName, route, code)
        (connection.quality, connection.hidesScreen, connection.color, connection.haloSize) = (quality, hidesScreen, color, haloSize)
        connection.showsMenuBar = showsMenuBar
        connection.showsDock = showsDock
        connection.showsNotifications = showsNotifications
        connection.fillsSpaces = fillsSpaces
        connection.givesRoom = givesRoom
        return connection
    }
}

extension ConnectionDraft {
    private var enteredCode: String? {
        if isPaired, code.trimmingCharacters(in: .whitespaces).isEmpty { return original?.code }
        return PairingCode(code)?.value
    }
}

struct ConnectionEditor: View {
    @State var draft: ConnectionDraft
    var isConnected = false
    var agent = AgentInstaller.bundledAgent
    /// Called with every change, and with `nil` at the end. The inner one is for no halo.
    var onHalo: (HaloStyle??) -> Void = { _ in }
    var askForNotifications: () async -> Bool = { false }
    let onSave: (SavedConnection) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var isAskingToInstall = false
    @State private var installation: Task<Void, Never>?
    @State private var isAskingForNotifications = false
    @State private var areNotificationsDenied = false
    /// Of the last installation, and whether it's a problem.
    @State private var outcome: (text: String, isProblem: Bool)?

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $draft.name, prompt: Text("Optional"))
                LabeledContent("Color") { ConnectionColorPicker(selection: $draft.color) }
                    .help("Marks this Mac's apps in the Dock, and its windows")
                Slider(value: Binding { Double(draft.haloSize.rawValue) } set: { draft.haloSize = HaloSize(rawValue: Int($0.rounded())) ?? .medium },
                       in: 0...Double(HaloSize.allCases.count - 1), step: 1) { Text("Halo") } minimumValueLabel: { Text("Off") } maximumValueLabel: { Text("Large") }
                    .accessibilityValue(draft.haloSize.title)
                    .help("Around its windows, in this color: a thin border at the first tick, then a soft glow. Open windows show it as you drag")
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
                VStack(alignment: .leading, spacing: 4) {
                    if draft.kind == .ssh { Text("Uses your SSH keys and ~/.ssh/config. The other Mac needs Remote Login turned on.") }
                    if isConnected { Text("You're connected. A new address or pairing code is used the next time you connect, and so is the name that comes with a new address.") }
                }
                .foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Pairing code") {
                    TextField("Pairing code", text: $draft.code, prompt: Text(draft.isPaired ? "Paired" : "")).labelsHidden().monospaced()
                }
                if let agent { installRow(agent) }
            } footer: {
                if let outcome {
                    Label(outcome.text, systemImage: outcome.isProblem ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(outcome.isProblem ? .red : .secondary)
                } else {
                    Text(draft.isPaired ? "This Mac has its own key there. Enter a code only to pair again." : "From the agent's menu bar icon on the other Mac.").foregroundStyle(.secondary)
                }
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
            Section {
                Toggle("Black screen on the other Mac", isOn: $draft.hidesScreen)
            } footer: {
                Text("Hides what you do from people next to it. Anyone there can end it with Esc, so it doesn't replace locking.").foregroundStyle(.secondary)
            }
            Section {
                Toggle("Menu bar at the top of the screen", isOn: $draft.showsMenuBar)
            } footer: {
                Text("Rest the pointer at the top edge, and the other Mac's Apple menu and menu bar icons slide out.").foregroundStyle(.secondary)
            }
            Section {
                Toggle("Dock next to this Mac's Dock", isOn: $draft.showsDock)
            } footer: {
                Text("Rest the pointer at the edge where your Dock is, and the other Mac's Dock slides out.").foregroundStyle(.secondary)
            }
            Section {
                Toggle("Screen as big as this Mac's", isOn: $draft.givesRoom)
            } footer: {
                Text("While you're connected, the other Mac works with a display the size of your biggest screen, so its windows can get as big as here. Its own displays show the same picture meanwhile. Apple doesn't document how this is done, so a macOS update there may end it.").foregroundStyle(.secondary)
            }
            Section {
                Toggle("Enlarge windows to fill their space", isOn: $draft.fillsSpaces)
            } footer: {
                Text("When a window manager gives a window more room than the other Mac's screen has, the picture is enlarged to fill it and gets less sharp. Turned off, the window keeps its real size.").foregroundStyle(.secondary)
            }
            Section {
                Toggle("Notifications", isOn: Binding { draft.showsNotifications } set: { showNotifications($0) })
            } footer: {
                if areNotificationsDenied {
                    Label(Notifier.deniedHint, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                } else {
                    Text("What pops up there shows up here, too, and a click opens the app. In System Settings → Notifications on the other Mac, allow notifications when mirroring or sharing the display, or macOS holds them back.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        // Fits every Mac's screen, whatever is added. The rest scrolls.
        .frame(width: 440, height: 540)
        .scrollIndicatorsFlash(onAppear: true)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    if let connection = draft.connection { onSave(connection) }
                    dismiss()
                }
                .disabled(draft.connection == nil || installation != nil || isAskingForNotifications)
            }
        }
        .onChange(of: draft.halo) { onHalo(.some(draft.halo)) }
        .onDisappear {
            installation?.cancel()
            onHalo(nil)
        }
    }

    private func showNotifications(_ isOn: Bool) {
        draft.showsNotifications = isOn
        areNotificationsDenied = false
        guard isOn else { return }
        isAskingForNotifications = true
        Task {
            if await !askForNotifications() { (draft.showsNotifications, areNotificationsDenied) = (false, true) }
            isAskingForNotifications = false
        }
    }

    @ViewBuilder private func installRow(_ agent: URL) -> some View {
        LabeledContent("Agent on the other Mac") {
            if draft.kind != .ssh {
                ShareLink("Send…", item: agent).help("Send the agent there, for example with AirDrop, and open it on that Mac")
            } else if installation != nil {
                ProgressView().controlSize(.small)
                Text("Installing…").foregroundStyle(.secondary)
            } else {
                Button("Install or Update…") { isAskingToInstall = true }
                    .disabled(draft.host.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .confirmationDialog("Install Driftpanes Agent on \(draft.host)?", isPresented: $isAskingToInstall) {
            Button("Install") { install(agent) }
        } message: {
            Text("It goes into the Applications folder and opens there. An agent that is already running is replaced, which ends its connection.")
        }
    }

    private func install(_ agent: URL) {
        outcome = nil
        let host = draft.host.trimmingCharacters(in: .whitespaces), port = UInt16(draft.port.trimmingCharacters(in: .whitespaces))
        installation = Task {
            do {
                let installed = try await AgentInstaller.install(agent, on: host, port: port)
                if draft.isFor(installed.userID) {
                    draft.code = installed.code.formatted
                    outcome = ("Installed, and the pairing code is filled in. On that Mac, allow Screen Recording and Accessibility from the agent's menu bar icon.", false)
                } else {
                    outcome = ("Installed for the user you sign in as over SSH. This connection is for someone else there, whose agent follows if it runs from the same app.", false)
                }
            } catch {
                if !Task.isCancelled { outcome = (error.localizedDescription, true) }
            }
            installation = nil
        }
    }
}

extension ConnectionEditor {
    /// Saves by itself, and shows changes of the halo on open windows.
    init(draft: ConnectionDraft, macs: Macs, onSaved: @escaping (SavedConnection) -> Void = { _ in }) {
        self.init(draft: draft, isConnected: macs.connected.contains { $0.id == draft.id },
                  onHalo: { macs.store.haloPreview = $0.map { (draft.id, $0) } }, askForNotifications: { await macs.notifier?.askPermission() ?? false }) { connection in
            macs.saveEdited(connection)
            onSaved(connection)
        }
    }
}
